import CoreML
import FluidAudio
import Foundation

/// Live "who is talking" from a streaming end-to-end diarizer in FluidAudio:
/// - LS-EEND (default): DIHARD III variant (FluidAudio's default), a new frame every 100 ms; runs on
///   the CPU (FluidAudio's default for it).
/// - Sortformer v2.1: 4 slots, 80 ms frames; kept as a switch for comparison.
///
/// Audio goes in with `append`; after each call the timeline holds finalized segments (no longer
/// change) and tentative ones (the model's current guess for the last few hundred ms, may change).
/// Labels are "S1", "S2", ... by slot, consistent within one session only.
///
/// Concurrency: FluidAudio's diarizers are not `Sendable`. Each one is created in `prepare` and only
/// reached through closures stored on this actor (same pattern as `EndToEndDiarizer`).
public actor LiveDiarizer {
    public enum Engine: Sendable, Hashable {
        case lseend(LSEENDVariant)
        case sortformer

        public static let `default` = Engine.lseend(.dihard3)

        public var name: String {
            switch self {
            case .lseend(let v): "ls-eend-\(v)"
            case .sortformer: "sortformer-v2.1"
            }
        }
    }

    private struct Ops {
        let add: ([Float]) throws -> Void
        let process: () throws -> Bool
        let segments: () -> [SpeakerSegment]
        let finalize: () throws -> Void
        let cleanup: () -> Void
    }

    public let engine: Engine
    private var ops: Ops?

    public init(engine: Engine = .default) {
        self.engine = engine
    }

    public nonisolated var name: String { engine.name }

    public func prepare(progress: ModelProgress? = nil) async throws {
        var handler: ProgressHandler?
        if let progress { handler = { progress($0.fractionCompleted) } }
        switch engine {
        case .lseend(let variant):
            // Smoothing: a speaker must be on for 2 frames (200 ms) to start a segment and off for
            // 3 frames (300 ms) to end it, which stops labels flickering on single frames.
            let d = LSEENDDiarizer(timelineConfig: DiarizerTimelineConfig(minFramesOn: 2, minFramesOff: 3))
            try await d.initialize(variant: variant, progressHandler: handler)
            ops = Ops(add: { try d.addAudio($0, sourceSampleRate: nil) },
                      process: { try d.process() != nil },
                      segments: { Self.segments(d.timeline) },
                      finalize: { _ = try d.finalizeSession() },
                      cleanup: { d.cleanup() })
        case .sortformer:
            let config = SortformerConfig.default
            // CPU + Neural Engine: iOS refuses GPU work while the screen is locked.
            let models = try await SortformerModels.loadFromHuggingFace(config: config, computeUnits: .cpuAndNeuralEngine,
                                                                        progressHandler: handler)
            var timeline = DiarizerTimelineConfig.sortformerDefault
            timeline.minFramesOn = 3  // 240 ms on / off smoothing (80 ms frames)
            timeline.minFramesOff = 3
            let d = SortformerDiarizer(config: config, timelineConfig: timeline)
            d.initialize(models: models)
            ops = Ops(add: { try d.addAudio($0, sourceSampleRate: nil) },
                      process: { try d.process() != nil },
                      segments: { Self.segments(d.timeline) },
                      finalize: { _ = try d.finalizeSession() },
                      cleanup: { d.cleanup() })
        }
    }

    /// Feeds 16 kHz mono samples; true when the model produced new frames.
    public func append(_ samples: [Float]) throws -> Bool {
        guard let ops else { throw DiarizerError.notPrepared }
        try ops.add(samples)
        return try ops.process()
    }

    /// Current finalized + tentative segments, sorted by start.
    public func segments() -> [SpeakerSegment] {
        ops?.segments() ?? []
    }

    /// Flushes the model's look-ahead and finalizes everything; returns the final live segments.
    public func finish() throws -> [SpeakerSegment] {
        guard let ops else { throw DiarizerError.notPrepared }
        try ops.finalize()
        return ops.segments()
    }

    public func cleanup() {
        ops?.cleanup()
        ops = nil
    }

    private static func segments(_ timeline: DiarizerTimeline) -> [SpeakerSegment] {
        var out: [SpeakerSegment] = []
        for speaker in timeline.speakers.values {
            let label = "S\(speaker.index + 1)"
            for s in speaker.finalizedSegments + speaker.tentativeSegments where s.endTime > s.startTime {
                out.append(SpeakerSegment(speaker: label, start: Double(s.startTime), end: Double(s.endTime)))
            }
        }
        return out.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
    }
}
