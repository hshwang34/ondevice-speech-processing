import Foundation
import SpeakerKit

/// Picks the audio where exactly one person talks. Speaker recognition is only meaningful on clean
/// single-voice audio, so enrollment and test clips are cut from these regions, never from overlap.
public enum SoloSpeech {
    /// Tolerance when deciding that two pieces touch, or that a clip fits in its region.
    private static let eps = 1e-9

    /// Per speaker: the time where they are the only active speaker, clipped to the UEM, with pieces
    /// that touch merged. A gap (silence or overlap) keeps pieces separate. Speakers with no solo
    /// time are absent from the result.
    public static func regions(_ segments: [SpeakerSegment], uem: ClosedRange<Double>) -> [String: [ClosedRange<Double>]] {
        var out: [String: [ClosedRange<Double>]] = [:]
        for piece in Timeline.sweep(segments) where piece.speakers.count == 1 {
            let lo = max(piece.start, uem.lowerBound)
            let hi = min(piece.end, uem.upperBound)
            guard hi > lo, let speaker = piece.speakers.first else { continue }
            if let last = out[speaker]?.last, abs(lo - last.upperBound) <= eps {
                out[speaker]![out[speaker]!.count - 1] = last.lowerBound...hi
            } else {
                out[speaker, default: []].append(lo...hi)
            }
        }
        return out
    }

    /// Enrollment audio: regions of at least `minRegion` seconds, in time order, the last one cut
    /// short so the total is at most `maxSeconds`. Returns `[]` if the total is under `minRegion`.
    public static func enrollment(_ regions: [ClosedRange<Double>], maxSeconds: Double = 30, minRegion: Double = 1.0) -> [ClosedRange<Double>] {
        var out: [ClosedRange<Double>] = []
        var used = 0.0
        for r in regions.sorted(by: { $0.lowerBound < $1.lowerBound }) where r.upperBound - r.lowerBound >= minRegion {
            let room = maxSeconds - used
            if room <= 0 { break }
            let length = r.upperBound - r.lowerBound
            if length <= room {
                out.append(r)
                used += length
            } else {
                out.append(r.lowerBound...(r.lowerBound + room))
                used += room
            }
        }
        return used < minRegion ? [] : out
    }

    /// Test clips: non-overlapping clips of exactly `length` seconds, each inside a single region.
    /// Whatever is left at the end of a region is dropped.
    public static func clips(_ regions: [ClosedRange<Double>], length: Double) -> [ClosedRange<Double>] {
        guard length > 0 else { return [] }
        var out: [ClosedRange<Double>] = []
        for r in regions.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            var k = 0.0
            while r.lowerBound + (k + 1) * length <= r.upperBound + eps {
                out.append((r.lowerBound + k * length)...(r.lowerBound + (k + 1) * length))
                k += 1
            }
        }
        return out
    }
}
