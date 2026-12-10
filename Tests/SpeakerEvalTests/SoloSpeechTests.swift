import Testing
@testable import SpeakerEval
import SpeakerKit

private func seg(_ s: String, _ a: Double, _ b: Double) -> SpeakerSegment { SpeakerSegment(speaker: s, start: a, end: b) }

@Suite("SoloSpeech")
struct SoloSpeechTests {
    @Test func overlapIsRemovedFromSolo() {
        let r = SoloSpeech.regions([seg("a", 0, 5), seg("b", 4, 8)], uem: 0...10)
        #expect(r["a"] == [0...4])
        #expect(r["b"] == [5...8])
    }

    @Test func uemClips() {
        #expect(SoloSpeech.regions([seg("a", 0, 5)], uem: 2...10)["a"] == [2...5])
    }

    @Test func enrollmentCapsAt30s() {
        let e = SoloSpeech.enrollment([0...20, 30...50], maxSeconds: 30)
        #expect(e == [0...20, 30...40])
    }

    @Test func enrollmentSkipsTinyRegions() {
        #expect(SoloSpeech.enrollment([0...0.5]) == [])
    }

    @Test func clipsDropRemainders() {
        #expect(SoloSpeech.clips([0...7, 10...12], length: 3) == [0...3, 3...6])
    }
}
