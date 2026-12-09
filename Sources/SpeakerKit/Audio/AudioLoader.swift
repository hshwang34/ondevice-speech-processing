import AVFoundation
import FluidAudio

/// Decodes an audio file and converts it to the model input format (16 kHz mono Float32).
///
/// Pure signal processing, no models: AVFoundation decodes the container/codec
/// (WAV, AIFF, MP3, M4A, FLAC, ...) and `AVAudioConverter` (wrapped by FluidAudio's
/// `AudioConverter`) downmixes channels and resamples.
public struct AudioLoader: Sendable {
    /// Sample rate both Parakeet and the pyannote models were trained on.
    public static let modelSampleRate: Double = 16_000

    private let converter: AudioConverter

    /// - Parameter quality: Resampler quality. `.balanced` (FluidAudio's default) is flat to 7.5 kHz,
    ///   which covers the 0–8 kHz band a 16 kHz model can see.
    public init(quality: AudioConverter.ResamplerQuality = .balanced) {
        self.converter = AudioConverter(sampleRate: Self.modelSampleRate, resamplerQuality: quality)
    }

    /// Loads `url` and returns 16 kHz mono samples plus the original format.
    public func load(_ url: URL) throws -> AudioClip {
        // AVAudioFile reports a missing file as an opaque Core Audio OSStatus; check first.
        guard FileManager.default.fileExists(atPath: url.path) else { throw AudioLoaderError.fileNotFound(url) }

        // Read the header only, to report what the file was before conversion.
        let file = try AVAudioFile(forReading: url)
        let source = AudioClip.SourceFormat(
            sampleRate: file.processingFormat.sampleRate,
            channelCount: Int(file.processingFormat.channelCount),
            frameCount: file.length
        )

        // Streams the file through AVAudioConverter chunk by chunk, so the full-rate
        // original is never held in memory alongside the 16 kHz output.
        let samples = try converter.resampleAudioFile(url)

        guard !samples.isEmpty else { throw AudioLoaderError.emptyAudio(url) }
        return AudioClip(
            samples: samples, sampleRate: Self.modelSampleRate, sourceURL: url, sourceFormat: source)
    }
}

public enum AudioLoaderError: Error, LocalizedError {
    case fileNotFound(URL)
    case emptyAudio(URL)

    public var errorDescription: String? {
        switch self {
        case .fileNotFound(let url): "File not found: \(url.path)"
        case .emptyAudio(let url): "No audio samples decoded from \(url.path)"
        }
    }
}
