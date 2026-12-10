import Foundation

/// Live timing samples for one session, plus summaries. Pure, Codable (exported as JSON).
///
/// All delays are seconds on the session clock (0 = recording start):
/// - `captionDelays`: when a word was last updated on screen minus the word's end time.
/// - `speakerLabelDelays`: when a word first showed a speaker label minus the word's end time.
/// - `nameGuessSeconds`: compute time of one live naming attempt (voiceprint + matching).
/// - `captionChunkSeconds` / `diarizerChunkSeconds`: compute time per audio buffer handed to each model.
public struct LatencyLog: Sendable, Codable, Equatable {
    public var captionDelays: [Double] = []
    public var speakerLabelDelays: [Double] = []
    public var nameGuessSeconds: [Double] = []
    public var captionChunkSeconds: [Double] = []
    public var diarizerChunkSeconds: [Double] = []
    /// Seconds of audio the live models received.
    public var audioSeconds: Double = 0

    public init() {}

    public struct Summary: Sendable, Codable, Equatable {
        public let count: Int
        public let median: Double
        public let p90: Double
        public let max: Double
        public let mean: Double
    }

    /// Median (mean of the two middle values for an even count), p90 (nearest rank), max and mean;
    /// nil for no samples.
    public static func summarize(_ values: [Double]) -> Summary? {
        guard !values.isEmpty else { return nil }
        let s = values.sorted()
        let n = s.count
        let median = n % 2 == 1 ? s[n / 2] : (s[n / 2 - 1] + s[n / 2]) / 2
        let rank = Int((0.9 * Double(n)).rounded(.up))
        return Summary(count: n, median: median, p90: s[Swift.max(0, rank - 1)], max: s[n - 1],
                       mean: s.reduce(0, +) / Double(n))
    }

    /// Summaries keyed by series name; series without samples are absent.
    public var summaries: [String: Summary] {
        var out: [String: Summary] = [:]
        for (key, values) in [("captionDelay", captionDelays), ("speakerLabelDelay", speakerLabelDelays),
                              ("nameGuessSeconds", nameGuessSeconds), ("captionChunkSeconds", captionChunkSeconds),
                              ("diarizerChunkSeconds", diarizerChunkSeconds)] {
            if let s = Self.summarize(values) { out[key] = s }
        }
        return out
    }

    // Encode the summaries too, so the export reads on its own. Decoding ignores them.
    private enum CodingKeys: String, CodingKey {
        case captionDelays, speakerLabelDelays, nameGuessSeconds, captionChunkSeconds, diarizerChunkSeconds, audioSeconds
    }
    private enum DerivedKeys: String, CodingKey { case summaries }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(captionDelays, forKey: .captionDelays)
        try c.encode(speakerLabelDelays, forKey: .speakerLabelDelays)
        try c.encode(nameGuessSeconds, forKey: .nameGuessSeconds)
        try c.encode(captionChunkSeconds, forKey: .captionChunkSeconds)
        try c.encode(diarizerChunkSeconds, forKey: .diarizerChunkSeconds)
        try c.encode(audioSeconds, forKey: .audioSeconds)
        var d = encoder.container(keyedBy: DerivedKeys.self)
        try d.encode(summaries, forKey: .summaries)
    }
}

/// Measures caption delay per word. A word can grow after it first appears ("meet" → "meeting"),
/// so its delay is taken when it is complete — once a later word exists, or at the end of the
/// session — as (time of its last change) − (its final end time). Pure logic.
public struct CaptionDelayTracker: Sendable {
    private var lastText: [String] = []
    private var changedAt: [Double] = []
    private var recorded = 0

    public init() {}

    /// Feeds the full current word list seen at session time `now`; returns delays of words that
    /// just became complete.
    public mutating func update(_ words: [Word], now: Double) -> [Double] {
        for (i, w) in words.enumerated() {
            if i >= lastText.count {
                lastText.append(w.text)
                changedAt.append(now)
            } else if lastText[i] != w.text {
                lastText[i] = w.text
                changedAt[i] = now
            }
        }
        var out: [Double] = []
        while recorded < words.count - 1 {
            out.append(changedAt[recorded] - words[recorded].end)
            recorded += 1
        }
        return out
    }

    /// Delays of every word not yet recorded (call once, at the end).
    public mutating func finish(_ words: [Word]) -> [Double] {
        var out: [Double] = []
        while recorded < min(words.count, changedAt.count) {
            out.append(changedAt[recorded] - words[recorded].end)
            recorded += 1
        }
        return out
    }
}
