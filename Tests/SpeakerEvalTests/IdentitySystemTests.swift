import Testing
@testable import SpeakerEval
import SpeakerKit

private func seg(_ s: String, _ a: Double, _ b: Double) -> SpeakerSegment { SpeakerSegment(speaker: s, start: a, end: b) }

@Suite("IdentitySystem")
struct IdentitySystemTests {
    @Test func belowThresholdIsNew() {
        let p = IdentitySystem.predict(voiceprints: ["S1": [1, 0]], gallery: ["alice": [0.6, 0.8]], threshold: 0.7)
        #expect(p["S1"]!.name == nil)
        #expect(abs(p["S1"]!.score! - 0.6) < 1e-6)
    }

    @Test func atOrAboveThresholdNamesBestAndTiesGoToSortedName() {
        let p = IdentitySystem.predict(voiceprints: ["S1": [1, 0]], gallery: ["bob": [1, 0], "alice": [1, 0]], threshold: 0.7)
        #expect(p["S1"]!.name == "alice")
    }

    @Test func sameNameMerges() {
        let (s, new) = IdentitySystem.relabel([seg("S1", 0, 2), seg("S2", 3, 5), seg("S3", 6, 8)],
                                              predictions: ["S1": "alice", "S2": "alice", "S3": nil])
        #expect(Set(s.map(\.speaker)) == ["alice", "new-1"]); #expect(new == ["new-1"])
    }

    @Test func newLabelsFollowFirstAppearanceAndMissingMeansNew() {
        // Unsorted input: S2 starts at 1, S1 at 5. S3 has no prediction entry.
        let (s, new) = IdentitySystem.relabel([seg("S1", 5, 6), seg("S2", 1, 2), seg("S3", 3, 4)],
                                              predictions: ["S1": nil, "S2": nil])
        #expect(s.map(\.speaker) == ["new-3", "new-1", "new-2"])
        #expect(new == ["new-1", "new-2", "new-3"])
    }

    @Test func outcomes() {
        let d = IdentitySystem.decisions(detected: ["S1", "S2", "S3"],
            predictions: ["S1": "alice", "S2": nil, "S3": nil],
            truthMapping: ["S1": "alice", "S2": "bob", "S3": "carol"], enrolled: ["alice", "bob"])
        #expect(d.map(\.outcome) == [.correct, .missedKnown, .correctlyNew])
    }

    @Test func wrongPersonWronglyNewAndNoVoiceprint() {
        let d = IdentitySystem.decisions(detected: ["S1", "S2", "S3"],
            predictions: ["S1": "bob", "S2": "alice", "S3": nil],
            truthMapping: ["S1": "alice", "S3": "alice"], enrolled: ["alice", "bob"],
            withoutVoiceprint: ["S3"])
        #expect(d.map(\.outcome) == [.wrongPerson, .strangerNamed, .noVoiceprint])
    }
}
