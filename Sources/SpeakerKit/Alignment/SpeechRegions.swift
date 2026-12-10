import Foundation

/// Time bookkeeping over speaker segments: where exactly one person talks ("solo" speech), and
/// picking stretches of it. Voiceprints are only reliable on single-voice audio, so both the live
/// namer and the after-session pass cut their audio from solo regions. Pure logic, no models.
public enum SpeechRegions {
    /// Splits the timeline at every segment boundary and lists who is active in each piece.
    /// Pieces with nobody active are omitted. O(n log n) in the number of segments.
    public static func sweep(_ segments: [SpeakerSegment]) -> [(start: Double, end: Double, speakers: Set<String>)] {
        // Events: +1 at a start, -1 at an end. Ends sort before starts at the same time so that
        // back-to-back segments of one speaker don't count as overlapping.
        var events: [(time: Double, delta: Int, speaker: String)] = []
        events.reserveCapacity(segments.count * 2)
        for s in segments where s.end > s.start {
            events.append((s.start, 1, s.speaker))
            events.append((s.end, -1, s.speaker))
        }
        events.sort { ($0.time, $0.delta) < ($1.time, $1.delta) }

        var active: [String: Int] = [:]
        var out: [(Double, Double, Set<String>)] = []
        var i = 0
        var previous: Double?
        while i < events.count {
            let t = events[i].time
            if let p = previous, t > p {
                let speakers = Set(active.filter { $0.value > 0 }.keys)
                if !speakers.isEmpty { out.append((p, t, speakers)) }
            }
            while i < events.count, events[i].time == t {
                active[events[i].speaker, default: 0] += events[i].delta
                i += 1
            }
            previous = t
        }
        return out
    }

    /// Per speaker, the time where they are the only one talking; touching pieces are merged.
    public static func solo(_ segments: [SpeakerSegment]) -> [String: [ClosedRange<Double>]] {
        var out: [String: [ClosedRange<Double>]] = [:]
        for piece in sweep(segments) where piece.speakers.count == 1 {
            let speaker = piece.speakers.first!
            if let last = out[speaker]?.last, abs(piece.start - last.upperBound) < 1e-9 {
                out[speaker]![out[speaker]!.count - 1] = last.lowerBound...piece.end
            } else {
                out[speaker, default: []].append(piece.start...piece.end)
            }
        }
        return out
    }

    /// Total seconds covered by `ranges` (assumed non-overlapping).
    public static func total(_ ranges: [ClosedRange<Double>]) -> Double {
        ranges.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) }
    }

    /// The most recent `maxSeconds` of `ranges`, in time order; the oldest piece is cut short.
    public static func latest(_ ranges: [ClosedRange<Double>], maxSeconds: Double) -> [ClosedRange<Double>] {
        var out: [ClosedRange<Double>] = []
        var used = 0.0
        for r in ranges.sorted(by: { $0.lowerBound > $1.lowerBound }) {
            let room = maxSeconds - used
            if room <= 0 { break }
            let length = r.upperBound - r.lowerBound
            if length <= room {
                out.append(r)
                used += length
            } else {
                out.append((r.upperBound - room)...r.upperBound)
                used += room
            }
        }
        return out.reversed()
    }

    /// The earliest `maxSeconds` of `ranges` made of pieces of at least `minRegion` seconds; when
    /// those add up to less than `minRegion`, falls back to every piece. Time order.
    public static func earliest(_ ranges: [ClosedRange<Double>], maxSeconds: Double,
                                minRegion: Double = 1.0) -> [ClosedRange<Double>] {
        let sorted = ranges.sorted { $0.lowerBound < $1.lowerBound }
        let long = sorted.filter { $0.upperBound - $0.lowerBound >= minRegion }
        let pool = total(long) >= minRegion ? long : sorted
        var out: [ClosedRange<Double>] = []
        var used = 0.0
        for r in pool {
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
        return out
    }

    /// The longest piece, trimmed to at most `maxSeconds` (from its start). Used for a play-back sample.
    public static func longest(_ ranges: [ClosedRange<Double>], maxSeconds: Double) -> ClosedRange<Double>? {
        guard let r = ranges.max(by: { ($0.upperBound - $0.lowerBound) < ($1.upperBound - $1.lowerBound) }) else {
            return nil
        }
        return r.lowerBound...min(r.upperBound, r.lowerBound + maxSeconds)
    }

    /// Concatenates the samples of `ranges` from 16 kHz audio that starts at `offsetSeconds`.
    /// Ranges are clipped to the available audio.
    public static func samples(_ ranges: [ClosedRange<Double>], from audio: [Float], sampleRate: Double = 16_000,
                               offsetSeconds: Double = 0) -> [Float] {
        var out: [Float] = []
        for r in ranges {
            let a = max(0, Int(((r.lowerBound - offsetSeconds) * sampleRate).rounded()))
            let b = min(audio.count, Int(((r.upperBound - offsetSeconds) * sampleRate).rounded()))
            if b > a { out.append(contentsOf: audio[a..<b]) }
        }
        return out
    }
}
