import Foundation

/// Puts reference and hypothesis text into one shared form, so WER counts recognition errors rather
/// than differences in writing conventions. Applied identically to both sides.
///
/// 1. Lowercase; split hyphenated compounds ("Two-handed" → "two handed").
/// 2. Strip punctuation around words (keeps apostrophes inside words: "don't").
/// 3. Spell out numbers the way AMI annotators wrote them ("25" → "twenty five", "1.4" → "one point four").
/// 4. Drop hesitation fillers, which annotators and recognisers transcribe very inconsistently.
/// 5. Map writing conventions to one form: AMI letter sequences ("T_V_" → "tv"), informal
///    contractions ("gonna" → "going to"), and British spellings to American ones (Parakeet writes US).
public enum TextNormalizer {
    /// Hesitations only. Words that carry meaning ("yeah", "okay", "oh") are kept.
    public static let fillers: Set<String> = [
        "uh", "um", "er", "erm", "ah", "eh", "hmm", "mm", "mmm", "mhm", "mm-hmm", "uh-huh",
    ]
    /// Spellings of the same words. Not exhaustive: extend when a scored error turns out to be one.
    static let equivalents: [String: [String]] = [
        "'kay": ["okay"], "ok": ["okay"],
        "gonna": ["going", "to"], "wanna": ["want", "to"], "gotta": ["got", "to"],
        "'cause": ["because"], "cos": ["because"], "'cos": ["because"],
        "programme": ["program"], "programmes": ["programs"], "colour": ["color"], "colours": ["colors"],
        "favourite": ["favorite"], "centre": ["center"], "realise": ["realize"], "organise": ["organize"],
        "behaviour": ["behavior"], "analyse": ["analyze"], "grey": ["gray"],
    ]

    public static func normalize(_ words: [String]) -> [String] {
        words.flatMap(normalize)
    }

    public static func normalize(_ word: String) -> [String] {
        var w = word.lowercased()
        // Strip surrounding punctuation, but keep a leading apostrophe ("'kay") and a decimal point.
        w = w.trimmingCharacters(in: CharacterSet(charactersIn: ".,?!;:\"()[]…—–"))
        if w.isEmpty || fillers.contains(w) { return [] }
        if let spoken = spokenNumber(w) { return spoken }
        if let letters = spelledLetters(w) { return [letters] }
        return w.split(separator: "-").flatMap { part -> [String] in
            let p = String(part).trimmingCharacters(in: CharacterSet(charactersIn: ".,?!;:\"()"))
            if p.isEmpty || fillers.contains(p) { return [] }
            return equivalents[p] ?? [p]
        }
    }

    /// AMI writes letters spoken one by one as "T_V_" or "L_C_D_"; recognisers write "TV", "LCD".
    static func spelledLetters(_ token: String) -> String? {
        let parts = token.split(separator: "_", omittingEmptySubsequences: false)
        guard parts.count >= 2, parts.last == "", parts.dropLast().allSatisfy({ $0.count == 1 && $0.first!.isLetter })
        else { return nil }
        return parts.joined()
    }

    // MARK: - Numbers

    /// "25" → ["twenty", "five"], "1.4" → ["one", "point", "four"], "1,000" → ["one", "thousand"].
    /// Returns nil for anything that is not a plain number.
    static func spokenNumber(_ token: String) -> [String]? {
        let plain = token.replacingOccurrences(of: ",", with: "")
        let parts = plain.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let whole = Int(parts[0]) else { return nil }
        var out = integerWords(whole)
        if parts.count == 2 { out += ["point"] + parts[1].map { ones[Int(String($0))!] } }
        return out
    }

    static let ones = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine",
                       "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen",
                       "seventeen", "eighteen", "nineteen"]
    static let tens = ["", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]

    static func integerWords(_ n: Int) -> [String] {
        if n < 20 { return [ones[n]] }
        if n < 100 { return [tens[n / 10]] + (n % 10 == 0 ? [] : [ones[n % 10]]) }
        for (size, name) in [(1_000_000_000, "billion"), (1_000_000, "million"), (1_000, "thousand"), (100, "hundred")]
        where n >= size {
            return integerWords(n / size) + [name] + (n % size == 0 ? [] : integerWords(n % size))
        }
        return []
    }
}

/// Word error rate: the fewest word substitutions, deletions and insertions that turn the reference
/// into the hypothesis, divided by the number of reference words.
public struct WERResult: Sendable, Encodable {
    public let referenceWords: Int
    public let hypothesisWords: Int
    public let substitutions: Int
    /// Reference words the hypothesis left out.
    public let deletions: Int
    /// Hypothesis words with no reference counterpart.
    public let insertions: Int

    public var errors: Int { substitutions + deletions + insertions }
    public var correct: Int { referenceWords - substitutions - deletions }
    public var wer: Double { referenceWords > 0 ? Double(errors) / Double(referenceWords) : 0 }

    enum CodingKeys: String, CodingKey { case referenceWords, hypothesisWords, substitutions, deletions, insertions, wer }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(referenceWords, forKey: .referenceWords)
        try c.encode(hypothesisWords, forKey: .hypothesisWords)
        try c.encode(substitutions, forKey: .substitutions)
        try c.encode(deletions, forKey: .deletions)
        try c.encode(insertions, forKey: .insertions)
        try c.encode(wer, forKey: .wer)
    }
}

public enum WER {
    /// Levenshtein alignment over words. Ties prefer substitution, then deletion, then insertion,
    /// which is the usual convention (it only changes the S/D/I split, never the total).
    public static func score(reference: [String], hypothesis: [String]) -> WERResult {
        let r = reference, h = hypothesis
        // cost[i][j] = (total, subs, dels, ins) for r[..<i] vs h[..<j]; two rolling rows.
        typealias Cell = (total: Int, s: Int, d: Int, i: Int)
        var prev: [Cell] = (0...h.count).map { ($0, 0, 0, $0) }
        for i in 1...max(r.count, 1) where !r.isEmpty {
            var cur: [Cell] = [(i, 0, i, 0)]
            for j in 1...max(h.count, 1) where !h.isEmpty {
                let diag = prev[j - 1], up = prev[j], left = cur[j - 1]
                let same = r[i - 1] == h[j - 1]
                let sub: Cell = (diag.total + (same ? 0 : 1), diag.s + (same ? 0 : 1), diag.d, diag.i)
                let del: Cell = (up.total + 1, up.s, up.d + 1, up.i)
                let ins: Cell = (left.total + 1, left.s, left.d, left.i + 1)
                cur.append([sub, del, ins].min { $0.total < $1.total }!)
            }
            prev = cur
        }
        let last = prev[h.count]
        return WERResult(referenceWords: r.count, hypothesisWords: h.count,
                         substitutions: last.s, deletions: last.d, insertions: last.i)
    }
}
