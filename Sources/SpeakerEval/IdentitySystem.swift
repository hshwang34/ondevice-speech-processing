import Foundation
import SpeakerKit

/// How one detected speaker's identity decision compares with the truth.
public enum Outcome: String, Sendable, Encodable {
    /// Truth is an enrolled person and the system named that person.
    case correct
    /// Truth is an enrolled person and the system named someone else.
    case wrongPerson
    /// Truth is a stranger (no enrolled person), but the system named someone: a false accept.
    case strangerNamed
    /// Truth is no enrolled person and the system said "new".
    case correctlyNew
    /// Truth is an enrolled person, but the system said "new".
    case missedKnown
    /// The speaker had no voiceprint, so no decision could be made.
    case noVoiceprint
}

/// One detected speaker's prediction and how it scored.
public struct SpeakerDecision: Sendable, Encodable {
    public let detected: String
    /// The predicted person; nil means "new".
    public let predicted: String?
    /// Highest cosine against the gallery, when known.
    public let bestScore: Double?
    /// The reference person this detected speaker maps to (DER optimal mapping); nil when it maps to nobody.
    public let truth: String?
    public let outcome: Outcome

    public init(detected: String, predicted: String?, bestScore: Double?, truth: String?, outcome: Outcome) {
        self.detected = detected
        self.predicted = predicted
        self.bestScore = bestScore
        self.truth = truth
        self.outcome = outcome
    }
}

/// A person added to the gallery after a meeting, and the detected speaker whose voiceprint was used.
public struct LearnedPerson: Sendable, Encodable {
    public let person: String
    public let detected: String
    /// Seconds the speaker talked with nobody else speaking.
    public let soloSeconds: Double
}

/// The "system" identity pipeline: match each detected speaker's voiceprint against the gallery,
/// relabel the diarizer's segments with the result, and classify each decision.
public enum IdentitySystem {
    /// For each speaker with a voiceprint, the best-scoring gallery name (cosine; ties go to the
    /// alphabetically first name), or nil when that score is below `threshold` ("new"). `score` is the best
    /// score even when the name is nil, and nil only when there is nothing to compare (no voiceprint or an
    /// empty gallery). Speakers missing from `voiceprints` get `(nil, nil)`.
    public static func predict(voiceprints: [String: [Float]], gallery: [String: [Float]],
                               threshold: Double) -> [String: (name: String?, score: Double?)] {
        var out: [String: (name: String?, score: Double?)] = [:]
        let names = gallery.keys.sorted()
        for (speaker, vp) in voiceprints {
            var best: (name: String, score: Double)?
            for name in names {
                let s = Voiceprints.cosine(vp, gallery[name]!)
                if best == nil || s > best!.score { best = (name, s) }
            }
            if let best {
                out[speaker] = (best.score >= threshold ? best.name : nil, best.score)
            } else {
                out[speaker] = (nil, nil)
            }
        }
        return out
    }

    /// Replaces each segment's speaker with the predicted name; speakers predicted as the same name merge.
    /// "New" speakers (nil prediction, or no entry in `predictions`) become `new-1`, `new-2`, … ordered by
    /// each speaker's earliest segment start (ties by detected label). Output keeps the input order.
    public static func relabel(_ segments: [SpeakerSegment], predictions: [String: String?])
        -> (segments: [SpeakerSegment], newLabels: Set<String>) {
        var firstStart: [String: Double] = [:]
        for s in segments { firstStart[s.speaker] = min(firstStart[s.speaker] ?? .infinity, s.start) }
        let newSpeakers = firstStart.keys
            .filter { (predictions[$0] ?? nil) == nil }
            .sorted { (firstStart[$0]!, $0) < (firstStart[$1]!, $1) }
        var newLabel: [String: String] = [:]
        for (i, s) in newSpeakers.enumerated() { newLabel[s] = "new-\(i + 1)" }
        let relabeled = segments.map { s in
            SpeakerSegment(speaker: (predictions[s.speaker] ?? nil) ?? newLabel[s.speaker]!, start: s.start, end: s.end)
        }
        return (relabeled, Set(newLabel.values))
    }

    /// Classifies each detected speaker's prediction against `truthMapping` (detected → reference person,
    /// the DER optimal mapping). A speaker absent from `truthMapping` maps to no reference person.
    /// A truth person who is not in `enrolled` counts like no person: "new" is right, a name is `strangerNamed`.
    /// Speakers in `withoutVoiceprint` get `.noVoiceprint` regardless. Output follows `detected` order.
    public static func decisions(detected: [String], predictions: [String: String?],
                                 truthMapping: [String: String], enrolled: Set<String>,
                                 withoutVoiceprint: Set<String> = [],
                                 scores: [String: Double] = [:]) -> [SpeakerDecision] {
        detected.map { d in
            let predicted = predictions[d] ?? nil
            let truth = truthMapping[d]
            let outcome: Outcome
            if withoutVoiceprint.contains(d) {
                outcome = .noVoiceprint
            } else if let truth, enrolled.contains(truth) {
                outcome = predicted == nil ? .missedKnown : (predicted == truth ? .correct : .wrongPerson)
            } else {
                outcome = predicted == nil ? .correctlyNew : .strangerNamed
            }
            return SpeakerDecision(detected: d, predicted: predicted, bestScore: scores[d], truth: truth, outcome: outcome)
        }
    }

    /// Simulates the user naming the people the app couldn't name, right after a meeting: each speaker
    /// predicted "new" (`predicted == nil`, not `.noVoiceprint`) is added to the gallery under its truth name.
    /// Skipped, not learned: no truth person (`skippedUnmapped`); a truth person already in `gallery`, as passed
    /// in before this call (`skippedAlreadyKnown`); fewer than `minSoloSeconds` of solo speech or no voiceprint
    /// (neither counted). When several detected speakers map to the same new person, the one with the most solo
    /// seconds wins (ties: the smaller detected label). `learned` is ordered by person name.
    public static func learn(decisions: [SpeakerDecision], soloSeconds: [String: Double],
                             voiceprints: [String: [Float]], gallery: [String: [Float]],
                             minSoloSeconds: Double = 10)
        -> (added: [String: [Float]], learned: [LearnedPerson], skippedUnmapped: Int, skippedAlreadyKnown: Int) {
        var skippedUnmapped = 0
        var skippedAlreadyKnown = 0
        var best: [String: LearnedPerson] = [:]
        for d in decisions where d.predicted == nil && d.outcome != .noVoiceprint {
            guard let truth = d.truth else { skippedUnmapped += 1; continue }
            if gallery[truth] != nil { skippedAlreadyKnown += 1; continue }
            let solo = soloSeconds[d.detected] ?? 0
            guard solo >= minSoloSeconds, voiceprints[d.detected] != nil else { continue }
            if let current = best[truth] {
                let candidateWins = solo > current.soloSeconds || (solo == current.soloSeconds && d.detected < current.detected)
                if !candidateWins { continue }
            }
            best[truth] = LearnedPerson(person: truth, detected: d.detected, soloSeconds: solo)
        }
        var added: [String: [Float]] = [:]
        for (person, l) in best { added[person] = voiceprints[l.detected]! }
        return (added, best.values.sorted { $0.person < $1.person }, skippedUnmapped, skippedAlreadyKnown)
    }
}
