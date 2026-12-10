import CoreML
import FluidAudio
import Foundation

/// Offline modular diarization: pyannote community-1 pipeline via FluidAudio's `OfflineDiarizerManager`.
///
/// Model work (Core ML):
///   1. Segmentation — pyannote powerset model over 10 s sliding windows; per frame, which of up to
///      3 local speakers are active (including overlap).
///   2. Embedding — WeSpeaker ResNet turns each local speaker's audio in each window into a
///      256-d voice embedding.
/// Algorithmic work (FluidAudio, no neural net): PLDA projection + AHC warm start + VBx clustering
/// groups embeddings across windows into global speakers; reconstruction maps clusters back onto
/// the frame timeline.
/// Our work: convert results into `Diarization`.
///
/// Concurrency: `OfflineDiarizerManager` is not `Sendable`, so a long-lived instance stored here
/// can't be passed into its own (nonisolated) async methods under Swift 6 checking. Instead the
/// actor keeps the loaded models (`Sendable`, immutable Core ML handles) and each `diarize` call
/// builds a short-lived local manager around them. A local value is provably unshared, so the
/// compiler allows handing it to another executor. `initialize(models:)` is just an assignment.
public actor PyannoteOfflineDiarizer: Diarizer {
    private let config: OfflineDiarizerConfig
    private var models: OfflineDiarizerModels?
    private let computeUnits: MLComputeUnits?

    /// - Parameter computeUnits: nil keeps FluidAudio's default (all units).
    public init(config: OfflineDiarizerConfig = .default, computeUnits: MLComputeUnits? = nil) {
        self.config = config
        self.computeUnits = computeUnits
    }

    public nonisolated var name: String { "pyannote-community-1" }

    public func prepare() async throws {
        // Downloads + compiles on first run; later runs load compiled models from cache.
        // Compute units default to `.all` (Core ML may use CPU, GPU or ANE per layer);
        // the fbank feature model is pinned to CPU inside FluidAudio.
        var configuration: MLModelConfiguration?
        if let computeUnits {
            let c = MLModelConfiguration()
            c.computeUnits = computeUnits
            configuration = c
        }
        models = try await OfflineDiarizerModels.load(configuration: configuration)
    }

    public func diarize(_ clip: AudioClip) async throws -> Diarization {
        guard let models else { throw DiarizerError.notPrepared }
        let manager = OfflineDiarizerManager(config: config)
        manager.initialize(models: models)
        let result = try await manager.process(audio: clip.samples)

        // FluidAudio stores times as Float32 seconds: ~0.1 ms resolution at one hour, far finer
        // than the model's ~17 ms frame step, so widening to Double loses nothing that matters.
        let segments = result.segments
            .map { SpeakerSegment(speaker: $0.speakerId, start: Double($0.startTimeSeconds),
                                  end: Double($0.endTimeSeconds)) }
            .sorted { ($0.start, $0.end) < ($1.start, $1.end) }

        var timings: [String: Double] = [:]
        if let t = result.timings {
            timings = [
                "segmentation": t.segmentationSeconds,
                "embedding": t.embeddingExtractionSeconds,
                "clustering": t.speakerClusteringSeconds,
                "postProcessing": t.postProcessingSeconds,
            ]
        }
        return Diarization(engine: name, segments: segments, internalTimings: timings)
    }
}
