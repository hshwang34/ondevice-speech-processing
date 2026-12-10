import CoreML
import FluidAudio
import Foundation

/// Live "who is talking" from a streaming end-to-end diarizer in FluidAudio:
/// - LS-EEND: four domain variants (DIHARD III, AMI, CALLHOME, DIHARD II), a new frame every 100 ms;
///   runs on the CPU (FluidAudio's default for it). The models work on 8 kHz audio, so the 16 kHz
///   session audio is resampled here, with one converter for the whole session.
/// - Sortformer v2.1 (default): 4 slots, 80 ms frames, 16 kHz.
///
/// Audio goes in with `append` (16 kHz mono, session order); after each call the timeline holds
/// finalized segments (no longer change) and tentative ones (the model's current guess for the last
/// few hundred ms, may change). Labels are "S1", "S2", ... by slot, consistent within one session only.
/// Segments are cleaned before they leave (`LiveSegments.clean`): one speaker's segments never overlap
/// and never run past the audio received.
///
/// Concurrency: FluidAudio's diarizers are not `Sendable`. Each one is created in `prepare` and only
/// reached through closures stored on this actor (same pattern as `EndToEndDiarizer`).
public actor LiveDiarizer {
    public enum Engine: Sendable, Hashable {
        case lseend(LSEENDVariant)
        case sortformer

        /// The app's default, picked by measurement with live-replay (2026-12): Sortformer had the lowest
        /// live DER on AMI ES2004a among the models not trained on AMI (28.3% strict vs 37–58% for the
        /// LS-EEND DIHARD/CALLHOME variants), found both people in a two-speaker phone session, and its
        /// labels changed least against the careful pass (0.9% of words vs 5.1% for LS-EEND DIHARD III).
        /// LS-EEND AMI scored 17.7% on ES2004a (its own domain) but merged the two phone speakers.
        public static let `default` = Engine.sortformer

        /// Every engine, in the order a settings menu lists them.
        public static let all: [Engine] = [.sortformer, .lseend(.dihard3), .lseend(.ami), .lseend(.callhome),
                                           .lseend(.dihard2)]

        /// Stored with each session ("ls-eend-ls_eend_dih3", "sortformer-v2.1").
        public var name: String {
            switch self {
            case .lseend(let v): "ls-eend-\(v)"
            case .sortformer: "sortformer-v2.1"
            }
        }

        /// Short identifier for settings and command lines ("lseend-dihard3", "sortformer").
        public var id: String {
            switch self {
            case .lseend(.dihard3): "lseend-dihard3"
            case .lseend(.ami): "lseend-ami"
            case .lseend(.callhome): "lseend-callhome"
            case .lseend(.dihard2): "lseend-dihard2"
            case .sortformer: "sortformer"
            }
        }

        public init?(id: String) {
            guard let e = Engine.all.first(where: { $0.id == id }) else { return nil }
            self = e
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
    /// 16 kHz → the model's rate, when the model does not take 16 kHz (LS-EEND: 8 kHz).
    private var resampler: StreamConverter?
    /// 16 kHz samples received so far; segments are clipped to this.
    private var receivedSamples = 0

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
            // The model's own rate (8 kHz for every LS-EEND variant). Feeding 16 kHz audio as if it were
            // 8 kHz doubles every time stamp and halves every pitch, which is what made the live pass
            // label everyone "S1" and report twice the session's length of speech.
            let rate = Double(d.targetSampleRate ?? 8_000)
            resampler = rate == StreamConverter.defaultOutputRate ? nil : StreamConverter(outputRate: rate)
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
            resampler = nil  // Sortformer takes 16 kHz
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
        let input = try resampler?.convert(samples, sampleRate: StreamConverter.defaultOutputRate) ?? samples
        // Counted only once the audio is in the model (or held by the resampler), so segments are never
        // clipped to audio that failed to go in.
        if !input.isEmpty { try ops.add(input) }
        receivedSamples += samples.count
        guard !input.isEmpty else { return false }
        return try ops.process()
    }

    /// Seconds of 16 kHz audio received so far.
    public var audioSeconds: Double { Double(receivedSamples) / StreamConverter.defaultOutputRate }

    /// Current finalized + tentative segments, cleaned, sorted by start.
    public func segments() -> [SpeakerSegment] {
        LiveSegments.clean(ops?.segments() ?? [], audioSeconds: audioSeconds)
    }

    /// Flushes the resampler and the model's look-ahead and finalizes everything; returns the final
    /// live segments.
    public func finish() throws -> [SpeakerSegment] {
        guard let ops else { throw DiarizerError.notPrepared }
        if let tail = try resampler?.finish(), !tail.isEmpty { try ops.add(tail) }
        resampler = nil
        try ops.finalize()
        return LiveSegments.clean(ops.segments(), audioSeconds: audioSeconds)
    }

    public func cleanup() {
        ops?.cleanup()
        ops = nil
        resampler = nil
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

/// Cleaning of live speaker segments. Pure logic.
public enum LiveSegments {
    /// Per speaker: segments clipped to [0, `audioSeconds`], overlapping or touching ones merged, empty
    /// ones dropped. Different speakers may still overlap (people do talk at once). Sorted by start.
    public static func clean(_ segments: [SpeakerSegment], audioSeconds: Double) -> [SpeakerSegment] {
        var out: [SpeakerSegment] = []
        for (speaker, list) in Dictionary(grouping: segments, by: \.speaker) {
            var merged: [SpeakerSegment] = []
            for s in list.sorted(by: { ($0.start, $0.end) < ($1.start, $1.end) }) {
                let start = max(0, s.start), end = min(s.end, audioSeconds)
                guard end > start else { continue }
                if let last = merged.last, start <= last.end {
                    merged[merged.count - 1] = SpeakerSegment(speaker: speaker, start: last.start, end: max(last.end, end))
                } else {
                    merged.append(SpeakerSegment(speaker: speaker, start: start, end: end))
                }
            }
            out += merged
        }
        return out.sorted { ($0.start, $0.end, $0.speaker) < ($1.start, $1.end, $1.speaker) }
    }
}
