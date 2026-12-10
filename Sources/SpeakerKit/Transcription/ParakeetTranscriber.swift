import CoreML
import FluidAudio
import Foundation

/// Parakeet TDT transcription via FluidAudio's `AsrManager`.
///
/// Model work (FluidAudio + Core ML): mel spectrogram, FastConformer encoder (Neural Engine),
/// TDT decoder/joint network emitting sub-word tokens with frame timestamps.
/// Our work: pick the model version, convert FluidAudio's result into `Transcript`.
public final class ParakeetTranscriber: Transcriber {
    public let version: AsrModelVersion
    /// `AsrManager` is an actor: model state is only touched from its own executor,
    /// which is what makes this class safe to share across tasks.
    private let manager = AsrManager(config: .default)

    private let computeUnits: MLComputeUnits?

    /// - Parameter computeUnits: nil keeps FluidAudio's defaults.
    public init(version: AsrModelVersion = .ultra, computeUnits: MLComputeUnits? = nil) {
        self.version = version
        self.computeUnits = computeUnits
    }

    public var name: String { "parakeet-\(version)" }

    public func prepare() async throws {
        // First run downloads from Hugging Face into FluidAudio's cache, then Core ML compiles
        // the models for this machine's Neural Engine. Later runs load from cache.
        var configuration: MLModelConfiguration?
        if let computeUnits {
            let c = MLModelConfiguration()
            c.computeUnits = computeUnits
            configuration = c
        }
        let models = try await AsrModels.downloadAndLoad(configuration: configuration, version: version,
                                                         encoderComputeUnits: computeUnits)
        try await manager.loadModels(models)
    }

    public func transcribe(_ clip: AudioClip) async throws -> Transcript {
        // TDT decoder state (LSTM hidden/cell) carried across the ~15 s windows FluidAudio
        // splits long audio into. Fresh state per file: no context leaks between recordings.
        var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        let result = try await manager.transcribe(clip.samples, decoderState: &state)

        // Tokens are sub-word pieces ("▁meet", "ing"); merge them into words, keeping the
        // first token's start and last token's end. Times are already relative to sample 0.
        let words = buildWordTimings(from: result.tokenTimings ?? []).map {
            Word(text: $0.word, start: $0.startTime, end: $0.endTime)
        }
        return Transcript(engine: name, text: result.text, words: words, confidence: result.confidence)
    }
}
