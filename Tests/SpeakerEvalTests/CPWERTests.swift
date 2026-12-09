import Testing
@testable import SpeakerEval

@Suite("cpWER")
struct CPWERTests {
    private func w(_ s: String) -> [String] { s.split(separator: " ").map(String.init) }

    @Test func perfectAttributionUnderOtherLabelsScoresZero() {
        let r = CPWER.score(reference: ["alice": w("hi there"), "bob": w("hello you")],
                            hypothesis: ["S2": w("hi there"), "S1": w("hello you")])
        #expect(r.errors == 0)
        #expect(r.pairs.map(\.reference) == ["alice", "bob"])
        #expect(r.pairs.map(\.hypothesis) == ["S2", "S1"])
    }

    @Test func wordUnderWrongSpeakerCostsADeletionAndAnInsertion() {
        // All words recognised, but bob's "yes" was filed under alice's cluster: WER would be 0.
        let r = CPWER.score(reference: ["alice": w("shall we go"), "bob": w("yes")],
                            hypothesis: ["A": w("shall we go yes"), "B": []])
        #expect(r.deletions == 1 && r.insertions == 1)
        #expect(abs(r.cpwer - 2.0 / 4.0) < 1e-12)
    }

    @Test func mergedSpeakersLeaveOneReferenceUnpaired() {
        // Hypothesis found one voice where there were two: bob's words all become deletions.
        let r = CPWER.score(reference: ["alice": w("a b c"), "bob": w("d e")], hypothesis: ["A": w("a b c")])
        #expect(r.deletions == 2 && r.insertions == 0)
        #expect(r.pairs.contains { $0.reference == "bob" && $0.hypothesis == nil })
    }

    @Test func extraHypothesisSpeakerCountsAsInsertions() {
        let r = CPWER.score(reference: ["alice": w("a b c")], hypothesis: ["A": w("a b c"), "B": w("x y")])
        #expect(r.insertions == 2)
        #expect(r.pairs.contains { $0.reference == nil && $0.hypothesis == "B" })
    }

    @Test func unattributedWordsAreInsertions() {
        let r = CPWER.score(reference: ["alice": w("a")], hypothesis: ["A": w("a")], unattributedWords: 3)
        #expect(r.insertions == 3 && r.cpwer == 3)
    }

    @Test func pairingMinimisesTotalNotGreedy() {
        // Greedy pairs alice↔A first (2 errors), forcing bob↔B (4); optimum is alice↔B + bob↔A.
        let r = CPWER.score(reference: ["alice": w("a b c d"), "bob": w("a b x y")],
                            hypothesis: ["A": w("a b c x"), "B": w("a b c d")])
        #expect(r.errors == 2)
    }
}
