import FluidAudio
import Foundation

/// End-to-end neural diarization: one network maps audio frames directly to per-speaker activity
/// probabilities ("is speaker k talking in this 80–100 ms frame?"), for a fixed number of speaker
/// slots. Several slots can be on at once, so overlap is part of the model's output rather than
/// something reconstructed afterwards, which is the weak point of the modular pyannote pipeline.
///
/// Two models, both run through FluidAudio's shared `Diarizer` interface:
/// - Sortformer (NVIDIA, streaming v2.1): 4 speaker slots, 80 ms frames.
/// - LS-EEND (long-form streaming EEND): domain variants (AMI, CALLHOME, DIHARD II/III),
///   4–10 slots, 100 ms frames.
/// Both are streaming models; here they are fed the whole recording at once (`processComplete`).
///
/// Limits: a fixed slot count (5+ speakers merge or go missing); speaker slots are only consistent
/// within one recording (no voiceprints).
public actor EndToEndDiarizer: Diarizer {
    public enum Model: Sendable {
        case sortformer
        case lseend(LSEENDVariant)
    }

    private let model: Model
    /// Runs the loaded model over a whole recording. FluidAudio's diarizer objects are not
    /// `Sendable`; the closure captures one that is created and used only inside this actor.
    /// (A closure rather than an existential: FluidAudio's protocol is also named `Diarizer`, and
    /// its module name is shadowed by its own `FluidAudio` type, so it can't be spelled here.)
    private var run: (([Float], Double) throws -> DiarizerTimeline)?

    public init(_ model: Model) {
        self.model = model
    }

    public nonisolated var name: String {
        switch model {
        case .sortformer: "sortformer-v2.1"
        case .lseend(let v): "ls-eend-\(v)"
        }
    }

    public func prepare() async throws {
        switch model {
        case .sortformer:
            let config = SortformerConfig.default
            let models = try await SortformerModels.loadFromHuggingFace(config: config)
            let d = SortformerDiarizer(config: config)
            d.initialize(models: models)
            run = { samples, rate in
                try d.processComplete(samples, sourceSampleRate: rate, keepingEnrolledSpeakers: false,
                                      finalizeOnCompletion: true, progressCallback: nil)
            }
        case .lseend(let variant):
            let d = LSEENDDiarizer(timelineConfig: nil)
            try await d.initialize(variant: variant)
            run = { samples, rate in
                try d.processComplete(samples, sourceSampleRate: rate, keepingEnrolledSpeakers: false,
                                      finalizeOnCompletion: true, progressCallback: nil)
            }
        }
    }

    public func diarize(_ clip: AudioClip) async throws -> Diarization {
        guard let run else { throw DiarizerError.notPrepared }
        let timeline = try run(clip.samples, clip.sampleRate)

        // Each speaker slot becomes a label; slots that never activate are simply absent.
        var segments: [SpeakerSegment] = []
        for speaker in timeline.speakers.values {
            let label = "S\(speaker.index + 1)"
            for s in speaker.finalizedSegments where s.endTime > s.startTime {
                segments.append(SpeakerSegment(speaker: label, start: Double(s.startTime), end: Double(s.endTime)))
            }
        }
        segments.sort { ($0.start, $0.end) < ($1.start, $1.end) }
        return Diarization(engine: name, segments: segments, internalTimings: [:])
    }
}
