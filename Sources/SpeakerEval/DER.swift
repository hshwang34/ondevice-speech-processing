import Foundation
import SpeakerKit

/// Which parts of the timeline are scored. The two presets are the two conventions papers report.
public struct DERSettings: Sendable, Equatable {
    /// Seconds ignored on EACH side of every reference segment boundary (md-eval's `-c`).
    /// Forgives small disagreements about exactly when a turn starts or ends.
    public var collar: Double
    /// If true, time where the reference has two or more speakers is not scored at all.
    public var skipOverlap: Bool

    public init(collar: Double, skipOverlap: Bool) {
        self.collar = collar
        self.skipOverlap = skipOverlap
    }

    /// Every second counts, overlap included. The honest number for a wearable.
    public static let strict = DERSettings(collar: 0, skipOverlap: false)
    /// 0.25 s collar, overlap ignored. The older NIST/AMI convention many papers still quote.
    public static let generous = DERSettings(collar: 0.25, skipOverlap: true)
}

/// DER broken into its three error types, in seconds, plus the mapping that produced them.
public struct DERResult: Sendable, Encodable {
    public let settings: String
    /// Total reference speaker-time scored (two people talking for 1 s counts as 2 s). The denominator.
    public let referenceSeconds: Double
    /// Reference speaker-time with no hypothesis speaker to cover it.
    public let missedSeconds: Double
    /// Hypothesis speaker-time where the reference has fewer (or no) speakers.
    public let falseAlarmSeconds: Double
    /// Speaker-time attributed to the wrong (mapped) speaker.
    public let confusionSeconds: Double
    /// Hypothesis label → reference label. Unmapped hypothesis speakers are absent.
    public let mapping: [String: String]

    public var errorSeconds: Double { missedSeconds + falseAlarmSeconds + confusionSeconds }
    public var der: Double { referenceSeconds > 0 ? errorSeconds / referenceSeconds : 0 }

    enum CodingKeys: String, CodingKey {
        case settings, referenceSeconds, missedSeconds, falseAlarmSeconds, confusionSeconds, mapping, der
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(settings, forKey: .settings)
        try c.encode(referenceSeconds, forKey: .referenceSeconds)
        try c.encode(missedSeconds, forKey: .missedSeconds)
        try c.encode(falseAlarmSeconds, forKey: .falseAlarmSeconds)
        try c.encode(confusionSeconds, forKey: .confusionSeconds)
        try c.encode(mapping, forKey: .mapping)
        try c.encode(der, forKey: .der)
    }
}

/// How hypothesis labels are tied to reference names before errors are counted.
public enum DERMapping: Sendable {
    /// Labels carry no meaning ("S1", "S2"): find the best one-to-one renaming first. The classic DER.
    case optimal
    /// Labels are already person names and must not be freely renamed ("who spoke when, by name").
    /// Labels outside `remappable` map to themselves, even if the reference has no such name (their time
    /// then counts as confusion or false alarm). Labels in `remappable` (the "new-k" labels for people never
    /// enrolled) are mapped optimally and one-to-one, but only onto the reference names in `onto`.
    case byName(remappable: Set<String>, onto: Set<String>)
}

