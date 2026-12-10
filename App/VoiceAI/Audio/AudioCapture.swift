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

    private let engine = AVAudioEngine()
    private var consumer: Task<Void, Never>?
    private var input: AsyncStream<(samples: [Float], rate: Double)>.Continuation?
    private var interruptionObserver: NSObjectProtocol?
    private var writer: SessionAudioWriter?

    /// Seconds of 16 kHz audio written so far.
    var writtenSeconds: Double { writer?.seconds ?? 0 }

    static func requestPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    /// Configures the audio session and starts the microphone. Recording continues with the screen
    /// locked (background audio mode, active session).
    func start(fileURL: URL, onSamples: @escaping @Sendable ([Float]) -> Void) throws {
        guard AVAudioApplication.shared.recordPermission == .granted else { throw CaptureError.permissionDenied }

        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
        try session.setActive(true)

        let writer = try SessionAudioWriter(url: fileURL)
        self.writer = writer
        let converter = StreamConverter()

        let (stream, continuation) = AsyncStream.makeStream(of: (samples: [Float], rate: Double).self)
        input = continuation
        consumer = Task.detached(priority: .userInitiated) {
            for await buffer in stream {
                guard let samples = try? converter.to16k(buffer.samples, sampleRate: buffer.rate),
                      !samples.isEmpty else { continue }
                writer.write(samples)
                onSamples(samples)
            }
            writer.close()
        }

        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw CaptureError.noInput }
        node.installTap(onBus: 0, bufferSize: 4096, format: format, block: Self.tapBlock(continuation))
        engine.prepare()
        try engine.start()

        // Phone calls, Siri etc. stop the engine; restart it when the interruption ends.
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: session, queue: nil
        ) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
            try? AVAudioSession.sharedInstance().setActive(true)
            try? self?.engine.start()
        }
    }

    /// Built outside any actor so the block runs on the audio thread without isolation checks.
    private static func tapBlock(_ continuation: AsyncStream<(samples: [Float], rate: Double)>.Continuation)
        -> AVAudioNodeTapBlock {
        { buffer, _ in
            guard let channel = buffer.floatChannelData?[0] else { return }
            let samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
            continuation.yield((samples, buffer.format.sampleRate))
        }
    }

    /// Stops the microphone and waits until every buffer is converted, written and handed on.
    func stop() async {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        input?.finish()
        await consumer?.value
        consumer = nil
        input = nil
        writer = nil  // releasing the AVAudioFile finalizes the WAV header
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        interruptionObserver = nil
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
