import Foundation
import SpeakerKit

// usage: speaker-cli <audio-file> [--out <dir>]
var args = Array(CommandLine.arguments.dropFirst())
var outRoot = URL(fileURLWithPath: "output")
if let i = args.firstIndex(of: "--out"), i + 1 < args.count {
    outRoot = URL(fileURLWithPath: args[i + 1])
    args.removeSubrange(i...(i + 1))
}

guard let path = args.first else {
    print("speaker-cli \(SpeakerKit.version)")
    print("usage: speaker-cli <audio-file> [--out <dir>]   (default --out ./output)")
    exit(64)  // EX_USAGE
}

let url = URL(fileURLWithPath: path)
let outDir = outRoot.appendingPathComponent(url.deletingPathExtension().lastPathComponent)

func report(_ m: StageMetrics) {
    let load = m.loadSeconds.map { String(format: "load %7.2f s  ", $0) } ?? String(repeating: " ", count: 16)
    let stage = ("[" + m.stage + "]").padding(toLength: 13, withPad: " ", startingAt: 0)
    print(stage + load + String(format: "process %7.3f s  RTF %.4f  (%.0fx real time)",
                                m.processingSeconds, m.rtf, m.rtfx))
}

func writeJSON<T: Encodable>(_ value: T, to name: String) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
    let file = outDir.appendingPathComponent(name)
    try encoder.encode(value).write(to: file)
    print("wrote \(file.path)")
}

func timestamp(_ s: Double) -> String {
    String(format: "%02d:%06.3f", Int(s) / 60, s.truncatingRemainder(dividingBy: 60))
}

do {
    // Stage 1: preprocessing (decode + downmix + resample). No model involved.
    let (clip, audioSeconds) = try await measure { try AudioLoader().load(url) }
    let src = clip.sourceFormat
    print("input     \(url.lastPathComponent)")
    print(String(format: "source    %.0f Hz, %d ch, %.2f s", src.sampleRate, src.channelCount, src.duration))
    print(String(format: "converted %.0f Hz, 1 ch, %.2f s (%d samples)",
                 clip.sampleRate, clip.duration, clip.samples.count))
    var metrics = [StageMetrics(stage: "audio", processingSeconds: audioSeconds, audioSeconds: clip.duration)]

    // Stage 2: transcription.
    let transcriber: any Transcriber = ParakeetTranscriber()
    print("\nloading \(transcriber.name) ...")
    let (_, loadSeconds) = try await measure { try await transcriber.prepare() }
    let (transcript, asrSeconds) = try await measure { try await transcriber.transcribe(clip) }
    metrics.append(StageMetrics(stage: "transcribe", loadSeconds: loadSeconds,
                                processingSeconds: asrSeconds, audioSeconds: clip.duration))

    print("\n\(transcript.words.count) words, confidence \(String(format: "%.3f", transcript.confidence))")
    for w in transcript.words.prefix(12) {
        print("  \(timestamp(w.start)) – \(timestamp(w.end))  \(w.text)")
    }
    if transcript.words.count > 12 { print("  ...") }
    try writeJSON(transcript, to: "transcript.json")

    // Stage 3: diarization. Runs after transcription, not concurrently, so the two stages don't
    // compete for the Neural Engine / GPU and each timing reflects one stage alone.
    let diarizer: any Diarizer = PyannoteOfflineDiarizer()
    print("\nloading \(diarizer.name) ...")
    let (_, diarLoadSeconds) = try await measure { try await diarizer.prepare() }
    let (diarization, diarSeconds) = try await measure { try await diarizer.diarize(clip) }
    metrics.append(StageMetrics(stage: "diarize", loadSeconds: diarLoadSeconds,
                                processingSeconds: diarSeconds, audioSeconds: clip.duration))

    print("\n\(diarization.speakers.count) speakers, \(diarization.segments.count) segments")
    for speaker in diarization.speakers {
        let total = diarization.segments.filter { $0.speaker == speaker }.reduce(0) { $0 + $1.end - $1.start }
        print(String(format: "  %@  %7.1f s speech", speaker, total))
    }
    for s in diarization.segments.prefix(8) {
        print("  \(timestamp(s.start)) – \(timestamp(s.end))  \(s.speaker)")
    }
    if diarization.segments.count > 8 { print("  ...") }
    try writeJSON(diarization, to: "diarization.json")

    // Stage 4: alignment. Pure logic over the two outputs above.
    let (aligned, alignSeconds) = await measure { TranscriptAligner().align(transcript, diarization) }
    metrics.append(StageMetrics(stage: "align", processingSeconds: alignSeconds, audioSeconds: clip.duration))

    let byMethod = Dictionary(grouping: aligned.words, by: \.method).mapValues(\.count)
    print("\n\(aligned.turns.count) turns; words by method: "
          + AttributedWord.Method.allCases.map { "\($0.rawValue) \(byMethod[$0] ?? 0)" }.joined(separator: ", "))
    for t in aligned.turns.prefix(10) {
        print("  [\(timestamp(t.start)) \(t.speaker ?? "??")] \(t.text)")
    }
    if aligned.turns.count > 10 { print("  ...") }
    try writeJSON(aligned, to: "speaker_transcript.json")

    print()
    metrics.forEach(report)
    for key in ["segmentation", "embedding", "clustering", "postProcessing"] {
        guard let s = diarization.internalTimings[key] else { continue }
        print("    " + key.padding(toLength: 15, withPad: " ", startingAt: 0) + String(format: "%7.3f s", s))
    }
} catch {
    FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
    exit(1)
}
