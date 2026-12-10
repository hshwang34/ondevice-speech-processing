import Foundation

/// One verification attempt: a similarity score, and whether the two voiceprints really are the same person.
public struct Trial: Sendable {
    /// Similarity (higher = more alike), e.g. cosine.
    public let score: Double
    /// True when both voiceprints come from the same person (a "target" trial); false for an impostor trial.
    public let isTarget: Bool

    public init(score: Double, isTarget: Bool) {
        self.score = score
        self.isTarget = isTarget
    }
}

/// Verification ("is this the same person?") results at a chosen threshold, plus the equal error rate.
/// Rates are nil when their denominator is 0, so encoding never produces NaN.
public struct VerificationResult: Sendable, Encodable {
    public let targets: Int
    public let impostors: Int
    /// Equal error rate: (FAR + FRR) / 2 at the threshold where the two are closest. Nil if either class is empty.
    public let eer: Double?
    /// The threshold that gave `eer`. Nil if either class is empty.
    public let eerThreshold: Double?
    /// The threshold the rates below were measured at.
    public let threshold: Double
    /// Share of impostor trials accepted (score >= threshold). Nil without impostors.
    public let falseAcceptRate: Double?
    /// Share of target trials rejected (score < threshold). Nil without targets.
    public let falseRejectRate: Double?
}

public enum Verification {
    /// A trial is accepted when `score >= threshold`.
    ///
    /// EER candidates are the unique scores. The candidate minimizing |FAR − FRR| wins; if several tie,
    /// the LOWEST such threshold is used (ties compared exactly on integer counts, not floats). EER is reported
    /// as (FAR + FRR) / 2 there. Cost is O(N log N): one sort plus one sweep.
    public static func score(_ trials: [Trial], threshold: Double) -> VerificationResult {
        let targetScores = trials.filter { $0.isTarget }.map(\.score)
        let impostorScores = trials.filter { !$0.isTarget }.map(\.score)

        func rates(at t: Double) -> (far: Double?, frr: Double?) {
            let far = impostorScores.isEmpty ? nil : Double(impostorScores.filter { $0 >= t }.count) / Double(impostorScores.count)
            let frr = targetScores.isEmpty ? nil : Double(targetScores.filter { $0 < t }.count) / Double(targetScores.count)
            return (far, frr)
        }

        var eer: Double?
        var eerThreshold: Double?
        if !targetScores.isEmpty && !impostorScores.isEmpty {
            // Sort once, sweep the unique scores ascending with running counts below the candidate:
            // FRR count = targets below it, FAR count = impostors not below it.
            let sorted = trials.sorted { $0.score < $1.score }
            let targetTotal = targetScores.count, impostorTotal = impostorScores.count
            var targetsBelow = 0, impostorsBelow = 0
            var bestGap = Int.max  // |fa*T - fr*I|, i.e. |FAR - FRR| scaled by T*I: exact integer comparison
            var i = 0
            while i < sorted.count {
                let candidate = sorted[i].score
                let fa = impostorTotal - impostorsBelow
                let fr = targetsBelow
                let gap = abs(fa * targetTotal - fr * impostorTotal)
                if gap < bestGap {  // strict: ascending order keeps the lowest threshold on ties
                    bestGap = gap
                    eer = (Double(fa) / Double(impostorTotal) + Double(fr) / Double(targetTotal)) / 2
                    eerThreshold = candidate
                }
                while i < sorted.count && sorted[i].score == candidate {
                    if sorted[i].isTarget { targetsBelow += 1 } else { impostorsBelow += 1 }
                    i += 1
                }
            }
        }

        let at = rates(at: threshold)
        return VerificationResult(
            targets: targetScores.count, impostors: impostorScores.count,
            eer: eer, eerThreshold: eerThreshold,
            threshold: threshold, falseAcceptRate: at.far, falseRejectRate: at.frr)
    }
}

public enum Voiceprints {
    /// Cosine similarity in [-1, 1].
    ///
    /// Traps (precondition) when the vectors differ in length or are empty: a wrong embedding dimension
    /// must fail loudly, not turn every score into 0 and produce a plausible-looking result.
    /// Returns 0 only for the genuine zero-norm case (an all-zero vector has no direction).
    public static func cosine(_ a: [Float], _ b: [Float]) -> Double {
        precondition(a.count == b.count && !a.isEmpty, "cosine: voiceprints must share one nonzero length (got \(a.count) and \(b.count))")
        var dot = 0.0, na = 0.0, nb = 0.0
        for i in a.indices {
            let x = Double(a[i]), y = Double(b[i])
            dot += x * y; na += x * x; nb += y * y
        }
        guard na > 0, nb > 0 else { return 0 }
        return dot / (na.squareRoot() * nb.squareRoot())
    }
}

/// Identification ("which enrolled person is this?") results. Rates are nil when there were no trials.
public struct IdentificationResult: Sendable, Encodable {
    /// Clips whose person is in the gallery.
    public let closedSetTrials: Int
    /// Of those, clips whose best-matching gallery person is the right one.
    public let closedSetCorrect: Int
    public let closedSetAccuracy: Double?
    /// Every clip, scored as if its person had never enrolled.
    public let openSetTrials: Int
    /// Of those, clips whose best match (without their own person) scored below the threshold: correctly "unknown".
    public let openSetRejected: Int
    public let openSetRejectionRate: Double?
}

public enum Identification {
    /// Closed set: the top cosine over the whole gallery must belong to the clip's person.
    /// Open set: the clip's person is removed from the gallery; the clip is rejected when the top score is
    /// `< threshold` (an empty remaining gallery also rejects). Clips whose person isn't in the gallery
    /// count only toward the open set.
    public static func score(
        clips: [(person: String, voiceprint: [Float])],
        gallery: [String: [Float]],
        threshold: Double
    ) -> IdentificationResult {
        // Sorted names make the best match deterministic when scores tie.
        let names = gallery.keys.sorted()
        var closedTrials = 0, closedCorrect = 0, openRejected = 0

        for clip in clips {
            let scored = names.map { ($0, Voiceprints.cosine(clip.voiceprint, gallery[$0]!)) }

            if gallery[clip.person] != nil {
                closedTrials += 1
                var best: (name: String, score: Double)?
                for (name, s) in scored where best == nil || s > best!.score { best = (name, s) }
                if best?.name == clip.person { closedCorrect += 1 }
            }

            let others = scored.filter { $0.0 != clip.person }.map { $0.1 }
            if let top = others.max() {
                if top < threshold { openRejected += 1 }
            } else {
                openRejected += 1
            }
        }

        return IdentificationResult(
            closedSetTrials: closedTrials, closedSetCorrect: closedCorrect,
            closedSetAccuracy: closedTrials > 0 ? Double(closedCorrect) / Double(closedTrials) : nil,
            openSetTrials: clips.count, openSetRejected: openRejected,
            openSetRejectionRate: clips.isEmpty ? nil : Double(openRejected) / Double(clips.count))
    }
}
