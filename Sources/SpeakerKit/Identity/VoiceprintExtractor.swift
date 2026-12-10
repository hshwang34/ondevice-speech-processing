import Foundation

/// Turns speech into a voiceprint: one fixed-length vector that captures who is talking, so two
/// recordings of the same person land close together. Implementations wrap a specific embedding
/// model; the app and the measurement harnesses both go through this protocol.
public protocol VoiceprintExtractor: Sendable {
    /// Human-readable model name, recorded in outputs.
    var name: String { get }
    /// Download (if needed), compile and load the model. Timed separately from `voiceprint`.
    func prepare() async throws
    /// Voiceprint of 16 kHz mono audio of any length of at least 1 s (16,000 samples).
    /// The result is L2-normalized.
    func voiceprint(_ samples: [Float]) async throws -> [Float]
}

public enum VoiceprintError: Error, LocalizedError {
    /// Fewer than 16,000 samples (1 s at 16 kHz): too little speech for a stable voiceprint.
    case tooShort(samples: Int)
    /// `voiceprint` was called before `prepare()`.
    case notPrepared

    public var errorDescription: String? {
        switch self {
        case .tooShort(let n): "Audio too short for a voiceprint: \(n) samples (need at least 16000, i.e. 1 s)."
        case .notPrepared: "Voiceprint extractor not prepared; call prepare() first."
        }
    }
}

/// Helpers for audio longer than the model's fixed window.
public enum Chunking {
    /// Splits `count` samples into `ceil(count / window)` contiguous pieces of near-equal size
    /// (sizes differ by at most 1), so there is never a tiny remainder chunk. Each piece is at
    /// most `window` long. `count == 0` gives no pieces.
    public static func chunks(_ count: Int, window: Int = 160_000) -> [Range<Int>] {
        precondition(window > 0, "window must be positive")
        guard count > 0 else { return [] }
        let pieces = (count + window - 1) / window
        let base = count / pieces
        let extra = count % pieces  // the first `extra` pieces get one more sample
        var out: [Range<Int>] = []
        var start = 0
        for i in 0..<pieces {
            let end = start + base + (i < extra ? 1 : 0)
            out.append(start..<end)
            start = end
        }
        return out
    }

    /// Elementwise mean of equal-length vectors, L2-renormalized (the mean of unit vectors is
    /// shorter than 1). Callers never pass an empty list.
    public static func average(_ vs: [[Float]]) -> [Float] {
        precondition(!vs.isEmpty, "average of no vectors")
        var sum = [Float](repeating: 0, count: vs[0].count)
        for v in vs {
            precondition(v.count == sum.count, "vectors must have equal length")
            for i in sum.indices { sum[i] += v[i] }
        }
        let norm = sum.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard norm > 0 else { return sum }  // opposite vectors cancel out; nothing to normalize
        return sum.map { $0 / norm }
    }
}
