import Testing
@testable import SpeakerEval
import SpeakerKit

private func seg(_ s: String, _ a: Double, _ b: Double) -> SpeakerSegment { SpeakerSegment(speaker: s, start: a, end: b) }

@Suite("DER")
struct DERTests {
    let uem = 0.0...10.0

    @Test func perfectHypothesisWithDifferentLabelsScoresZero() {
        let ref = [seg("alice", 0, 4), seg("bob", 5, 9)]
        let hyp = [seg("S2", 0, 4), seg("S1", 5, 9)]
        let r = DER.score(reference: ref, hypothesis: hyp, uem: uem, settings: .strict)
        #expect(r.der == 0)
        #expect(r.mapping == ["S2": "alice", "S1": "bob"])
    }

    @Test func missedFalseAlarmAndConfusionAreSeparated() {
        // alice 0–4 fully found; bob 5–9: 5–7 labelled as alice's cluster (confusion), 7–9 missed;
        // hypothesis also speaks 9.5–10 where nobody does (false alarm).
        let ref = [seg("alice", 0, 4), seg("bob", 5, 9)]
        let hyp = [seg("A", 0, 4), seg("A", 5, 7), seg("A", 9.5, 10)]
        let r = DER.score(reference: ref, hypothesis: hyp, uem: uem, settings: .strict)
        #expect(r.referenceSeconds == 8)
        #expect(r.confusionSeconds == 2)
        #expect(r.missedSeconds == 2)
        #expect(r.falseAlarmSeconds == 0.5)
        #expect(abs(r.der - 4.5 / 8) < 1e-9)
    }

    @Test func overlapCountsEachSpeakerSeparately() {
        // Two people talk 2–4; hypothesis hears only one of them there.
        let ref = [seg("alice", 0, 4), seg("bob", 2, 6)]
        let hyp = [seg("A", 0, 4), seg("B", 4, 6)]
        let strict = DER.score(reference: ref, hypothesis: hyp, uem: uem, settings: .strict)
        #expect(strict.referenceSeconds == 8)
        #expect(strict.missedSeconds == 2)
        // Skipping overlap removes 2–4 from scoring entirely, so the miss disappears.
        let noOverlap = DER.score(reference: ref, hypothesis: hyp, uem: uem,
                                  settings: DERSettings(collar: 0, skipOverlap: true))
        #expect(noOverlap.referenceSeconds == 4)
        #expect(noOverlap.der == 0)
    }

    @Test func collarForgivesSmallBoundaryErrors() {
        let ref = [seg("alice", 1, 5)]
        let hyp = [seg("A", 1.2, 4.9)]
        #expect(DER.score(reference: ref, hypothesis: hyp, uem: uem, settings: .strict).der > 0)
        let collared = DER.score(reference: ref, hypothesis: hyp, uem: uem,
                                 settings: DERSettings(collar: 0.25, skipOverlap: false))
        #expect(collared.der == 0)
        #expect(abs(collared.referenceSeconds - 3.5) < 1e-9)  // 1.25–4.75 is scored
    }

    @Test func extraHypothesisSpeakerStaysUnmapped() {
        // Hypothesis splits alice into two clusters; only the larger can map to her.
        let ref = [seg("alice", 0, 6)]
        let hyp = [seg("A", 0, 4), seg("B", 4, 6)]
        let r = DER.score(reference: ref, hypothesis: hyp, uem: uem, settings: .strict)
        #expect(r.mapping == ["A": "alice"])
        #expect(r.confusionSeconds == 2)
    }

    @Test func hungarianFindsGlobalNotGreedyOptimum() {
        // Greedy would take row0→col0 (10) and be left with row1→col1 (1) = 11; optimum is 9 + 8 = 17.
        #expect(Hungarian.maximize([[10, 9], [8, 1]]) == [1, 0])
        #expect(Hungarian.maximize([[5, 1, 0]]) == [0])          // more columns than rows
        #expect(Hungarian.maximize([[5], [7], [1]]) == [-1, 0, -1]) // more rows than columns
    }

    @Test func uemClipsScoring() {
        let ref = [seg("alice", 0, 10)]
        let r = DER.score(reference: ref, hypothesis: [], uem: 2.0...5.0, settings: .strict)
        #expect(r.referenceSeconds == 3)
        #expect(r.missedSeconds == 3)
    }

    @Test func byNameDoesNotRemap() {
        // hyp says "bob" where alice spoke → confusion, even though optimal would swap names
        let ref = [seg("alice", 0, 4), seg("bob", 5, 9)], hyp = [seg("bob", 0, 4), seg("alice", 5, 9)]
        let r = DER.score(reference: ref, hypothesis: hyp, uem: uem, settings: .strict,
                          mapping: .byName(remappable: [], onto: []))
        #expect(r.confusionSeconds == 8)
    }

    @Test func newLabelsMapOnlyOntoUnenrolled() {
        // carol never enrolled; "new-1" covers carol → correct. "new-2" covers alice (enrolled) → confusion.
        let ref = [seg("alice", 0, 4), seg("carol", 5, 9)], hyp = [seg("new-2", 0, 4), seg("new-1", 5, 9)]
        let r = DER.score(reference: ref, hypothesis: hyp, uem: uem, settings: .strict,
                          mapping: .byName(remappable: ["new-1", "new-2"], onto: ["carol"]))
        #expect(r.confusionSeconds == 4)
        #expect(r.mapping["new-1"] == "carol")
    }
}
