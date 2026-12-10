import AVFoundation
import CoreML
import FluidAudio
import Foundation

/// Progress callback for model downloads: fraction complete in [0, 1].
public typealias ModelProgress = @Sendable (Double) -> Void

/// Live captions from FluidAudio's streaming Parakeet EOU model (120M, English), 320 ms variant:
/// every 320 ms of new audio the encoder emits 4 frames (80 ms each) and the RNN-T decoder adds the
/// sub-word tokens it hears. Tokens are never revised, so earlier words are stable; only the last
/// word can still grow.
///
/// After the model confirms an end of utterance (1.28 s of silence after the EOU head fires) the
/// decoder is re-armed, which keeps the transcript and timestamps but resets the decoding state,
/// as FluidAudio recommends; without it, speech right after a pause can be dropped.
///
/// Times are seconds on the session clock: sample 0 of the audio handed to `append` is t = 0.
public actor LiveCaptioner {
    public static let chunkSize: StreamingChunkSize = .ms320

    private let manager = StreamingEouAsrManager(configuration: LiveCaptioner.modelConfiguration(),
                                                 chunkSize: LiveCaptioner.chunkSize)
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1,
                                       interleaved: false)!
    /// Duration of one encoder output frame: shift samples / valid frames per chunk (80 ms for 320 ms).
    private let frameMs = LiveCaptioner.chunkSize.shiftSamples * 1000 / (16_000 * LiveCaptioner.chunkSize.validOutputLen)
    private var tokenCount = 0
    /// Mirror of the manager's input buffer length: the model runs once this reaches a full chunk,
    /// then the buffer shifts by 320 ms. Used only to tell calls that ran the model from those that
    /// just buffered audio.
    private var pendingSamples = 0
    public private(set) var words: [Word] = []

    public init() {}

    /// CPU + Neural Engine only: recording continues with the screen locked, and iOS refuses GPU
    /// work from background apps.
    static func modelConfiguration() -> MLModelConfiguration {
        let c = MLModelConfiguration()
        c.computeUnits = .cpuAndNeuralEngine
        return c
    }

    public nonisolated var name: String { "parakeet-eou-120m-320ms" }

    /// Downloads (first time) and loads the models.
    public func prepare(progress: ModelProgress? = nil) async throws {
        var handler: ProgressHandler?
        if let progress { handler = { progress($0.fractionCompleted) } }
        try await manager.loadModels(to: nil, configuration: nil, progressHandler: handler)
    }

    public struct AppendResult: Sendable {
        /// The full word list when new tokens were decoded, else nil.
        public let words: [Word]?
        /// Whether this call ran the model at least once (rather than only buffering audio).
        public let decoded: Bool
    }

    /// Feeds 16 kHz mono samples.
    public func append(_ samples: [Float]) async throws -> AppendResult {
        guard !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))
        else { return AppendResult(words: nil, decoded: false) }
        pendingSamples += samples.count
        var decoded = false
        while pendingSamples >= Self.chunkSize.chunkSamples {
            pendingSamples -= Self.chunkSize.shiftSamples
            decoded = true
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src in
            buffer.floatChannelData![0].update(from: src.baseAddress!, count: samples.count)
        }
        _ = try await manager.process(audioBuffer: buffer)
        if await manager.eouDetected {
            try await manager.rearm(keepTranscript: true)
        }
        return AppendResult(words: await refresh(), decoded: decoded)
    }

    /// Pushes the last partial chunk through (padding with silence) and returns all words.
    public func flush() async throws -> [Word] {
        await manager.injectSilence(Double(Self.chunkSize.chunkSamples) / 16_000)
        try await manager.processBufferedAudio()
        _ = await refresh()
        return words
    }

    /// Unloads the models.
    public func cleanup() async {
        await manager.cleanup()
    }

    private func refresh() async -> [Word]? {
        let timestamps = await manager.getTokenTimestampsMs()
        guard timestamps.count != tokenCount else { return nil }
        let tokens = await manager.getRawTokenStrings()
        tokenCount = timestamps.count
        words = TokenWords.words(tokens: tokens, timestampsMs: timestamps, frameMs: frameMs)
        return words
    }
}
