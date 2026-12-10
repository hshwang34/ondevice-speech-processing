import AVFoundation
import SpeakerKit

/// Microphone capture for a session.
///
/// The input tap runs on a real-time audio thread, so it only copies the samples and enqueues them.
/// A consumer task converts each buffer to 16 kHz mono (FluidAudio's converter, via SpeakerKit),
/// appends it to the session's WAV file and hands it to `onSamples` (the live pipeline).
///
/// Deliberately not main-actor isolated: the tap closure must not inherit an actor.
final class AudioCapture: @unchecked Sendable {
    enum CaptureError: LocalizedError {
        case permissionDenied
        case noInput

        var errorDescription: String? {
            switch self {
            case .permissionDenied: "Microphone access is off. Turn it on in Settings › Privacy › Microphone."
            case .noInput: "No microphone input is available."
            }
        }
    }

    /// One captured buffer: mono samples at the hardware rate and when its first sample was captured.
    private struct Captured: Sendable {
        let samples: [Float]
        let rate: Double
        let capturedAt: ContinuousClock.Instant
    }

    /// Handed 16 kHz samples, the duration of the microphone buffer they came from, and when that
    /// buffer's first sample was captured.
    typealias SampleHandler = @Sendable (_ samples: [Float], _ capturedSeconds: Double,
                                         _ capturedAt: ContinuousClock.Instant) -> Void

    private let engine = AVAudioEngine()
    private var consumer: Task<Void, Never>?
    private var input: AsyncStream<Captured>.Continuation?
    private var observers: [NSObjectProtocol] = []
    private var writer: SessionAudioWriter?

    /// Called (on an arbitrary thread) when the system resets its media services: the engine is
    /// gone and the session should be stopped and saved.
    var onMediaServicesReset: (@Sendable () -> Void)?

    private var finalSeconds = 0.0

    /// Seconds of 16 kHz audio written (final after `stop`).
    var writtenSeconds: Double { writer?.seconds ?? finalSeconds }

    static func requestPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    /// Configures the audio session and starts the microphone. Recording continues with the screen
    /// locked (background audio mode, active session).
    func start(fileURL: URL, onSamples: @escaping SampleHandler) throws {
        guard AVAudioApplication.shared.recordPermission == .granted else { throw CaptureError.permissionDenied }

        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
        try session.setActive(true)

        let writer = try SessionAudioWriter(url: fileURL)
        self.writer = writer

        // One converter for the whole session, owned by the consumer task (never the audio thread),
        // so the resampling filter runs continuously across buffers. A new input rate after a route
        // change makes it start a fresh converter. End of stream is signalled only at Stop.
        let (stream, continuation) = AsyncStream.makeStream(of: Captured.self)
        input = continuation
        consumer = Task.detached(priority: .userInitiated) {
            let converter = StreamConverter()
            for await buffer in stream {
                let samples = (try? converter.convert(buffer.samples, sampleRate: buffer.rate)) ?? []
                writer.write(samples)
                onSamples(samples, Double(buffer.samples.count) / buffer.rate, buffer.capturedAt)
            }
            if let tail = try? converter.finish(), !tail.isEmpty {
                writer.write(tail)
                onSamples(tail, 0, ContinuousClock.now)
            }
            writer.close()
        }

        try installTapAndStart()
        observe(session)
    }

    private func installTapAndStart() throws {
        guard let input else { return }
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw CaptureError.noInput }
        node.installTap(onBus: 0, bufferSize: 4096, format: format, block: Self.tapBlock(input))
        engine.prepare()
        try engine.start()
    }

    private func observe(_ session: AVAudioSession) {
        let center = NotificationCenter.default
        // Phone calls, Siri etc. stop the engine; restart it when the interruption ends. The session
        // clock subtracts the gap.
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: session,
                                            queue: nil) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
            try? AVAudioSession.sharedInstance().setActive(true)
            try? self?.engine.start()
        })
        // Route changes (AirPods, wired headphones) can change the input format: reinstall the tap
        // with the new format and restart.
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                            queue: nil) { [weak self] _ in
            guard let self, self.input != nil else { return }
            self.engine.inputNode.removeTap(onBus: 0)
            self.engine.stop()
            try? self.installTapAndStart()
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification,
                                            object: session, queue: nil) { [weak self] _ in
            self?.onMediaServicesReset?()
        })
    }

    /// Built outside any actor so the block runs on the audio thread without isolation checks.
    /// It only copies channel 0 and enqueues it.
    private static func tapBlock(_ continuation: AsyncStream<Captured>.Continuation) -> AVAudioNodeTapBlock {
        { buffer, _ in
            let arrived = ContinuousClock.now
            guard let channel = buffer.floatChannelData?[0] else { return }
            let count = Int(buffer.frameLength)
            let rate = buffer.format.sampleRate
            let samples = Array(UnsafeBufferPointer(start: channel, count: count))
            // The buffer's first sample was captured one buffer-length before it arrived.
            let capturedAt = arrived.advanced(by: .seconds(-Double(count) / rate))
            continuation.yield(Captured(samples: samples, rate: rate, capturedAt: capturedAt))
        }
    }

    /// Stops the microphone and waits until every buffer (and the resampler's tail) is converted,
    /// written and handed on.
    func stop() async {
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers.removeAll()
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        input?.finish()
        input = nil
        await consumer?.value
        consumer = nil
        finalSeconds = writer?.seconds ?? finalSeconds
        writer = nil  // releasing the AVAudioFile finalizes the WAV header
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// Appends 16 kHz mono samples to a 16-bit WAV file. Used from one task at a time.
final class SessionAudioWriter: @unchecked Sendable {
    private let file: AVAudioFile
    private let format: AVAudioFormat
    private let lock = NSLock()
    private var frames: Int64 = 0
    private var closed = false

    init(url: URL) throws {
        format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32,
                               interleaved: false)
    }

    var seconds: Double { lock.withLock { Double(frames) / 16_000 } }

    func write(_ samples: [Float]) {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))
        else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        lock.withLock {
            guard !closed else { return }
            try? file.write(from: buffer)
            frames += Int64(samples.count)
        }
    }

    /// Stops writing and finalizes the file (iOS 18+; on iOS 17 releasing the AVAudioFile does it).
    func close() {
        lock.withLock {
            closed = true
            if #available(iOS 18.0, *) { file.close() }
        }
    }
}
