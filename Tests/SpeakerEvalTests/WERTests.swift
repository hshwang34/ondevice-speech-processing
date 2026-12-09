import Testing
@testable import SpeakerEval

@Suite("WER")
struct WERTests {
    private func words(_ s: String) -> [String] { s.split(separator: " ").map(String.init) }

    @Test func identicalTextScoresZero() {
        let r = WER.score(reference: words("a b c"), hypothesis: words("a b c"))
        #expect(r.errors == 0 && r.wer == 0 && r.correct == 3)
    }

    @Test func countsEachErrorType() {
        // ref: the cat sat on the mat / hyp: the bat sat the mat today
        // cat→bat (S), "on" missing (D), "today" extra (I)
        let r = WER.score(reference: words("the cat sat on the mat"), hypothesis: words("the bat sat the mat today"))
        #expect(r.substitutions == 1 && r.deletions == 1 && r.insertions == 1)
        #expect(abs(r.wer - 3.0 / 6.0) < 1e-12)
    }

    @Test func emptySides() {
        #expect(WER.score(reference: words("a b"), hypothesis: []).deletions == 2)
        #expect(WER.score(reference: [], hypothesis: words("a b")).insertions == 2)
        #expect(WER.score(reference: [], hypothesis: []).wer == 0)
    }

    @Test func werCanExceedOneWithManyInsertions() {
        #expect(WER.score(reference: ["a"], hypothesis: words("x y z")).wer == 3)
    }

    @Test func normalizerMatchesAMIConventions() {
        #expect(TextNormalizer.normalize(words("We've got 25 minutes.")) == words("we've got twenty five minutes"))
        #expect(TextNormalizer.normalize(["1.4"]) == words("one point four"))
        #expect(TextNormalizer.normalize(["1,250"]) == words("one thousand two hundred fifty"))
        #expect(TextNormalizer.normalize(["Two-handed"]) == words("two handed"))
        #expect(TextNormalizer.normalize(words("Um, okay. Mm-hmm uh yeah")) == words("okay yeah"))
        #expect(TextNormalizer.normalize(["'Kay"]) == ["okay"])
        #expect(TextNormalizer.normalize(["don't?"]) == ["don't"])
        #expect(TextNormalizer.normalize(words("gonna use the T_V_ programme")) == words("going to use the tv program"))
        #expect(TextNormalizer.normalize(["'Cause"]) == ["because"])
        #expect(TextNormalizer.spelledLetters("snake_case") == nil)
    }

    @Test func spokenNumbers() {
        #expect(TextNormalizer.integerWords(0) == ["zero"])
        #expect(TextNormalizer.integerWords(17) == ["seventeen"])
        #expect(TextNormalizer.integerWords(40) == ["forty"])
        #expect(TextNormalizer.integerWords(2004) == words("two thousand four"))
        #expect(TextNormalizer.spokenNumber("v2") == nil)
        #expect(TextNormalizer.spokenNumber("1.2.3") == nil)
    }
}
