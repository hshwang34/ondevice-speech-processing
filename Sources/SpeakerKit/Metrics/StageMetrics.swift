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
}

/// Runs `body` and returns its result with the elapsed wall-clock seconds.
///
/// Uses `ContinuousClock` (monotonic, keeps counting during sleep) rather than `Date`,
/// which can jump if the system clock is adjusted.
public func measure<T>(_ body: () async throws -> T) async rethrows -> (T, seconds: Double) {
    let clock = ContinuousClock()
    let start = clock.now
    let result = try await body()
    let c = (clock.now - start).components
    return (result, Double(c.seconds) + Double(c.attoseconds) / 1e18)
}
