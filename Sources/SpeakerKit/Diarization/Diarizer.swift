import Foundation

/// A speaker diarization engine ("who spoke when"). Implementations wrap a specific model/SDK
/// and return our own types, so a pipeline (pyannote, LS-EEND, Sortformer, ...) can be swapped
/// without touching alignment or output code.
public protocol Diarizer: Sendable {
    /// Human-readable engine/model name, recorded in outputs.
    var name: String { get }
    /// Download (if needed), compile and load models. Timed separately from `diarize`.
    func prepare() async throws
    /// Diarize a whole clip. Segment times are seconds from the start of `clip`.
    func diarize(_ clip: AudioClip) async throws -> Diarization
}

/// Output of a diarizer.
public struct Diarization: Sendable, Codable {
    public let engine: String
    /// Speaker turns, sorted by start time. Segments of different speakers may overlap.
    public let segments: [SpeakerSegment]
    /// Engine-specific timing breakdown (seconds), e.g. segmentation / embedding / clustering.
    public let internalTimings: [String: Double]

    public init(engine: String, segments: [SpeakerSegment], internalTimings: [String: Double] = [:]) {
        self.engine = engine
        self.segments = segments
        self.internalTimings = internalTimings
    }

    /// Distinct speaker labels in order of first appearance.
    public var speakers: [String] {
        var seen = Set<String>()
        return segments.compactMap { seen.insert($0.speaker).inserted ? $0.speaker : nil }
    }
}

/// One contiguous stretch of speech attributed to one speaker.
public struct SpeakerSegment: Sendable, Codable, Equatable {
    /// Anonymous label, only consistent within one recording (e.g. "S1").
    public let speaker: String
    /// Seconds from the start of the audio.
    public let start: Double
    public let end: Double

    public init(speaker: String, start: Double, end: Double) {
        self.speaker = speaker
        self.start = start
        self.end = end
    }
}

public enum DiarizerError: Error, LocalizedError {
    case notPrepared

    public var errorDescription: String? {
        switch self {
        case .notPrepared: "Diarizer models not loaded; call prepare() first"
        }
    }
}
