import CoreML
import Foundation

/// Puts saved names on live speakers while the session runs.
///
/// Per live speaker, whenever it has gained at least `minNewSpeech` seconds of solo speech since the
/// last attempt, take its latest ≤ `window` seconds of solo speech, compute a WeSpeaker voiceprint and
/// match it against the saved people (cosine ≥ threshold → name, else unknown). Each attempt replaces
/// the previous guess for that speaker.
///
/// Only the last `bufferSeconds` of audio are kept; a speaker's newest speech is always recent, so
/// that is enough.
public actor LiveNamer {
    public struct Guess: Sendable, Equatable {
        public let speaker: String
        public let match: VoiceprintMatcher.Match
        /// Compute time of this attempt (voiceprint + matching).
        public let seconds: Double
    }

    private var extractor: (any VoiceprintExtractor)?
    private let gallery: [String: [Float]]
    private let threshold: Double
    private let minNewSpeech: Double
    private let window: Double
    private let bufferSeconds: Double
    private let sampleRate = 16_000.0

    private var buffer: [Float] = []
    /// Session time of `buffer[0]`.
    private var bufferStart = 0.0
    private var attemptedAt: [String: Double] = [:]
    public private(set) var names: [String: String] = [:]

    public init(gallery: [String: [Float]], extractor: any VoiceprintExtractor = WeSpeakerVoiceprintExtractor(computeUnits: .cpuAndNeuralEngine),
                threshold: Double = VoiceprintMatcher.defaultThreshold, minNewSpeech: Double = 3,
                window: Double = 10, bufferSeconds: Double = 120) {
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
            if let name = match.name { names[speaker] = name } else { names[speaker] = nil }
            out.append(Guess(speaker: speaker, match: match, seconds: seconds))
        }
        return out
    }
}
