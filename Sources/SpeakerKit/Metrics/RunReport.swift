import Foundation

/// Performance summary for one end-to-end run, written as metrics.json.
public struct RunReport: Sendable, Encodable {
    public let input: String
    public let audioSeconds: Double
    public let transcriber: String
    public let diarizer: String
    public let stages: [StageMetrics]
    /// Diarizer's own breakdown. Sub-stages may run concurrently, so they need not sum to its total.
    public let diarizerInternal: [String: Double]
    /// Wall clock for the whole run, including model loading and writing outputs.
    public let wallSeconds: Double

    public init(input: String, audioSeconds: Double, transcriber: String, diarizer: String,
                stages: [StageMetrics], diarizerInternal: [String: Double], wallSeconds: Double) {
        self.input = input
        self.audioSeconds = audioSeconds
        self.transcriber = transcriber
        self.diarizer = diarizer
        self.stages = stages
        self.diarizerInternal = diarizerInternal
        self.wallSeconds = wallSeconds
    }

    /// Sum over stages, as if they ran one after another (they do).
    public var total: StageMetrics {
        StageMetrics(stage: "total",
                     loadSeconds: stages.compactMap(\.loadSeconds).reduce(0, +),
                     processingSeconds: stages.map(\.processingSeconds).reduce(0, +),
                     audioSeconds: audioSeconds)
    }

    private enum CodingKeys: String, CodingKey {
        case input, audioSeconds, transcriber, diarizer, stages, total, diarizerInternal, wallSeconds
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(input, forKey: .input)
        try c.encode(audioSeconds, forKey: .audioSeconds)
        try c.encode(transcriber, forKey: .transcriber)
        try c.encode(diarizer, forKey: .diarizer)
        try c.encode(stages, forKey: .stages)
        try c.encode(total, forKey: .total)
        try c.encode(diarizerInternal, forKey: .diarizerInternal)
        try c.encode(wallSeconds, forKey: .wallSeconds)
    }
}