public enum DER {
    /// Diarization error rate of `hypothesis` against `reference`, inside the scoring window `uem`.
    ///
    /// 1. Decide which time is scored: the UEM, minus collars, minus reference overlap if requested.
    /// 2. Map hypothesis labels to reference labels. With `.optimal` the mapping is one-to-one with matched
    ///    time maximal (labels like "S1" carry no meaning, so the scorer must find the best renaming first).
    ///    With `.byName` names are kept as they are, except the remappable "new-k" labels.
    /// 3. Walk the timeline in elementary intervals and count missed, false-alarm and confused time.
    public static func score(reference: [SpeakerSegment], hypothesis: [SpeakerSegment],
                             uem: ClosedRange<Double>, settings: DERSettings,
                             name: String = "custom", mapping policy: DERMapping = .optimal) -> DERResult {
        let scored = scoredRegions(reference: reference, uem: uem, settings: settings)
        let intervals = elementaryIntervals(reference: reference, hypothesis: hypothesis, within: scored)
        let mapping: [String: String]
        switch policy {
        case .optimal:
            mapping = optimalMapping(intervals)
        case let .byName(remappable, onto):
            var m = optimalMapping(intervals, hypotheses: remappable, references: onto)
            for h in Set(hypothesis.map(\.speaker)) where !remappable.contains(h) { m[h] = h }
            mapping = m
        }

        var total = 0.0, miss = 0.0, fa = 0.0, conf = 0.0
        for iv in intervals {
            let d = iv.end - iv.start
            let nRef = iv.ref.count, nHyp = iv.hyp.count
            let correct = iv.hyp.filter { mapping[$0].map(iv.ref.contains) ?? false }.count
            total += Double(nRef) * d
            miss += Double(max(0, nRef - nHyp)) * d
            fa += Double(max(0, nHyp - nRef)) * d
            conf += Double(min(nRef, nHyp) - correct) * d
        }
        return DERResult(settings: name, referenceSeconds: total, missedSeconds: miss,
                         falseAlarmSeconds: fa, confusionSeconds: conf, mapping: mapping)
    }

    // MARK: - Steps

    struct Interval { let start, end: Double; let ref, hyp: Set<String> }

    /// The UEM minus everything excluded (collars around reference boundaries, optionally overlap),
    /// as sorted, disjoint intervals.
    static func scoredRegions(reference: [SpeakerSegment], uem: ClosedRange<Double>,
                              settings: DERSettings) -> [(Double, Double)] {
        var excluded: [(Double, Double)] = []
        if settings.collar > 0 {
            for s in reference {
                excluded.append((s.start - settings.collar, s.start + settings.collar))
                excluded.append((s.end - settings.collar, s.end + settings.collar))
            }
        }
        if settings.skipOverlap {
            excluded += Timeline.sweep(reference).filter { $0.speakers.count > 1 }.map { ($0.start, $0.end) }
        }
        // Subtract the union of excluded intervals from the UEM.
        var regions: [(Double, Double)] = []
        var cursor = uem.lowerBound
        for (a, b) in excluded.sorted(by: { $0.0 < $1.0 }) where b > cursor {
            if a > cursor { regions.append((cursor, min(a, uem.upperBound))) }
            cursor = max(cursor, b)
            if cursor >= uem.upperBound { break }
        }
        if cursor < uem.upperBound { regions.append((cursor, uem.upperBound)) }
        return regions.filter { $0.1 > $0.0 }
    }

    /// Cuts the scored regions at every segment boundary; each piece has constant active-speaker sets.
    static func elementaryIntervals(reference: [SpeakerSegment], hypothesis: [SpeakerSegment],
                                    within regions: [(Double, Double)]) -> [Interval] {
        let boundaries = reference.flatMap { [$0.start, $0.end] } + hypothesis.flatMap { [$0.start, $0.end] }
        var out: [Interval] = []
        for (lo, hi) in regions {
            let cuts = Array(Set([lo, hi] + boundaries.filter { $0 > lo && $0 < hi })).sorted()
            for (a, b) in zip(cuts, cuts.dropFirst()) {
                let mid = (a + b) / 2
                let r = Set(reference.lazy.filter { $0.start <= mid && mid < $0.end }.map(\.speaker))
                let h = Set(hypothesis.lazy.filter { $0.start <= mid && mid < $0.end }.map(\.speaker))
                if !r.isEmpty || !h.isEmpty { out.append(Interval(start: a, end: b, ref: r, hyp: h)) }
            }
        }
        return out
    }

