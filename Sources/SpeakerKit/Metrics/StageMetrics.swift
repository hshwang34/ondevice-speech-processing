import Foundation

/// Timing for one pipeline stage.
///
/// Model loading (download + Core ML compilation, mostly a one-time cost) is kept separate
/// from inference so the real-time factor reflects steady-state processing speed.
public struct StageMetrics: Sendable, Codable {
    public let stage: String
    /// Time to load/compile models, or nil for stages without a model.
    public let loadSeconds: Double?
    /// Time spent processing the audio.
    public let processingSeconds: Double
    /// Duration of the audio processed.
    public let audioSeconds: Double

    public init(stage: String, loadSeconds: Double? = nil, processingSeconds: Double, audioSeconds: Double) {
        self.stage = stage
        self.loadSeconds = loadSeconds
        self.processingSeconds = processingSeconds
        self.audioSeconds = audioSeconds
    }

    /// Real-time factor: processing time / audio duration. Below 1 means faster than real time.
    public var rtf: Double { processingSeconds / audioSeconds }
    /// Inverse of RTF (FluidAudio's convention): how many seconds of audio per second of compute.
    public var rtfx: Double { audioSeconds / processingSeconds }

    // Encode the derived ratios too, so metrics.json is readable on its own.
    // Decoding uses the synthesized init and ignores the extra keys.
    private enum DerivedKeys: String, CodingKey { case rtf, rtfx }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(stage, forKey: .stage)
        try c.encodeIfPresent(loadSeconds, forKey: .loadSeconds)
        try c.encode(processingSeconds, forKey: .processingSeconds)
        try c.encode(audioSeconds, forKey: .audioSeconds)
        var d = encoder.container(keyedBy: DerivedKeys.self)
        try d.encode(rtf, forKey: .rtf)
        try d.encode(rtfx, forKey: .rtfx)
    }
}

/// Runs `body` and returns its result with the elapsed wall-clock seconds.
///
/// Uses `ContinuousClock` (monotonic, keeps counting during sleep) rather than `Date`,
/// which can jump if the system clock is adjusted. Runs `body` on the caller's actor, so actors can
/// time their own work.
public func measure<T>(isolation: isolated (any Actor)? = #isolation,
                       _ body: () async throws -> T) async rethrows -> (T, seconds: Double) {
    let clock = ContinuousClock()
    let start = clock.now
    let result = try await body()
    let c = (clock.now - start).components
    return (result, Double(c.seconds) + Double(c.attoseconds) / 1e18)
}
