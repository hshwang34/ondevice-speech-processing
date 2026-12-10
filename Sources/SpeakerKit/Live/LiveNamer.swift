import CoreML
import Foundation

/// Puts saved names on live speakers while the session runs.
///
/// Per live speaker, whenever it has gained at least `minNewSpeech` seconds of solo speech since the
/// last attempt, take its latest ≤ `window` seconds of solo speech, compute a WeSpeaker voiceprint and
/// match it against the saved people (cosine ≥ threshold → a match).
///
/// Names improve over the session rather than flicker (`decide`): a match sets the name; a match to
/// someone else replaces it only when it is clearly better; an attempt below the threshold leaves the
/// current name alone. Every attempt is logged with its scores.
///
/// Only the last `bufferSeconds` of audio are kept; a speaker's newest speech is always recent, so
/// that is enough.
public actor LiveNamer {
    public struct Guess: Sendable, Equatable {
        public let speaker: String
        public let match: VoiceprintMatcher.Match
        /// The speaker's name after this attempt (`decide`), nil while still unknown.
        public let name: String?
        /// Compute time of this attempt (voiceprint + matching).
        public let seconds: Double
    }

    /// One naming attempt, kept with the session for diagnosis.
    public struct Attempt: Sendable, Codable, Equatable {
        /// Live label.
        public let speaker: String
        /// Session time of the newest audio the namer had (end of its buffer).
        public let at: Double
        /// Seconds of solo speech the voiceprint was computed from.
        public let audioSeconds: Double
        /// Best-scoring saved person and their cosine, whether or not it reached the threshold.
        public let best: String?
        public let score: Double?
        /// Cosine against every saved person.
        public let scores: [String: Double]
        /// Name after this attempt.
        public let name: String?
        public let seconds: Double
    }

    /// The name a live speaker carries after an attempt. Pure logic.
    /// - No match (best score below the threshold) keeps the current name: one weak attempt (a cough,
    ///   crosstalk, a short window) must not erase a name recognized before.
    /// - A match names a speaker who has no name yet.
    /// - A match to someone else replaces the current name only when it is confident: the new person
    ///   beats the current one by at least `switchMargin` in this attempt. Windows that straddle a
    ///   turn change (the live labels lag the voices by a few hundred ms) score both people high,
    ///   e.g. 0.78 vs 0.52; clean windows separate them by 0.4 or more.
    public static func decide(current: String?, match: VoiceprintMatcher.Match, scores: [String: Double],
                              switchMargin: Double = LiveNamer.defaultSwitchMargin) -> String? {
        guard let new = match.name, let score = match.score else { return current }
        guard let current, current != new else { return new }
        return score - (scores[current] ?? -1) >= switchMargin ? new : current
    }

    /// See `decide`; set from replays of real sessions (live-replay).
    public static let defaultSwitchMargin = 0.3

    private var extractor: (any VoiceprintExtractor)?
    private let gallery: [String: [Float]]
    private let threshold: Double
    private let switchMargin: Double
    private let minNewSpeech: Double
    private let window: Double
    private let bufferSeconds: Double
    private let sampleRate = 16_000.0

    private var buffer: [Float] = []
    /// Session time of `buffer[0]`.
    private var bufferStart = 0.0
    private var attemptedAt: [String: Double] = [:]
    public private(set) var names: [String: String] = [:]
    public private(set) var attempts: [Attempt] = []

    public init(gallery: [String: [Float]], extractor: any VoiceprintExtractor = WeSpeakerVoiceprintExtractor(computeUnits: .cpuAndNeuralEngine),
                threshold: Double = VoiceprintMatcher.defaultThreshold,
                switchMargin: Double = LiveNamer.defaultSwitchMargin, minNewSpeech: Double = 3,
                window: Double = 10, bufferSeconds: Double = 120) {
        self.switchMargin = switchMargin
        self.gallery = gallery
        self.extractor = extractor
        self.threshold = threshold
        self.minNewSpeech = minNewSpeech
        self.window = window
        self.bufferSeconds = bufferSeconds
    }

    /// Nothing to recognize when no one is saved; callers can skip naming entirely.
    public nonisolated var isActive: Bool { !gallery.isEmpty }

    public func prepare() async throws {
        guard isActive else { return }
        try await extractor?.prepare()
    }

    /// Releases the voiceprint model and the audio buffer.
    public func cleanup() {
        extractor = nil
        buffer = []
    }

    /// Appends 16 kHz mono samples (session order) and drops audio older than `bufferSeconds`.
    public func append(_ samples: [Float]) {
        guard isActive else { return }
        buffer.append(contentsOf: samples)
        let keep = Int(bufferSeconds * sampleRate)
        if buffer.count > keep + Int(sampleRate * 10) {  // trim in steps, not every call
            let drop = buffer.count - keep
            buffer.removeFirst(drop)
            bufferStart += Double(drop) / sampleRate
        }
    }

    /// Runs naming attempts for speakers with enough new speech; returns the new guesses.
    public func update(segments: [SpeakerSegment]) async -> [Guess] {
        guard isActive, let extractor else { return [] }
        var out: [Guess] = []
        for (speaker, regions) in SpeechRegions.solo(segments).sorted(by: { $0.key < $1.key }) {
            let total = SpeechRegions.total(regions)
            guard total - (attemptedAt[speaker] ?? 0) >= minNewSpeech else { continue }
            let available = regions.compactMap { r -> ClosedRange<Double>? in
                let lo = max(r.lowerBound, bufferStart)
                return r.upperBound > lo ? lo...r.upperBound : nil
            }
            let audio = SpeechRegions.samples(SpeechRegions.latest(available, maxSeconds: window), from: buffer,
                                              sampleRate: sampleRate, offsetSeconds: bufferStart)
            guard audio.count >= Int(sampleRate) else { continue }
            attemptedAt[speaker] = total
            let clock = ContinuousClock()
            let start = clock.now
            guard let vp = try? await extractor.voiceprint(audio) else { continue }
            let match = VoiceprintMatcher.best(vp, gallery: gallery, threshold: threshold)
            let c = (clock.now - start).components
            let seconds = Double(c.seconds) + Double(c.attoseconds) / 1e18
            let scores = gallery.mapValues { VoiceprintMatcher.cosine(vp, $0) }
            let name = Self.decide(current: names[speaker], match: match, scores: scores, switchMargin: switchMargin)
            names[speaker] = name
            let bestName = scores.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
            attempts.append(Attempt(speaker: speaker, at: bufferStart + Double(buffer.count) / sampleRate,
                                    audioSeconds: Double(audio.count) / sampleRate, best: bestName,
                                    score: match.score, scores: scores, name: name, seconds: seconds))
            out.append(Guess(speaker: speaker, match: match, name: name, seconds: seconds))
        }
        return out
    }
}
