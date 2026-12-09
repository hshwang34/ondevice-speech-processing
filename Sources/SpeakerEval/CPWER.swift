import Foundation

/// Concatenated minimum-permutation WER (cpWER, from the CHiME-6 challenge): word errors when the
/// words must also land on the right speaker.
///
/// 1. Concatenate each speaker's words, separately on both sides (reference speakers and our labels).
/// 2. Score every reference speaker against every hypothesis speaker with plain WER.
/// 3. Pick the one-to-one pairing with the fewest total errors (Hungarian algorithm). A speaker left
///    without a partner is compared against nothing: all their words count as deletions or insertions.
///
/// cpWER − WER is the cost of speaker attribution: words recognised correctly but filed under the
/// wrong person (or not separable into persons at all).
public struct CPWERResult: Sendable, Encodable {
    public struct Pair: Sendable, Encodable {
        public let reference: String?
        public let hypothesis: String?
        public let result: WERResult
    }
    /// One entry per reference speaker plus one per unpaired hypothesis speaker.
    public let pairs: [Pair]
    /// Hypothesis words the aligner gave no speaker; they cannot be paired, so they count as insertions.
    public let unattributedWords: Int

    public var referenceWords: Int { pairs.reduce(0) { $0 + $1.result.referenceWords } }
    public var substitutions: Int { pairs.reduce(0) { $0 + $1.result.substitutions } }
    public var deletions: Int { pairs.reduce(0) { $0 + $1.result.deletions } }
    public var insertions: Int { pairs.reduce(0) { $0 + $1.result.insertions } + unattributedWords }
    public var errors: Int { substitutions + deletions + insertions }
    public var cpwer: Double { referenceWords > 0 ? Double(errors) / Double(referenceWords) : 0 }

    enum CodingKeys: String, CodingKey {
        case referenceWords, substitutions, deletions, insertions, unattributedWords, cpwer, pairs
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(referenceWords, forKey: .referenceWords)
        try c.encode(substitutions, forKey: .substitutions)
        try c.encode(deletions, forKey: .deletions)
        try c.encode(insertions, forKey: .insertions)
        try c.encode(unattributedWords, forKey: .unattributedWords)
        try c.encode(cpwer, forKey: .cpwer)
        try c.encode(pairs, forKey: .pairs)
    }
}

public enum CPWER {
    /// - Parameters:
    ///   - reference: speaker → that speaker's (normalized) words in time order.
    ///   - hypothesis: speaker → that speaker's (normalized) words in time order.
    ///   - unattributedWords: hypothesis words that carry no speaker at all.
    public static func score(reference: [String: [String]], hypothesis: [String: [String]],
                             unattributedWords: Int = 0) -> CPWERResult {
        let refs = reference.keys.sorted(), hyps = hypothesis.keys.sorted()
        // Square matrix over refs + one "nobody" column per ref, hyps + one "nobody" row per hyp,
        // so leaving a speaker unpaired is just another assignment with a known cost.
        let n = refs.count + hyps.count
        var results = [[WERResult?]](repeating: [WERResult?](repeating: nil, count: n), count: n)
        var cost = [[Double]](repeating: [Double](repeating: 0, count: n), count: n)
        for (i, r) in refs.enumerated() {
            for j in 0..<n {
                let hypWords = j < hyps.count ? hypothesis[hyps[j]]! : []
                let res = WER.score(reference: reference[r]!, hypothesis: hypWords)
                results[i][j] = res
                cost[i][j] = Double(res.errors)
            }
        }
        for i in refs.count..<n {
            for (j, h) in hyps.enumerated() {
                let res = WER.score(reference: [], hypothesis: hypothesis[h]!)
                results[i][j] = res
                cost[i][j] = Double(res.errors)
            }
            // nobody ↔ nobody costs 0
        }
        let maxCost = cost.flatMap { $0 }.max() ?? 0
        let assignment = Hungarian.maximize(cost.map { $0.map { maxCost - $0 } })

        var pairs: [CPWERResult.Pair] = []
        for (i, j) in assignment.enumerated() {
            guard let res = results[i][j] else { continue }  // nobody ↔ nobody
            let refName = i < refs.count ? refs[i] : nil
            let hypName = j < hyps.count ? hyps[j] : nil
            if refName == nil && hypName == nil { continue }
            pairs.append(.init(reference: refName, hypothesis: hypName, result: res))
        }
        pairs.sort { ($0.reference ?? "~", $0.hypothesis ?? "") < ($1.reference ?? "~", $1.hypothesis ?? "") }
        return CPWERResult(pairs: pairs, unattributedWords: unattributedWords)
    }
}
