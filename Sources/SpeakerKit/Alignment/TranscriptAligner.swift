import Foundation

/// Combines a transcript ("what was said, when") with a diarization ("who spoke, when")
/// into a speaker-attributed transcript. Pure application logic — no models.
///
/// Per word:
///   1. **Overlap**: pick the speaker segment that overlaps the word's time span the most.
///      Overlap (not a single point) is used because ASR word boundaries are coarse (80 ms frames)
///      and adjacent words can overlap each other by up to ~160 ms.
///   2. **Nearest**: if no segment overlaps (diarization drops short sounds like "yeah"),
///      take the closest segment within `maxGap` seconds.
///   3. **Unassigned**: otherwise leave the speaker empty rather than guess.
/// Then consecutive words with the same speaker are merged into turns.
///
/// Known limitation: one speaker per word. During overlapping speech, a word goes to whichever
/// speaker's segment covers more of it, which may not be the person who said it.
public struct TranscriptAligner: Sendable {
    /// Furthest a word may be from a segment and still be attributed to it (seconds).
    public let maxGap: Double

    public init(maxGap: Double = 1.0) {
        self.maxGap = maxGap
    }

    public func align(_ transcript: Transcript, _ diarization: Diarization) -> SpeakerTranscript {
        let words = transcript.words.map { attribute($0, diarization.segments) }
        return SpeakerTranscript(words: words, turns: Self.turns(from: words))
    }

    func attribute(_ word: Word, _ segments: [SpeakerSegment]) -> AttributedWord {
        // Brute force O(words × segments): ~260k comparisons for a 17-minute meeting, microseconds.
        // A two-pointer sweep over the time-sorted lists would be O(n + m) if this ever matters.
        var best: (segment: SpeakerSegment, overlap: Double)?
        var nearest: (segment: SpeakerSegment, gap: Double)?

        for segment in segments {
            let overlap = min(word.end, segment.end) - max(word.start, segment.start)
            if overlap > 0 {
                if overlap > (best?.overlap ?? 0) { best = (segment, overlap) }
            } else {
                let gap = -overlap  // distance between the two intervals
                if gap < (nearest?.gap ?? .infinity) { nearest = (segment, gap) }
            }
        }

        if let best {
            let duration = max(word.end - word.start, .ulpOfOne)
            return AttributedWord(word: word, speaker: best.segment.speaker, method: .overlap,
                                  overlapFraction: min(best.overlap / duration, 1))
        }
        if let nearest, nearest.gap <= maxGap {
            return AttributedWord(word: word, speaker: nearest.segment.speaker, method: .nearest,
                                  overlapFraction: 0)
        }
        return AttributedWord(word: word, speaker: nil, method: .unassigned, overlapFraction: 0)
    }

    /// Groups consecutive words with the same speaker into turns.
    public static func turns(from words: [AttributedWord]) -> [Turn] {
        var turns: [Turn] = []
        for w in words {
            if let last = turns.last, last.speaker == w.speaker {
                turns[turns.count - 1] = Turn(speaker: last.speaker, start: last.start, end: w.word.end,
                                              text: last.text + " " + w.word.text)
            } else {
                turns.append(Turn(speaker: w.speaker, start: w.word.start, end: w.word.end, text: w.word.text))
            }
        }
        return turns
    }
}

/// Final output: words with speakers, and the same words grouped into speaker turns.
public struct SpeakerTranscript: Sendable, Codable {
    public let words: [AttributedWord]
    public let turns: [Turn]

    public init(words: [AttributedWord], turns: [Turn]) {
        self.words = words
        self.turns = turns
    }
}

public struct AttributedWord: Sendable, Codable, Equatable {
    public enum Method: String, Sendable, Codable, CaseIterable {
        case overlap, nearest, unassigned
    }

    public let word: Word
    /// nil when no segment is close enough to attribute the word.
    public let speaker: String?
    public let method: Method
    /// Fraction of the word's duration covered by the chosen segment (0 unless `method == .overlap`).
    public let overlapFraction: Double

    public init(word: Word, speaker: String?, method: Method, overlapFraction: Double) {
        self.word = word
        self.speaker = speaker
        self.method = method
        self.overlapFraction = overlapFraction
    }
}

/// A run of consecutive words attributed to the same speaker. Times come from the words,
/// so they stay on the original audio timeline.
public struct Turn: Sendable, Codable, Equatable {
    public let speaker: String?
    public let start: Double
    public let end: Double
    public let text: String

    public init(speaker: String?, start: Double, end: Double, text: String) {
        self.speaker = speaker
        self.start = start
        self.end = end
        self.text = text
    }
}
