import AVFoundation
import os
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
    /// Serializes engine restarts (route changes, interruptions) with `stop()`.
    private let control = DispatchQueue(label: "voiceai.capture.control")
    /// Set by `stop()` on `control`; restarts after it are no-ops.
    private var stopped = false

    /// Called (on an arbitrary thread) when capture can't continue: the system reset its media
    /// services, or the microphone could not be restarted after a route change or interruption.
    /// The session should be stopped and saved. The argument says why.
    var onCaptureLost: (@Sendable (String) -> Void)?

    /// Called (on the consumer task) when a buffer could not be converted, with the total seconds
    /// replaced by silence so far.
    var onAudioDropped: (@Sendable (Double) -> Void)?

    private var finalSeconds = 0.0
    private let dropped = OSAllocatedUnfairLock(initialState: 0.0)

    /// Seconds of microphone audio that could not be converted and were written as silence.
    var droppedSeconds: Double { dropped.withLock { $0 } }

    /// True while a recording owns the audio session: from `reserve(true)` (the session starts
    /// preparing) or `start` until `stop` finishes and the reservation is released. Other audio code
    /// (sample playback) must leave the session alone meanwhile.
    static var isRunning: Bool { running.withLock { $0 } || reserved.withLock { $0 } }
    private static let running = OSAllocatedUnfairLock(initialState: false)
    private static let reserved = OSAllocatedUnfairLock(initialState: false)

    /// Claims (or releases) the audio session for a recording before the microphone starts, so
    /// nothing else configures it while the live models load.
    static func reserve(_ on: Bool) { reserved.withLock { $0 = on } }

    /// Seconds of 16 kHz audio written (final after `stop`).
    var writtenSeconds: Double { writer?.seconds ?? finalSeconds }

    static func requestPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    /// Configures the audio session and starts the microphone. Recording continues with the screen
    /// locked (background audio mode, active session).
    func start(fileURL: URL, onSamples: @escaping SampleHandler) throws {
        guard AVAudioApplication.shared.recordPermission == .granted else { throw CaptureError.permissionDenied }

        Self.running.withLock { $0 = true }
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
        let dropped = self.dropped
        let onAudioDropped = self.onAudioDropped
        consumer = Task.detached(priority: .userInitiated) {
            var converter = StreamConverter()
            for await buffer in stream {
                let samples: [Float]
                do {
                    samples = try converter.convert(buffer.samples, sampleRate: buffer.rate)
                } catch {
                    // Never drop a buffer silently: write the same duration of silence, so the WAV,
                    // the sample clock and the live pass stay in step, count it, and start a fresh
                    // converter (its filter state may be broken).
                    let seconds = Double(buffer.samples.count) / buffer.rate
                    samples = [Float](repeating: 0, count: Int((seconds * StreamConverter.defaultOutputRate).rounded()))
                    let total = dropped.withLock { $0 += seconds; return $0 }
                    onAudioDropped?(total)
                    converter = StreamConverter()
                }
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
            self?.restart(after: "an interruption", reactivateSession: true)
        })
        // Route changes (AirPods, wired headphones) can change the input format: reinstall the tap
        // with the new format and restart.
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                            queue: nil) { [weak self] _ in
            self?.restart(after: "an audio route change", reactivateSession: false)
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification,
                                            object: session, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.control.async {
                guard !self.stopped else { return }
                self.onCaptureLost?("The system reset its audio services, so recording stopped early.")
            }
        })
    }

    /// Reinstalls the tap and restarts the engine on the control queue. While a route is switching
    /// (e.g. AirPods connecting) the input can briefly report 0 Hz, so it retries a few times; if
    /// the microphone still can't start, capture is reported lost. No-op after `stop()`.
    private func restart(after reason: String, reactivateSession: Bool) {
        control.async { [self] in
            guard !stopped else { return }
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            var lastError: Error?
            for attempt in 0..<Self.restartAttempts {
                if stopped { return }
                if attempt > 0 { Thread.sleep(forTimeInterval: Self.restartDelay) }
                do {
                    if reactivateSession { try AVAudioSession.sharedInstance().setActive(true) }
                    try installTapAndStart()
                    return
                } catch {
                    engine.inputNode.removeTap(onBus: 0)
                    lastError = error
                }
            }
            let detail = lastError?.localizedDescription ?? "unknown error"
            onCaptureLost?("The microphone could not restart after \(reason) (\(detail)), so recording stopped early.")
        }
    }

    private static let restartAttempts = 3
    private static let restartDelay = 0.3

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
        // On the control queue, after any restart in progress: later notifications see `stopped`.
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            control.async { [self] in
                stopped = true
                for o in observers { NotificationCenter.default.removeObserver(o) }
                observers.removeAll()
                engine.inputNode.removeTap(onBus: 0)
                engine.stop()
                done.resume()
            }
        }
        input?.finish()
        input = nil
        await consumer?.value
        consumer = nil
        finalSeconds = writer?.seconds ?? finalSeconds
        writer = nil  // releasing the AVAudioFile finalizes the WAV header
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        Self.running.withLock { $0 = false }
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
        // An empty array has no base address (the copy below would crash); the converter returns
        // one when it holds a whole buffer back as look-ahead, or after a conversion error.
        guard !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))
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
