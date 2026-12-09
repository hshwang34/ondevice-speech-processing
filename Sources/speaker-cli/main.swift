import Foundation
import SpeakerKit

let args = CommandLine.arguments.dropFirst()

guard let path = args.first else {
    print("speaker-cli \(SpeakerKit.version)")
    print("usage: speaker-cli <audio-file>")
    exit(64)  // EX_USAGE
}

let url = URL(fileURLWithPath: path)

do {
    // Stage 1: preprocessing (decode + downmix + resample). No model involved.
    let (clip, seconds) = try await measure { try AudioLoader().load(url) }
    let audio = StageMetrics(stage: "audio", processingSeconds: seconds, audioSeconds: clip.duration)

    let src = clip.sourceFormat
    print("input     \(url.lastPathComponent)")
    print(String(format: "source    %.0f Hz, %d ch, %.2f s", src.sampleRate, src.channelCount, src.duration))
    print(String(format: "converted %.0f Hz, 1 ch, %.2f s (%d samples, %.1f MB)",
                 clip.sampleRate, clip.duration, clip.samples.count,
                 Double(clip.samples.count * MemoryLayout<Float>.size) / 1_048_576))
    print(String(format: "[%@] %.3f s  RTF %.4f  (%.0fx real time)",
                 audio.stage, audio.processingSeconds, audio.rtf, audio.rtfx))
} catch {
    FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
    exit(1)
}
