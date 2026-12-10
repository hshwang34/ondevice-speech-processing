import Foundation

/// Tags live caption words with the live speaker who is talking at each word's midpoint. Pure logic.
///
/// The midpoint (not the best overlap, as the offline `TranscriptAligner` does) because live segments
/// are still growing: a word at the edge of a tentative segment is better judged by where its centre
/// falls. When several speakers are active at the midpoint, the one covering more of the word wins
/// (ties: the smaller label). No speaker at the midpoint leaves the word unassigned.
public enum LiveAttribution {
    public static func attribute(_ words: [Word], _ segments: [SpeakerSegment]) -> [AttributedWord] {
        words.map { attribute($0, segments) }
    }

    public static func attribute(_ word: Word, _ segments: [SpeakerSegment]) -> AttributedWord {
        let mid = (word.start + word.end) / 2
        var best: (speaker: String, overlap: Double)?
        for s in segments where s.start <= mid && mid < s.end {
            let overlap = max(0, min(word.end, s.end) - max(word.start, s.start))
            if let b = best, overlap < b.overlap || (overlap == b.overlap && s.speaker >= b.speaker) { continue }
            best = (s.speaker, overlap)
        }
        guard let best else {
            return AttributedWord(word: word, speaker: nil, method: .unassigned, overlapFraction: 0)
        }
        let duration = max(word.end - word.start, .ulpOfOne)
        return AttributedWord(word: word, speaker: best.speaker, method: .overlap,
                              overlapFraction: min(best.overlap / duration, 1))
    }
}

/// Turns the streaming recognizer's sub-word tokens into words. Pure logic.
///
/// Tokens are SentencePiece pieces: a leading "▁" starts a new word ("▁meet", "ing"). Each token
/// carries the time (ms, session clock) of the encoder frame that emitted it; a word spans from its
/// first token's time to its last token's time plus one frame. Special tokens ("<EOU>", "<unk>")
/// are dropped.
public enum TokenWords {
    public static func words(tokens: [String], timestampsMs: [Int], frameMs: Int) -> [Word] {
        var out: [Word] = []
        var text = ""
        var startMs = 0
        var lastMs = 0
        func flush() {
            if !text.isEmpty {
                out.append(Word(text: text, start: Double(startMs) / 1000, end: Double(lastMs + frameMs) / 1000))
            }
            text = ""
        }
        for i in 0..<min(tokens.count, timestampsMs.count) {
            var piece = tokens[i]
            if piece.hasPrefix("<"), piece.hasSuffix(">") { continue }
            let startsWord = piece.hasPrefix("\u{2581}")
            if startsWord { piece.removeFirst() }
            if startsWord || text.isEmpty {
                flush()
                startMs = timestampsMs[i]
            }
            text += piece
            lastMs = timestampsMs[i]
        }
        flush()
        return out
    }
}
