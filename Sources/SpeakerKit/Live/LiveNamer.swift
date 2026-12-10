import CoreML
import Foundation

/// Puts saved names on live speakers while the session runs.
///
/// Per live speaker, whenever it has gained at least `minNewSpeech` seconds of solo speech since the
/// last attempt, take its latest ≤ `window` seconds of solo speech, compute a WeSpeaker voiceprint and
/// match it against the saved people (cosine ≥ threshold → a match).
///
/// Names improve over the session rather than flicker (`decide`): a clear match sets the name; a match
/// to someone else replaces it only when it is clearly better; one weak attempt leaves it alone, two
/// clearly low ones in a row make the speaker unknown again. Every attempt is logged with its scores.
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

    /// A live speaker's naming state: the name shown and how many attempts in a row have scored
    /// that person clearly low.
    public struct NameState: Sendable, Equatable {
        public var name: String?
        public var misses: Int

        public init(name: String? = nil, misses: Int = 0) {
            self.name = name
            self.misses = misses
        }
    }

    /// The naming state after an attempt. Pure logic.
    /// - First name: the best person must reach the threshold and beat the runner-up (if any) by at
    ///   least `firstMargin`, so an ambiguous window does not name anyone.
    /// - Same person matched again: kept, misses reset.
    /// - Another person matched: replaces the name only when they beat the current person by at least
    ///   `switchMargin` in this attempt. Windows that straddle a turn change (the live labels lag the
    ///   voices by a few hundred ms) score both people high, e.g. 0.78 vs 0.52; clean windows
    ///   separate them by 0.4 or more.
    /// - Otherwise the name stays, unless the current person scored below `threshold − switchMargin`
    ///   in `missesToClear` attempts in a row: then the speaker is unknown again. One weak attempt (a
    ///   cough, crosstalk) never erases a name, but a wrong name does not stick for the whole session.
    public static func decide(_ state: NameState, match: VoiceprintMatcher.Match, scores: [String: Double],
                              threshold: Double = VoiceprintMatcher.defaultThreshold,
                              switchMargin: Double = LiveNamer.defaultSwitchMargin,
                              firstMargin: Double = LiveNamer.defaultFirstMargin,
                              missesToClear: Int = LiveNamer.defaultMissesToClear) -> NameState {
        guard let current = state.name else {
            guard let new = match.name, let score = match.score else { return state }
            let runnerUp = scores.filter { $0.key != new }.values.max()
            let clear = runnerUp.map { score - $0 >= firstMargin } ?? true
            return clear ? NameState(name: new) : state
        }
        if let new = match.name, let score = match.score {
            if new == current { return NameState(name: current) }
            if score - (scores[current] ?? -1) >= switchMargin { return NameState(name: new) }
        }
        guard (scores[current] ?? -1) < threshold - switchMargin else { return NameState(name: current) }
        let misses = state.misses + 1
        return misses >= missesToClear ? NameState() : NameState(name: current, misses: misses)
    }

    /// See `decide`; set from replays of real sessions (live-replay).
    public static let defaultSwitchMargin = 0.3
    public static let defaultFirstMargin = 0.1
    public static let defaultMissesToClear = 2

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
    private var states: [String: NameState] = [:]
    /// Live label → current name.
    public var names: [String: String] { states.compactMapValues(\.name) }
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
            let state = Self.decide(states[speaker] ?? NameState(), match: match, scores: scores,
                                    threshold: threshold, switchMargin: switchMargin)
            states[speaker] = state
            let name = state.name
            let bestName = scores.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
            attempts.append(Attempt(speaker: speaker, at: bufferStart + Double(buffer.count) / sampleRate,
                                    audioSeconds: Double(audio.count) / sampleRate, best: bestName,
                                    score: match.score, scores: scores, name: name, seconds: seconds))
            out.append(Guess(speaker: speaker, match: match, name: name, seconds: seconds))
        }
        return out
    }
}
