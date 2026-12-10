import Foundation
import Testing

@testable import SpeakerKit

private func seg(_ speaker: String, _ start: Double, _ end: Double) -> SpeakerSegment {
    SpeakerSegment(speaker: speaker, start: start, end: end)
}

// MARK: - LiveSegments: no self-overlap, no overrun

@Test func overlappingSegmentsOfOneSpeakerAreMerged() {
    // A finalized segment and a tentative one that re-covers its tail (what the timeline can hand back).
    let out = LiveSegments.clean([seg("S1", 0, 5), seg("S1", 4, 7), seg("S1", 7, 8), seg("S1", 9, 10)], audioSeconds: 20)
    #expect(out == [seg("S1", 0, 8), seg("S1", 9, 10)])
}

@Test func segmentsAreClippedToTheAudioReceived() {
    let out = LiveSegments.clean([seg("S1", 0, 5), seg("S1", 6, 12), seg("S2", 11, 13), seg("S1", -1, 0.5)],
                                 audioSeconds: 10)
    #expect(out == [seg("S1", 0, 5), seg("S1", 6, 10)])
}

@Test func differentSpeakersMayStillOverlap() {
    let out = LiveSegments.clean([seg("S2", 1, 3), seg("S1", 0, 2)], audioSeconds: 5)
    #expect(out == [seg("S1", 0, 2), seg("S2", 1, 3)])
}