    /// One-to-one hypothesis→reference mapping that maximises co-occurring time (Hungarian algorithm).
    /// `hypotheses` / `references`, when given, restrict the labels that take part (the sub-matrix only).
    static func optimalMapping(_ intervals: [Interval], hypotheses: Set<String>? = nil,
                               references: Set<String>? = nil) -> [String: String] {
        let refs = Array(Set(intervals.flatMap(\.ref)).filter { references?.contains($0) ?? true }).sorted()
        let hyps = Array(Set(intervals.flatMap(\.hyp)).filter { hypotheses?.contains($0) ?? true }).sorted()
        guard !refs.isEmpty, !hyps.isEmpty else { return [:] }
        var overlap = Array(repeating: Array(repeating: 0.0, count: refs.count), count: hyps.count)
        let ri = Dictionary(uniqueKeysWithValues: refs.enumerated().map { ($1, $0) })
        let hi = Dictionary(uniqueKeysWithValues: hyps.enumerated().map { ($1, $0) })
        for iv in intervals {
            for h in iv.hyp where hi[h] != nil { for r in iv.ref where ri[r] != nil { overlap[hi[h]!][ri[r]!] += iv.end - iv.start } }
        }
        let assignment = Hungarian.maximize(overlap)
        var mapping: [String: String] = [:]
        for (h, r) in assignment.enumerated() where r >= 0 && overlap[h][r] > 0 {
            mapping[hyps[h]] = refs[r]
        }
        return mapping
    }
}

/// Kuhn–Munkres assignment for a rectangular score matrix (rows → columns, maximise total score).
/// Returns, for each row, its column, or -1 if the row is left unassigned (more rows than columns).
enum Hungarian {
    static func maximize(_ score: [[Double]]) -> [Int] {
        let rows = score.count, cols = score.first?.count ?? 0
        let n = max(rows, cols)
        let maxScore = score.flatMap { $0 }.max() ?? 0
        // Square cost matrix (minimisation); padding cells cost the same as a zero-score match.
        var cost = Array(repeating: Array(repeating: maxScore, count: n + 1), count: n + 1)
        for i in 0..<rows { for j in 0..<cols { cost[i + 1][j + 1] = maxScore - score[i][j] } }

        // O(n^3) potentials formulation, 1-indexed (index 0 is a sentinel).
        var u = Array(repeating: 0.0, count: n + 1), v = Array(repeating: 0.0, count: n + 1)
        var p = Array(repeating: 0, count: n + 1), way = Array(repeating: 0, count: n + 1)
        for i in 1...n {
            p[0] = i
            var j0 = 0
            var minv = Array(repeating: Double.infinity, count: n + 1)
            var used = Array(repeating: false, count: n + 1)
            repeat {
                used[j0] = true
                let i0 = p[j0]
                var delta = Double.infinity, j1 = 0
                for j in 1...n where !used[j] {
                    let cur = cost[i0][j] - u[i0] - v[j]
                    if cur < minv[j] { minv[j] = cur; way[j] = j0 }
                    if minv[j] < delta { delta = minv[j]; j1 = j }
                }
                for j in 0...n {
                    if used[j] { u[p[j]] += delta; v[j] -= delta } else { minv[j] -= delta }
                }
                j0 = j1
            } while p[j0] != 0
            repeat { let j1 = way[j0]; p[j0] = p[j1]; j0 = j1 } while j0 != 0
        }
        var result = Array(repeating: -1, count: rows)
        for j in 1...n where p[j] >= 1 && p[j] <= rows && j <= cols { result[p[j] - 1] = j - 1 }
        return result
    }
}

/// NIST UEM ("un-partitioned evaluation map"): the time span of a recording that is scored.
public enum UEM {
    public static func load(_ url: URL, meeting: String) throws -> ClosedRange<Double> {
        let text = try String(contentsOf: url, encoding: .utf8)
        for line in text.split(separator: "\n") {
            let f = line.split(separator: " ")
            if f.count >= 4, f[0] == meeting, let a = Double(f[2]), let b = Double(f[3]) { return a...b }
        }
        throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: url.path])
    }
}
