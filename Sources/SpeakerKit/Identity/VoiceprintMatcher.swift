import Foundation

/// Names a voiceprint by comparing it with saved people's voiceprints. Pure logic, no models.
public enum VoiceprintMatcher {
    /// Default acceptance threshold on cosine similarity, the value used in the measurement harnesses.
    public static let defaultThreshold = 0.5

    /// Result of matching one voiceprint against the saved people.
    public struct Match: Sendable, Codable, Equatable {
        /// The best-scoring person when their score reaches the threshold, otherwise nil ("unknown").
        public let name: String?
        /// The best score, even when below the threshold; nil when there was nobody to compare with.
        public let score: Double?

        public init(name: String?, score: Double?) {
            self.name = name
            self.score = score
        }
    }

    /// Cosine similarity in [-1, 1]. Mismatched lengths or empty vectors give 0 rather than a crash:
    /// a stored voiceprint from an older model must not take the app down.
    public static func cosine(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot = 0.0, na = 0.0, nb = 0.0
        for i in a.indices {
            let x = Double(a[i]), y = Double(b[i])
            dot += x * y; na += x * x; nb += y * y
        }
        guard na > 0, nb > 0 else { return 0 }
        return dot / (na.squareRoot() * nb.squareRoot())
    }

    /// Best match in `gallery` (name → voiceprint). Ties go to the alphabetically first name.
    public static func best(_ voiceprint: [Float], gallery: [String: [Float]],
                            threshold: Double = defaultThreshold) -> Match {
        var best: (name: String, score: Double)?
        for name in gallery.keys.sorted() {
            let s = cosine(voiceprint, gallery[name]!)
            if best == nil || s > best!.score { best = (name, s) }
        }
        guard let best else { return Match(name: nil, score: nil) }
        return Match(name: best.score >= threshold ? best.name : nil, score: best.score)
    }
}
