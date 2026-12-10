import Foundation

/// How the live speaker guesses compare with the careful after-session pass. Pure logic.
///
/// 1. Words are paired by time: each live word takes the not-yet-paired final word it overlaps
///    most. The two recognizers differ, so some words on either side stay unpaired.
/// 2. Live labels are mapped to final labels by majority vote over the paired words.
/// 3. A paired word "changed speaker" when the identities differ: by name when both sides resolved
///    the speaker to a saved person, otherwise by the mapped live label against the final label.
///    A word with a speaker on one side only also counts as changed.
public struct Reconciliation: Sendable, Codable, Equatable {
    public let liveWords: Int
    public let finalWords: Int
    public let pairedWords: Int
    public let changedWords: Int
    public let unpairedLiveWords: Int
    public let unpairedFinalWords: Int
    /// Live label → final label it mostly became.
    public let labelMapping: [String: String]

    /// Changed / paired, in percent (0 when nothing was paired).
    public var percentChanged: Double {
        pairedWords == 0 ? 0 : Double(changedWords) / Double(pairedWords) * 100
    }

    public init(liveWords: Int, finalWords: Int, pairedWords: Int, changedWords: Int,
                unpairedLiveWords: Int, unpairedFinalWords: Int, labelMapping: [String: String]) {
        self.liveWords = liveWords
        self.finalWords = finalWords
        self.pairedWords = pairedWords
        self.changedWords = changedWords
        self.unpairedLiveWords = unpairedLiveWords
        self.unpairedFinalWords = unpairedFinalWords
        self.labelMapping = labelMapping
    }

    /// - Parameters:
    ///   - liveNames: live label → saved person's name, for live speakers that were named.
    ///   - finalNames: final label → saved person's name, for final speakers that were named.
    public static func compute(live: [AttributedWord], final: [AttributedWord],
                               liveNames: [String: String], finalNames: [String: String]) -> Reconciliation {
        let pairs = pair(live.map(\.word), final.map(\.word))

        var votes: [String: [String: Int]] = [:]
        for (i, j) in pairs {
            if let l = live[i].speaker, let f = final[j].speaker { votes[l, default: [:]][f, default: 0] += 1 }
        }
        var mapping: [String: String] = [:]
        for (l, counts) in votes {
            mapping[l] = counts.max { ($0.value, $1.key) < ($1.value, $0.key) }!.key
        }

        var changed = 0
        for (i, j) in pairs {
            let l = live[i].speaker, f = final[j].speaker
            switch (l, f) {
            case (nil, nil): continue
            case (nil, _), (_, nil): changed += 1
            case let (l?, f?):
                if let ln = liveNames[l], let fn = finalNames[f] {
                    if ln != fn { changed += 1 }
                } else if mapping[l] != f {
                    changed += 1
                }
            }
        }
        return Reconciliation(liveWords: live.count, finalWords: final.count, pairedWords: pairs.count,
                              changedWords: changed, unpairedLiveWords: live.count - pairs.count,
                              unpairedFinalWords: final.count - pairs.count, labelMapping: mapping)
    }

    /// One-to-one pairing by time overlap. Both lists must be in time order. Returns (live, final) indices.
    static func pair(_ live: [Word], _ final: [Word]) -> [(Int, Int)] {
        var used = [Bool](repeating: false, count: final.count)
        var out: [(Int, Int)] = []
        var lower = 0
        for (i, w) in live.enumerated() {
            while lower < final.count, final[lower].end <= w.start { lower += 1 }
            var best: (index: Int, overlap: Double)?
            var k = lower
            while k < final.count, final[k].start < w.end {
                let overlap = min(w.end, final[k].end) - max(w.start, final[k].start)
                if !used[k], overlap > 0, overlap > (best?.overlap ?? 0) { best = (k, overlap) }
                k += 1
            }
            if let best {
                used[best.index] = true
                out.append((i, best.index))
            }
        }
        return out
    }
}
