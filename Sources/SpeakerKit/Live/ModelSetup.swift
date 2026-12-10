import FluidAudio
import Foundation

/// Downloads every model the app uses, once, so later sessions work offline. FluidAudio caches the
/// compiled models in Application Support; each loader here returns at once when the cache is warm.
/// Models are loaded one at a time and released right after, so setup never holds them all in memory.
public enum ModelSetup {
    public struct Step: Sendable {
        public let title: String
        let run: @Sendable (ProgressHandler?) async throws -> Void
    }

    public static let steps: [Step] = [
        Step(title: "Live captions") { handler in
            let m = StreamingEouAsrManager(chunkSize: LiveCaptioner.chunkSize)
            try await m.loadModels(to: nil, configuration: nil, progressHandler: handler)
            await m.cleanup()
        },
        Step(title: "Live speakers (LS-EEND)") { handler in
            // The default variant; the others download the first time they are picked in settings.
            var variant = LSEENDVariant.dihard3
            if case .lseend(let v) = LiveDiarizer.Engine.default { variant = v }
            _ = try await LSEENDModel.loadFromHuggingFace(variant: variant, progressHandler: handler)
        },
        Step(title: "Live speakers (Sortformer)") { handler in
            _ = try await SortformerModels.loadFromHuggingFace(config: .default, progressHandler: handler)
        },
        Step(title: "Voiceprints") { handler in
            _ = try await DiarizerModels.downloadIfNeeded(progressHandler: handler)
        },
        Step(title: "Speakers after the session") { handler in
            _ = try await OfflineDiarizerModels.load(progressHandler: handler)
        },
        Step(title: "Transcription after the session") { handler in
            _ = try await AsrModels.downloadAndLoad(version: .ultra, progressHandler: handler)
        },
    ]

    /// Runs every step in order. `progress(stepIndex, fractionOfStep)`.
    public static func downloadAll(progress: @escaping @Sendable (Int, Double) -> Void) async throws {
        for (i, step) in steps.enumerated() {
            progress(i, 0)
            try await step.run { progress(i, $0.fractionCompleted) }
            progress(i, 1)
        }
    }
}
