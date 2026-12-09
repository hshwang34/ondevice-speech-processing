import Testing

@testable import SpeakerKit

private func word(_ text: String, _ start: Double, _ end: Double) -> Word {
    Word(text: text, start: start, end: end)
}

private func seg(_ speaker: String, _ start: Double, _ end: Double) -> SpeakerSegment {
    SpeakerSegment(speaker: speaker, start: start, end: end)
}

private func align(_ words: [Word], _ segments: [SpeakerSegment], maxGap: Double = 1.0) -> SpeakerTranscript {
    TranscriptAligner(maxGap: maxGap).align(
        Transcript(engine: "test", text: "", words: words, confidence: 1),
        Diarization(engine: "test", segments: segments))
}

@Test func wordInsideSegmentGetsThatSpeaker() {
    let out = align([word("hello", 1.0, 1.4)], [seg("S1", 0, 2)])
    #expect(out.words[0].speaker == "S1")
    #expect(out.words[0].method == .overlap)
    #expect(out.words[0].overlapFraction == 1)
}

@Test func wordStraddlingBoundaryGoesToLargerOverlap() {
    // 0.1 s with S1, 0.3 s with S2
    let out = align([word("yes", 1.9, 2.3)], [seg("S1", 0, 2), seg("S2", 2, 4)])
    #expect(out.words[0].speaker == "S2")
    #expect(abs(out.words[0].overlapFraction - 0.75) < 1e-9)
}

@Test func overlappingSpeechPicksSegmentCoveringMoreOfWord() {
    // S2's short interjection covers only part of the word; S1 covers all of it.
    let out = align([word("meeting", 5.0, 5.6)], [seg("S1", 4, 8), seg("S2", 5.4, 6.0)])
    #expect(out.words[0].speaker == "S1")
}

@Test func wordInGapUsesNearestSegmentWithinMaxGap() {
    let out = align([word("yeah", 2.5, 2.7)], [seg("S1", 0, 2), seg("S2", 3, 5)])
    #expect(out.words[0].speaker == "S2")  // 0.3 s away vs 0.5 s
    #expect(out.words[0].method == .nearest)
}

@Test func wordFarFromAnySegmentIsUnassigned() {
    let out = align([word("hm", 10, 10.2)], [seg("S1", 0, 2)], maxGap: 1.0)
    #expect(out.words[0].speaker == nil)
    #expect(out.words[0].method == .unassigned)
}

@Test func noSegmentsMeansAllUnassigned() {
    let out = align([word("a", 0, 1), word("b", 1, 2)], [])
    #expect(out.words.allSatisfy { $0.method == .unassigned })
    #expect(out.turns.count == 1)
}

@Test func consecutiveSameSpeakerWordsMergeIntoTurns() {
    let words = [word("hi", 0, 0.5), word("there", 0.5, 1), word("hello", 2, 2.5), word("again", 3.5, 4)]
    let out = align(words, [seg("S1", 0, 1.2), seg("S2", 1.8, 2.8), seg("S1", 3.2, 4.5)])
    #expect(out.turns.map(\.speaker) == ["S1", "S2", "S1"])
    #expect(out.turns[0] == Turn(speaker: "S1", start: 0, end: 1, text: "hi there"))
    #expect(out.turns[2].text == "again")
}

@Test func timestampsArePreservedExactly() {
    let words = [word("x", 123.456, 123.789)]
    let out = align(words, [seg("S3", 100, 200)])
    #expect(out.words[0].word == words[0])
    #expect(out.turns[0].start == 123.456 && out.turns[0].end == 123.789)
}