@Test func cleanedSegmentsNeverOverlapThemselvesOrExceedTheAudio() {
    var rng = SystemRandomNumberGenerator()
    for _ in 0..<200 {
        let audio = Double.random(in: 1...60, using: &rng)
        let raw = (0..<Int.random(in: 0...40, using: &rng)).map { _ -> SpeakerSegment in
            let start = Double.random(in: -2...(audio + 5), using: &rng)
            return seg(["S1", "S2", "S3"].randomElement(using: &rng)!, start, start + Double.random(in: 0...8, using: &rng))
        }
        let out = LiveSegments.clean(raw, audioSeconds: audio)
        for (_, list) in Dictionary(grouping: out, by: \.speaker) {
            let sorted = list.sorted { $0.start < $1.start }
            for (a, b) in zip(sorted, sorted.dropFirst()) { #expect(a.end < b.start) }
            #expect(list.reduce(0) { $0 + $1.end - $1.start } <= audio + 1e-9)
        }
        #expect(out.allSatisfy { $0.start >= 0 && $0.end <= audio && $0.end > $0.start })
    }
}

// MARK: - Live naming decisions

private func decide(_ name: String?, _ misses: Int = 0, match: String?, _ scores: [String: Double]) -> LiveNamer.NameState {
    let best = scores.max { $0.value < $1.value }
    return LiveNamer.decide(.init(name: name, misses: misses), match: .init(name: match, score: best?.value),
                            scores: scores)
}

@Test func weakAttemptKeepsTheCurrentName() {
    #expect(decide("A", match: nil, ["A": 0.31, "B": 0.1]) == .init(name: "A"))
    #expect(decide(nil, match: nil, ["A": 0.31]) == .init())
}

@Test func firstMatchNamesTheSpeakerOnlyWhenItBeatsTheRunnerUp() {
    #expect(decide(nil, match: "A", ["A": 0.62, "B": 0.5]).name == "A")
    #expect(decide(nil, match: "A", ["A": 0.55, "B": 0.5]).name == nil)  // ambiguous: 0.05 apart
    #expect(decide(nil, match: "A", ["A": 0.55]).name == "A")  // nobody to compare with
}

@Test func switchingToSomeoneElseNeedsAClearMargin() {
    // A window straddling a turn change: both people score high (replayed session A13C, t ≈ 52 s).
    #expect(decide("Nara", match: "Jacob", ["Jacob": 0.78, "Nara": 0.52]).name == "Nara")
    // A clean window of the other person.
    #expect(decide("Nara", match: "Jacob", ["Jacob": 0.83, "Nara": 0.43]).name == "Jacob")
}

@Test func twoClearlyLowAttemptsInARowMakeTheSpeakerUnknownAgain() {
    // Below threshold − margin (0.2) once: kept, one miss.
    let once = decide("A", match: nil, ["A": 0.1, "B": 0.3])
    #expect(once == .init(name: "A", misses: 1))
    // Twice in a row: unknown.
    #expect(decide("A", once.misses, match: nil, ["A": 0.15, "B": 0.3]) == .init())
    // A middling score (≥ 0.2) in between resets the count.
    #expect(decide("A", 1, match: nil, ["A": 0.35, "B": 0.3]) == .init(name: "A"))
    // A match to someone else that is not clear enough still counts as a miss for the current name.
    #expect(decide("A", 1, match: "B", ["A": 0.15, "B": 0.52]) == .init(name: "B"))
    #expect(decide("A", 1, match: "B", ["A": 0.3, "B": 0.55]) == .init(name: "A"))
}

/// Voiceprint from the sign of the audio: > 0.5 → person A, < −0.5 → person B, else nobody.
private struct SignExtractor: VoiceprintExtractor {
    var name: String { "sign" }
    func prepare() async throws {}
    func voiceprint(_ samples: [Float]) async throws -> [Float] {
        let mean = samples.reduce(0, +) / Float(max(samples.count, 1))
        return mean > 0.5 ? [1, 0, 0] : mean < -0.5 ? [0, 1, 0] : [0, 0, 1]
    }
}

@Test func liveNamerKeepsANameThroughAWeakAttemptAndSwitchesOnAClearOne() async {
    let namer = LiveNamer(gallery: ["A": [1, 0, 0], "B": [0, 1, 0]], extractor: SignExtractor(), window: 3)
    let second = 16_000
    await namer.append([Float](repeating: 1, count: 5 * second))  // A talks 0–5 s
    var guesses = await namer.update(segments: [seg("S1", 0, 5)])
    #expect(guesses.map(\.name) == ["A"])

    await namer.append([Float](repeating: 0, count: 5 * second))  // 5–10 s: no recognizable voice
    guesses = await namer.update(segments: [seg("S1", 0, 10)])
    #expect(guesses.count == 1 && guesses[0].match.name == nil && guesses[0].name == "A")

    await namer.append([Float](repeating: -1, count: 5 * second))  // 10–15 s: B under the same label
    guesses = await namer.update(segments: [seg("S1", 0, 15)])
    #expect(guesses.map(\.name) == ["B"])
    let names = await namer.names
    #expect(names == ["S1": "B"])
    let attempts = await namer.attempts
    #expect(attempts.map(\.name) == ["A", "A", "B"])
    #expect(attempts[1].best != nil && attempts[1].score == 0)
}

// MARK: - Engines and resampling

@Test func engineIdsRoundTrip() {
    for e in LiveDiarizer.Engine.all { #expect(LiveDiarizer.Engine(id: e.id) == e) }
    #expect(LiveDiarizer.Engine(id: "nope") == nil)
    #expect(LiveDiarizer.Engine.all.contains(.default))
}

@Test func streamingDownsampleTo8kKeepsTheDuration() throws {
    // LS-EEND takes 8 kHz: 85 ms chunks of 16 kHz audio must come out as exactly half the samples,
    // or every live time stamp drifts.
    let samples: [Float] = (0..<160_000).map { Float(sin(2 * Double.pi * 300 * Double($0) / 16_000) * 0.5) }
    let c = StreamConverter(outputRate: 8_000)
    var out: [Float] = []
    var i = 0
    while i < samples.count {
        let end = min(i + 1_360, samples.count)
        out += try c.convert(Array(samples[i..<end]), sampleRate: 16_000)
        i = end
    }
    out += try c.finish()
    #expect(abs(out.count - 80_000) <= 1)
}
