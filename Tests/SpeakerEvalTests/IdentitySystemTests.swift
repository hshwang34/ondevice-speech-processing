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

    private func newDecision(_ d: String, truth: String?) -> SpeakerDecision {
        SpeakerDecision(detected: d, predicted: nil, bestScore: 0.1, truth: truth,
                        outcome: .correctlyNew)
    }

    @Test func learnsUnenrolledPersonWithEnoughSolo() {
        let r = IdentitySystem.learn(decisions: [newDecision("S1", truth: "carol")],
            soloSeconds: ["S1": 12], voiceprints: ["S1": [1, 0]], gallery: ["alice": [0, 1]])
        #expect(r.added == ["carol": [1, 0]])
        #expect(r.learned.map(\.person) == ["carol"]); #expect(r.learned[0].detected == "S1")
        #expect(r.learned[0].soloSeconds == 12)
        #expect(r.skippedUnmapped == 0); #expect(r.skippedAlreadyKnown == 0)
    }

    @Test func skipsBelowMinimumSolo() {
        let r = IdentitySystem.learn(decisions: [newDecision("S1", truth: "carol")],
            soloSeconds: ["S1": 9], voiceprints: ["S1": [1, 0]], gallery: [:])
        #expect(r.added.isEmpty); #expect(r.learned.isEmpty)
    }

    @Test func skipsAlreadyKnownAndCountsIt() {
        let r = IdentitySystem.learn(decisions: [newDecision("S1", truth: "alice")],
            soloSeconds: ["S1": 30], voiceprints: ["S1": [1, 0]], gallery: ["alice": [0, 1]])
        #expect(r.added.isEmpty); #expect(r.skippedAlreadyKnown == 1)
    }

    @Test func skipsUnmappedAndCountsIt() {
        let r = IdentitySystem.learn(decisions: [newDecision("S1", truth: nil)],
            soloSeconds: ["S1": 30], voiceprints: ["S1": [1, 0]], gallery: [:])
        #expect(r.added.isEmpty); #expect(r.skippedUnmapped == 1)
    }

    @Test func moreSoloSecondsWinsWhenTwoSpeakersMapToSamePerson() {
        let r = IdentitySystem.learn(decisions: [newDecision("S1", truth: "carol"), newDecision("S2", truth: "carol")],
            soloSeconds: ["S1": 11, "S2": 20], voiceprints: ["S1": [1, 0], "S2": [0, 1]], gallery: [:])
        #expect(r.added == ["carol": [0, 1]]); #expect(r.learned.map(\.detected) == ["S2"])
    }

    @Test func soloTieKeepsSmallerDetectedLabel() {
        let r = IdentitySystem.learn(decisions: [newDecision("S2", truth: "carol"), newDecision("S1", truth: "carol")],
            soloSeconds: ["S1": 15, "S2": 15], voiceprints: ["S1": [1, 0], "S2": [0, 1]], gallery: [:])
        #expect(r.learned.map(\.detected) == ["S1"])
    }

    @Test func namedPredictionsAndNoVoiceprintAreNeverLearned() {
        let named = SpeakerDecision(detected: "S1", predicted: "alice", bestScore: 0.9, truth: "carol", outcome: .wrongPerson)
        let none = SpeakerDecision(detected: "S2", predicted: nil, bestScore: nil, truth: "dave", outcome: .noVoiceprint)
        let r = IdentitySystem.learn(decisions: [named, none], soloSeconds: ["S1": 30, "S2": 30],
            voiceprints: ["S1": [1, 0], "S2": [0, 1]], gallery: [:])
        #expect(r.added.isEmpty); #expect(r.skippedUnmapped == 0); #expect(r.skippedAlreadyKnown == 0)
    }
}

@Suite("Learning summary")
struct LearningSummaryTests {
    private typealias L = IdentityReport.System.Learning
    private let meetings = ["S1a", "S1b", "S1c", "S1d"]

    @Test func everyoneNamedByTheLastLearnedMeeting() {
        let learned = [IdentityReport.System.Learned(person: "C", meeting: "S1b", detected: "1", soloSeconds: 20),
                       IdentityReport.System.Learned(person: "D", meeting: "S1c", detected: "2", soloSeconds: 15)]
        let s = L.summarize(series: "S1", meetings: meetings, everyone: ["A", "B", "C", "D"], enrolled: ["A", "B"],
                            learned: learned, skippedUnmapped: 1, skippedAlreadyKnown: 2)
        #expect(s.namedAfter == ["A": "S1a", "B": "S1a", "C": "S1b", "D": "S1c"])
        #expect(s.everyoneNamedBy == "S1c")
        #expect(s.neverNamed.isEmpty)
    }

    @Test func someoneNeverNamedLeavesEveryoneNamedByNil() {
        let s = L.summarize(series: "S1", meetings: meetings, everyone: ["A", "B", "C"], enrolled: ["A", "B"],
                            learned: [], skippedUnmapped: 0, skippedAlreadyKnown: 0)
        #expect(s.everyoneNamedBy == nil)
        #expect(s.neverNamed == ["C"])
        #expect(s.namedAfter == ["A": "S1a", "B": "S1a"])
    }

    @Test func allEnrolledIsNamedByMeetingA() {
        let s = L.summarize(series: "S1", meetings: meetings, everyone: ["A"], enrolled: ["A"],
                            learned: [], skippedUnmapped: 0, skippedAlreadyKnown: 0)
        #expect(s.everyoneNamedBy == "S1a")
    }
}
