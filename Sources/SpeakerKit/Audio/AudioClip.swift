import Foundation

/// Audio prepared for inference: 16 kHz, mono, Float32 samples in [-1, 1].
///
/// Every downstream stage (transcription, diarization) consumes the *same* `AudioClip`,
/// so all timestamps share one timeline: sample `i` is at `i / sampleRate` seconds
/// from the start of the original file.
public struct AudioClip: Sendable {
    /// Mono Float32 samples at `sampleRate`.
    public let samples: [Float]
    /// Sample rate of `samples` (Hz). Always 16 000 for the models used here.
    public let sampleRate: Double
    /// Where the audio came from.
    public let sourceURL: URL
    /// Format of the original file, before conversion (for reporting).
    public let sourceFormat: SourceFormat

    /// Duration of the converted audio in seconds. This is the denominator for RTF.
    public var duration: TimeInterval { Double(samples.count) / sampleRate }

    public init(samples: [Float], sampleRate: Double, sourceURL: URL, sourceFormat: SourceFormat) {
        self.samples = samples
        self.sampleRate = sampleRate
        self.sourceURL = sourceURL
        self.sourceFormat = sourceFormat
    }

    /// Format of the file on disk, as decoded by AVFoundation.
    public struct SourceFormat: Sendable {
        public let sampleRate: Double
        public let channelCount: Int
        /// Frame count of the original file (an estimate for compressed formats like MP3/AAC).
        public let frameCount: Int64

        public var duration: TimeInterval { Double(frameCount) / sampleRate }
    }
}
