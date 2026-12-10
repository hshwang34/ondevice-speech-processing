import Foundation
import SpeakerKit

// usage: speaker-cli <audio-file> [--out <dir>] [--diarizer <name>] [--min-segment <seconds>] [--speakers N]
var args = Array(CommandLine.arguments.dropFirst())
@MainActor func option(_ flag: String) -> String? {
    guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
    defer { args.removeSubrange(i...(i + 1)) }
    return args[i + 1]
}
let outRoot = URL(fileURLWithPath: option("--out") ?? "output")
let diarizerName = option("--diarizer") ?? "pyannote"
let minSegment = option("--min-segment").flatMap(Double.init)

func usage() -> Never {
    print("speaker-cli \(SpeakerKit.version)")
    print("usage: speaker-cli <audio-file> [--out <dir>] [--diarizer <name>] [--min-segment <seconds>] [--speakers N]")
    print("  --out          output root (default ./output)")
    print("  --diarizer     \(DiarizerFactory.names.joined(separator: " | ")) (default pyannote)")
    print("  --min-segment  pyannote: shortest segment kept, seconds (default 1.0)")
    print("  --speakers     pyannote: known number of speakers, a positive integer (default: estimated)")
    exit(64)  // EX_USAGE
}
var numSpeakers: Int? = nil
if let raw = option("--speakers") {
    guard let n = Int(raw), n > 0 else {
        FileHandle.standardError.write(Data("error: --speakers needs a positive integer, got '\(raw)'\n".utf8))
        usage()
    }
    numSpeakers = n
}
guard let path = args.first,
      let selectedDiarizer = DiarizerFactory.make(diarizerName, minSegmentDuration: minSegment, numSpeakers: numSpeakers)
else { usage() }

let url = URL(fileURLWithPath: path)
let outDir = outRoot.appendingPathComponent(url.deletingPathExtension().lastPathComponent)

/// Prints the per-stage table. RTF = processing / audio duration (lower is faster);
/// "speed" is its inverse, FluidAudio's RTFx.
func printReport(_ r: RunReport) {
    func row(_ name: String, _ load: Double?, _ process: Double, _ rtf: Double?, _ speed: Double?) {
        let cols = [
            name.padding(toLength: 16, withPad: " ", startingAt: 0),
            load.map { String(format: "%9.2f", $0) } ?? "        –",
            String(format: "%12.3f", process),
            rtf.map { String(format: "%10.4f", $0) } ?? "",
            speed.map { String(format: "%9.0fx", $0) } ?? "",
        ]
        print(cols.joined())
    }
    print(String(format: "\nperformance — %.1f s of audio (%@, %@)", r.audioSeconds, r.transcriber, r.diarizer))
    print("stage           load (s) process (s)       RTF     speed")
    for m in r.stages {
        row(m.stage, m.loadSeconds, m.processingSeconds, m.rtf, m.rtfx)
        if m.stage == "diarize" {
            for key in ["segmentation", "embedding", "clustering"] {
                if let s = r.diarizerInternal[key] { row("  " + key, nil, s, nil, nil) }
            }
        }
    }
    let t = r.total
    row("total", t.loadSeconds, t.processingSeconds, t.rtf, t.rtfx)
    print(String(format: "wall clock %.2f s (includes load, I/O; diarize sub-stages run concurrently)", r.wallSeconds))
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

let runStart = ContinuousClock.now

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
    let diarizer = selectedDiarizer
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

    let wall = (ContinuousClock.now - runStart).components
    let report = RunReport(
        input: url.lastPathComponent, audioSeconds: clip.duration,
        transcriber: transcriber.name, diarizer: diarizer.name,
        stages: metrics, diarizerInternal: diarization.internalTimings,
        wallSeconds: Double(wall.seconds) + Double(wall.attoseconds) / 1e18)
    try writeJSON(report, to: "metrics.json")
    printReport(report)
} catch {
    FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
    exit(1)
}
