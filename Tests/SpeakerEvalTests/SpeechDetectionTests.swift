import Testing
@testable import SpeakerEval
import SpeakerKit

private func seg(_ s: String, _ a: Double, _ b: Double) -> SpeakerSegment { SpeakerSegment(speaker: s, start: a, end: b) }

@Suite("Speech detection")
struct SpeechDetectionTests {
    @Test func speakerIdentityIsIgnored() {
        // ref: alice 0–4, bob 3–6 (overlap counts once); hyp: one label 0–6 → perfect
        let r = SpeechDetection.score(reference: [seg("alice", 0, 4), seg("bob", 3, 6)],
                                      hypothesis: [seg("S1", 0, 6)], uem: 0...10, settings: .strict)
        #expect(r.referenceSeconds == 6); #expect(r.missedSeconds == 0); #expect(r.falseAlarmSeconds == 0)
    }

    @Test func missAndFalseAlarm() {
        // ref speech 0–4; hyp speech 2–5 → miss 2, FA 1
        let r = SpeechDetection.score(reference: [seg("a", 0, 4)], hypothesis: [seg("x", 2, 5)],
                                      uem: 0...10, settings: .strict)
        #expect(r.missedSeconds == 2); #expect(r.falseAlarmSeconds == 1)
        #expect(abs(r.errorRate - 0.75) < 1e-9)
    }

    @Test func collarForgivesBoundaries() {
        // ref 1–4, hyp 1.2–3.8: strict misses 0.4; generous (0.25 per side) misses 0
        let ref = [seg("a", 1, 4)], hyp = [seg("x", 1.2, 3.8)]
        #expect(abs(SpeechDetection.score(reference: ref, hypothesis: hyp, uem: 0...10, settings: .strict).missedSeconds - 0.4) < 1e-9)
        #expect(SpeechDetection.score(reference: ref, hypothesis: hyp, uem: 0...10, settings: .generous).missedSeconds < 1e-9)
    }

    @Test func outsideUEMIgnored() {
        let r = SpeechDetection.score(reference: [seg("a", 0, 4)], hypothesis: [seg("x", 8, 12)],
                                      uem: 0...10, settings: .strict)
        #expect(r.falseAlarmSeconds == 2)
    }
}
