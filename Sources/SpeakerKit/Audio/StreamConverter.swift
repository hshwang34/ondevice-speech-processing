import FluidAudio
import Foundation

/// Converts mono microphone samples at the hardware rate (usually 48 kHz) to the 16 kHz the models
/// use, one buffer at a time. Wraps FluidAudio's `AudioConverter` so app code needn't import FluidAudio.
public final class StreamConverter: Sendable {
    private let converter: AudioConverter

    public init() {
        converter = AudioConverter(sampleRate: AudioLoader.modelSampleRate, resamplerQuality: .balanced)
    }

    public func to16k(_ samples: [Float], sampleRate: Double) throws -> [Float] {
        try converter.resample(samples, from: sampleRate)
    }
}
