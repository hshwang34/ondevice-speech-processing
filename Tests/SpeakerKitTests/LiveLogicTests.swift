import Testing

@testable import SpeakerKit

private func word(_ text: String, _ start: Double, _ end: Double) -> Word {
    Word(text: text, start: start, end: end)
}

private func seg(_ speaker: String, _ start: Double, _ end: Double) -> SpeakerSegment {
    SpeakerSegment(speaker: speaker, start: start, end: end)
}

private func tagged(_ text: String, _ start: Double, _ end: Double, _ speaker: String?) -> AttributedWord {
    AttributedWord(word: word(text, start, end), speaker: speaker, method: speaker == nil ? .unassigned : .overlap,
                   overlapFraction: 1)
}

// MARK: - TokenWords

@Test func tokensMergeIntoWordsAtWordBoundaryMarker() {
    let words = TokenWords.words(tokens: ["\u{2581}meet", "ing", "\u{2581}now", "."], timestampsMs: [0, 80, 400, 480],
                                 frameMs: 80)
    #expect(words.map(\.text) == ["meeting", "now."])
    #expect(words[0].start == 0 && words[0].end == 0.16)
    #expect(words[1].start == 0.4 && words[1].end == 0.56)
}

@Test func specialTokensAndBareMarkersAreDropped() {
    let words = TokenWords.words(tokens: ["\u{2581}", "hi", "<EOU>", "\u{2581}there"], timestampsMs: [0, 80, 160, 240],
                                 frameMs: 80)
    #expect(words.map(\.text) == ["hi", "there"])
    #expect(words[0].start == 0.08)
}

// MARK: - LiveAttribution

@Test func wordTakesSpeakerAtItsMidpoint() {
    // Midpoint 1.25 lies in S2 although S1 covers part of the word.
    let a = LiveAttribution.attribute(word("so", 1.0, 1.5), [seg("S1", 0, 1.2), seg("S2", 1.2, 3)])
    #expect(a.speaker == "S2")
}

@Test func overlapAtMidpointPicksLargerCoverageThenSmallerLabel() {
    let w = word("ok", 1.0, 2.0)
    #expect(LiveAttribution.attribute(w, [seg("S2", 0.5, 3), seg("S1", 1.4, 1.6)]).speaker == "S2")
    #expect(LiveAttribution.attribute(w, [seg("S2", 0, 3), seg("S1", 0, 3)]).speaker == "S1")
}

@Test func noSpeakerAtMidpointLeavesWordUnassigned() {
    let a = LiveAttribution.attribute(word("um", 5, 5.2), [seg("S1", 0, 4)])
    #expect(a.speaker == nil)
    #expect(a.method == .unassigned)
}

// MARK: - Reconciliation

@Test func identicalSpeakersUnderDifferentLabelsCountAsUnchanged() {
    let live = [tagged("a", 0, 1, "S1"), tagged("b", 1, 2, "S2")]
    let final = [tagged("a", 0, 1, "A"), tagged("b", 1, 2, "B")]
    let r = Reconciliation.compute(live: live, final: final, liveNames: [:], finalNames: [:])
    #expect(r.pairedWords == 2)
    #expect(r.changedWords == 0)
    #expect(r.labelMapping == ["S1": "A", "S2": "B"])
}

@Test func minorityWordsOfAMappedLabelCountAsChanged() {
    let live = [tagged("a", 0, 1, "S1"), tagged("b", 1, 2, "S1"), tagged("c", 2, 3, "S1")]
    let final = [tagged("a", 0, 1, "A"), tagged("b", 1, 2, "A"), tagged("c", 2, 3, "B")]
    let r = Reconciliation.compute(live: live, final: final, liveNames: [:], finalNames: [:])
    #expect(r.changedWords == 1)
    #expect(abs(r.percentChanged - 100.0 / 3) < 1e-9)
}

@Test func namesWinOverLabelsWhenBothSidesAreNamed() {
    // Majority mapping would say unchanged, but the names differ.
    let live = [tagged("a", 0, 1, "S1")]
    let final = [tagged("a", 0, 1, "A")]
    let r = Reconciliation.compute(live: live, final: final, liveNames: ["S1": "Dana"], finalNames: ["A": "Lee"])
    #expect(r.changedWords == 1)
}

