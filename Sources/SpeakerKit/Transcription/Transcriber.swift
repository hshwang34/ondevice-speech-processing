import Foundation

/// A speech-to-text engine. Implementations wrap a specific model/SDK and return our own types,
/// so nothing downstream (alignment, output) depends on the engine.
public protocol Transcriber: Sendable {
    /// Human-readable engine/model name, recorded in outputs.
    var name: String { get }
    /// Download (if needed), compile and load models. Timed separately from `transcribe`.
    func prepare() async throws
    /// Transcribe a whole clip. Word timestamps are seconds from the start of `clip`.
    func transcribe(_ clip: AudioClip) async throws -> Transcript
}

/// Output of a transcriber.
public struct Transcript: Sendable, Codable {
    public let engine: String
    public let text: String
    public let words: [Word]
    /// Model's overall confidence in [0, 1].
    public let confidence: Float

    public init(engine: String, text: String, words: [Word], confidence: Float) {
        self.engine = engine
        self.text = text
        self.words = words
        self.confidence = confidence
    }
}

/// A recognized word and the time span it covers in the original audio.
public struct Word: Sendable, Codable, Equatable {
    public let text: String
    /// Seconds from the start of the audio.
    public let start: Double
    public let end: Double

    public init(text: String, start: Double, end: Double) {
        self.text = text
        self.start = start
        self.end = end
    }
}
