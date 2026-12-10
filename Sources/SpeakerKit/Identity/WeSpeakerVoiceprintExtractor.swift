import CoreML
import FluidAudio
import Foundation

/// Voiceprints from the WeSpeaker ResNet speaker-embedding model (Core ML), run through
/// FluidAudio's `DiarizerManager`. The model reads a fixed 10 s window (160,000 samples) and
/// returns a 256-d L2-normalized vector; shorter audio is repeat-padded inside FluidAudio.
///
/// Longer audio is cut into near-equal chunks of at most 10 s (`Chunking.chunks`); each chunk's
/// embedding is averaged and renormalized (`Chunking.average`).
///
/// Concurrency: `DiarizerManager` is not `Sendable`, so it is created and used only inside this actor.
public actor WeSpeakerVoiceprintExtractor: VoiceprintExtractor {
    private static let window = 160_000
    private static let minSamples = 16_000

    private var manager: DiarizerManager?
    private let computeUnits: MLComputeUnits?

    /// - Parameter computeUnits: nil keeps FluidAudio's default (all units). Pass
    ///   `.cpuAndNeuralEngine` for work that may run while the app is in the background, where iOS
    ///   refuses GPU work.
    public init(computeUnits: MLComputeUnits? = nil) {
        self.computeUnits = computeUnits
    }

    public nonisolated var name: String { "wespeaker-fluidaudio-0.18.6" }

    public func prepare() async throws {
        // Downloads + compiles on first run; later runs load compiled models from cache.
        var configuration: MLModelConfiguration?
        if let computeUnits {
            let c = MLModelConfiguration()
            c.computeUnits = computeUnits
            configuration = c
        }
        let models = try await DiarizerModels.downloadIfNeeded(configuration: configuration)
        let m = DiarizerManager()
        m.initialize(models: models)
        manager = m
    }

    public func voiceprint(_ samples: [Float]) async throws -> [Float] {
        guard let manager else { throw VoiceprintError.notPrepared }
        guard samples.count >= Self.minSamples else { throw VoiceprintError.tooShort(samples: samples.count) }
        let embeddings = try Chunking.chunks(samples.count, window: Self.window).map {
            try manager.extractSpeakerEmbedding(from: samples[$0])
        }
        return Chunking.average(embeddings)
    }
}