@Test func wordsWithoutOverlapStayUnpaired() {
    let live = [tagged("a", 0, 1, "S1"), tagged("x", 5, 6, "S1")]
    let final = [tagged("a", 0.1, 0.9, "A"), tagged("y", 8, 9, "A")]
    let r = Reconciliation.compute(live: live, final: final, liveNames: [:], finalNames: [:])
    #expect(r.pairedWords == 1)
    #expect(r.unpairedLiveWords == 1)
    #expect(r.unpairedFinalWords == 1)
}

@Test func speakerOnOneSideOnlyCountsAsChanged() {
    let r = Reconciliation.compute(live: [tagged("a", 0, 1, nil)], final: [tagged("a", 0, 1, "A")],
                                   liveNames: [:], finalNames: [:])
    #expect(r.changedWords == 1)
}

// MARK: - LatencyLog

@Test func summaryUsesMedianNearestRankP90AndMax() {
    let s = LatencyLog.summarize([5, 1, 4, 2, 3, 6, 7, 8, 9, 10])!
    #expect(s.count == 10)
    #expect(s.median == 5.5)
    #expect(s.p90 == 9)
    #expect(s.max == 10)
    #expect(LatencyLog.summarize([]) == nil)
}

@Test func captionDelayIsTakenWhenAWordIsComplete() {
    var t = CaptionDelayTracker()
    #expect(t.update([word("meet", 0, 0.3)], now: 0.8).isEmpty)
    // The word grows at 1.2 s and a new word appears at 1.6 s.
    #expect(t.update([word("meeting", 0, 0.5)], now: 1.2).isEmpty)
    let d = t.update([word("meeting", 0, 0.5), word("now", 1.0, 1.2)], now: 1.6)
    #expect(d.count == 1 && abs(d[0] - 0.7) < 1e-9)
    let rest = t.finish([word("meeting", 0, 0.5), word("now", 1.0, 1.2)])
    #expect(rest.count == 1 && abs(rest[0] - 0.4) < 1e-9)
}

// MARK: - SpeechRegions

@Test func soloRegionsExcludeOverlap() {
    let solo = SpeechRegions.solo([seg("A", 0, 5), seg("B", 4, 8)])
    #expect(solo["A"] == [0...4])
    #expect(solo["B"] == [5...8])
}

@Test func latestTakesTheNewestSecondsInTimeOrder() {
    #expect(SpeechRegions.latest([0...4, 6...8, 10...12], maxSeconds: 5) == [3.0...4.0, 6.0...8.0, 10.0...12.0])
}

@Test func samplesAreCutRelativeToBufferStart() {
    let audio = (0..<100).map(Float.init)
    let out = SpeechRegions.samples([1.0...1.5], from: audio, sampleRate: 10, offsetSeconds: 0.5)
    #expect(out == [5, 6, 7, 8, 9].map(Float.init))
}

// MARK: - Matching and naming

@Test func bestMatchNeedsTheThreshold() {
    let gallery: [String: [Float]] = ["Dana": [1, 0], "Lee": [0, 1]]
    #expect(VoiceprintMatcher.best([0.9, 0.1], gallery: gallery).name == "Dana")
    #expect(VoiceprintMatcher.best([1, 1], gallery: gallery, threshold: 0.8).name == nil)
    #expect(VoiceprintMatcher.best([1, 0], gallery: [:]) == .init(name: nil, score: nil))
}

@Test func namingNumbersUnknownsAndRefreshesKnownVoices() {
    let out = OfflinePass.naming(
        speakers: ["S1", "S2", "S3"],
        solo: ["S1": [0...12], "S2": [20...22], "S3": [30...31]],
        voiceprints: ["S1": [1, 0], "S2": [0, 1], "S3": [0, 1]],
        gallery: ["Dana": [1, 0]], threshold: 0.5, minLearnSeconds: 10)
    #expect(out.speakers.map(\.displayName) == ["Dana", "Unknown 1", "Unknown 2"])
    #expect(out.updates.keys.sorted() == ["Dana"])
}
