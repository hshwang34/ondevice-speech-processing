import Testing
@testable import SpeakerEval

@Suite("IdentityMetrics")
struct IdentityMetricsTests {
    @Test func perfectSeparationHasZeroEER() {
        let t = [Trial(score: 0.9, isTarget: true), Trial(score: 0.8, isTarget: true), Trial(score: 0.2, isTarget: false)]
        let r = Verification.score(t, threshold: 0.5)
        #expect(r.eer == 0); #expect(r.falseAcceptRate == 0); #expect(r.falseRejectRate == 0)
    }

    @Test func knownEER() {
        // targets 0.6,0.4 ; impostors 0.5,0.3 → at threshold 0.5: FRR 0.5, FAR 0.5 → EER 0.5
        let t = [0.6, 0.4].map { Trial(score: $0, isTarget: true) } + [0.5, 0.3].map { Trial(score: $0, isTarget: false) }
        let r = Verification.score(t, threshold: 0.5)
        #expect(r.eer == 0.5)
        #expect(r.eerThreshold == 0.5)  // t=0.5: FAR 1/2 (0.5 accepted), FRR 1/2 (0.4 rejected): gap 0
    }

    @Test func eerExactTieOnCountsTakesLowestThreshold() {
        // 3 targets (0.2, 0.3, 0.5), 3 impostors (0.1, 0.3, 0.5). Candidates (impostors accepted fa, targets rejected fr):
        // 0.1: (3,0) gap 3 | 0.2: (2,0) gap 2 | 0.3: (2,1) gap 1 | 0.5: (1,2) gap 1.
        // FAR 2/3 vs FRR 1/3 and FAR 1/3 vs FRR 2/3 tie exactly in counts (|fa*3 - fr*3| = 3), so the lowest, 0.3, wins.
        let t = [0.2, 0.3, 0.5].map { Trial(score: $0, isTarget: true) } + [0.1, 0.3, 0.5].map { Trial(score: $0, isTarget: false) }
        let r = Verification.score(t, threshold: 0.3)
        #expect(r.eerThreshold == 0.3)
        #expect(r.eer == 0.5)
    }

    @Test func eerNilWithoutImpostors() {
        let r = Verification.score([Trial(score: 0.9, isTarget: true)], threshold: 0.5)
        #expect(r.eer == nil); #expect(r.eerThreshold == nil); #expect(r.falseAcceptRate == nil)
    }

    @Test func eerTieTakesLowestThreshold() {
        // targets 0.4,0.6 ; impostors 0.5 → t=0.4: FAR 1, FRR 0 (1); t=0.5: FAR 1, FRR .5 (.5); t=0.6: FAR 0, FRR .5 (.5) → tie, lowest = 0.5
        let t = [0.4, 0.6].map { Trial(score: $0, isTarget: true) } + [Trial(score: 0.5, isTarget: false)]
        let r = Verification.score(t, threshold: 0.5)
        #expect(r.eerThreshold == 0.5)
        #expect(r.eer == 0.75)
    }

    @Test func cosineBasics() {
        #expect(Voiceprints.cosine([1, 0], [1, 0]) == 1)
        #expect(Voiceprints.cosine([1, 0], [0, 1]) == 0)
        #expect(Voiceprints.cosine([0, 0], [1, 0]) == 0)
    }

    @Test func identificationClosedAndOpenSet() {
        let g: [String: [Float]] = ["a": [1, 0], "b": [0, 1]]
        let clips: [(person: String, voiceprint: [Float])] = [("a", [0.9, 0.1]), ("b", [0.6, 0.8])]
        let r = Identification.score(clips: clips, gallery: g, threshold: 0.7)
        #expect(r.closedSetCorrect == 2)
        #expect(r.closedSetAccuracy == 1)
        // open set: clip a vs {b}: cos≈0.11 → rejected; clip b vs {a}: cos=0.6 → rejected
        #expect(r.openSetRejected == 2)
    }

    @Test func unenrolledPersonCountsOnlyTowardOpenSet() {
        let g: [String: [Float]] = ["a": [1, 0]]
        let clips: [(person: String, voiceprint: [Float])] = [("z", [0, 1])]
        let r = Identification.score(clips: clips, gallery: g, threshold: 0.5)
        #expect(r.closedSetTrials == 0); #expect(r.closedSetAccuracy == nil)
        #expect(r.openSetTrials == 1); #expect(r.openSetRejected == 1)
    }
}
