@preconcurrency import AVFoundation
import Foundation

/// Converts a continuous stream of mono buffers to one output rate, mono Float32: microphone buffers
/// (usually 48 kHz) to 16 kHz for the app, or 16 kHz to 8 kHz for the LS-EEND live speaker models.
///
/// One `AVAudioConverter` stays alive for the whole stream, so the resampling filter keeps its state
/// across buffers: no clicks at buffer boundaries and no rounding drift in the output length. Each
/// `convert` hands the converter one buffer and then reports "no data for now" (not end of stream);
/// `finish` signals end of stream and returns the filter's tail. A new input rate (route change,
/// e.g. AirPods connected) finishes the old converter and starts a new one.
///
/// Not thread-safe: use it from one task at a time (the capture consumer), never the audio thread.
public final class StreamConverter: @unchecked Sendable {
    /// The rate the app's pipeline works at.
    public static let defaultOutputRate = 16_000.0

    public let outputRate: Double
    private let outputFormat: AVAudioFormat
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?

    public init(outputRate: Double = StreamConverter.defaultOutputRate) {
        self.outputRate = outputRate
        outputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: outputRate, channels: 1,
                                     interleaved: false)!
    }

    public enum ConversionError: Error, LocalizedError {
        case unsupportedFormat(Double)
        case failed(String)

        public var errorDescription: String? {
            switch self {
            case .unsupportedFormat(let rate): "Cannot convert audio at \(rate) Hz."
            case .failed(let message): "Audio conversion failed: \(message)"
            }
        }
    }

    /// Converts the next buffer of the stream. May return slightly fewer or more samples than
    /// `count × outputRate / rate` per call (the filter's look-ahead); the total over the stream is exact.
    public func convert(_ samples: [Float], sampleRate: Double) throws -> [Float] {
        guard !samples.isEmpty else { return [] }
        if sampleRate == outputRate, converter == nil { return samples }

        var out: [Float] = []
        if inputFormat?.sampleRate != sampleRate {
            out = try finish()
            guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1,
                                             interleaved: false),
                  let c = AVAudioConverter(from: format, to: outputFormat)
            else { throw ConversionError.unsupportedFormat(sampleRate) }
            // Same quality as FluidAudio's `.balanced` (mastering algorithm, medium quality).
            c.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Mastering
            c.sampleRateConverterQuality = AVAudioQuality.medium.rawValue
            converter = c
            inputFormat = format
        }
        guard let converter, let inputFormat,
              let input = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(samples.count))
        else { throw ConversionError.unsupportedFormat(sampleRate) }
        input.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }

        // The block is called synchronously inside `convert`; the box only satisfies the
        // closure's @Sendable signature.
        let pending = PendingInput(input)
        out += try drain(converter, expected: samples.count) { _, status in
            guard let buffer = pending.take() else {
                status.pointee = .noDataNow
                return nil
            }
            status.pointee = .haveData
            return buffer
        }
        return out
    }

    /// Ends the stream: flushes the filter's tail and resets. Call once at Stop.
    public func finish() throws -> [Float] {
        guard let converter else { return [] }
        let out = try drain(converter, expected: 0) { _, status in
            status.pointee = .endOfStream
            return nil
        }
        self.converter = nil
        inputFormat = nil
        return out
    }

    /// Runs the converter until it wants more input (or the stream ended), collecting the output.
    private func drain(_ converter: AVAudioConverter, expected inputFrames: Int,
                       input: @escaping AVAudioConverterInputBlock) throws -> [Float] {
        let ratio = outputRate / converter.inputFormat.sampleRate
        let capacity = AVAudioFrameCount(Double(inputFrames) * ratio) + 1024
        var out: [Float] = []
        while true {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
                throw ConversionError.failed("could not allocate output buffer")
            }
            var error: NSError?
            let status = converter.convert(to: buffer, error: &error, withInputFrom: input)
            if let error { throw ConversionError.failed(error.localizedDescription) }
            if buffer.frameLength > 0, let data = buffer.floatChannelData?[0] {
                out.append(contentsOf: UnsafeBufferPointer(start: data, count: Int(buffer.frameLength)))
            }
            switch status {
            case .haveData: continue  // output buffer filled up; more is waiting
            case .inputRanDry, .endOfStream: return out
            case .error: throw ConversionError.failed("converter error")
            @unknown default: return out
            }
        }
    }
}

/// Hands the converter one input buffer, once.
private final class PendingInput: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?
    init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
    func take() -> AVAudioPCMBuffer? {
        defer { buffer = nil }
        return buffer
    }
}
