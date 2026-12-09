import Foundation
import SpeakerKit

/// Interval arithmetic over speaker segments. Shared by reference sanity checks (E1) and DER (E2).
public enum Timeline {
    /// Boundary sweep: splits the time axis at every segment start/end, and reports each elementary
    /// interval together with the set of speakers active across it. Everything else is a fold over this.
    public static func sweep(_ segments: [SpeakerSegment]) -> [(start: Double, end: Double, speakers: Set<String>)] {
        let cuts = Array(Set(segments.flatMap { [$0.start, $0.end] })).sorted()
        var out: [(Double, Double, Set<String>)] = []
        for (a, b) in zip(cuts, cuts.dropFirst()) where b > a {
            let mid = (a + b) / 2
            let active = Set(segments.lazy.filter { $0.start <= mid && mid < $0.end }.map(\.speaker))
            if !active.isEmpty { out.append((a, b, active)) }
        }
        return out
    }

    /// Seconds during which at least one speaker is active (overlap counted once).
    public static func speechTime(_ segments: [SpeakerSegment]) -> Double {
        sweep(segments).reduce(0) { $0 + $1.end - $1.start }
    }

    /// Seconds during which two or more speakers are active at once.
    public static func overlapTime(_ segments: [SpeakerSegment]) -> Double {
        sweep(segments).filter { $0.speakers.count > 1 }.reduce(0) { $0 + $1.end - $1.start }
    }

    /// Per-speaker active time (each speaker's own segments merged, so self-overlaps count once).
    public static func speakerTimes(_ segments: [SpeakerSegment]) -> [String: Double] {
        Dictionary(grouping: segments, by: \.speaker).mapValues(speechTime)
    }
}
