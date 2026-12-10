import Foundation
import SpeakerEval
import SpeakerKit

// Replays a recording through the same live pass the phone runs (captions, live speakers, live
// names, word tagging), as fast as the models go, then the careful after-session pass and the
// live-vs-final comparison. Prints a summary and writes everything as JSON.
//
// usage: live-replay <audio.wav> [--diarizer lseend-dihard3|lseend-ami|lseend-callhome|lseend-dihard2|sortformer]
//                    [--gallery people.json] [--rttm ref.rttm [--uem ref.uem]] [--out result.json]
//                    [--no-offline] [--chunk-ms 85]

let usage = """
    usage: live-replay <audio.wav> [--diarizer \(LiveDiarizer.Engine.all.map(\.id).joined(separator: "|"))]
                       [--gallery people.json] [--rttm ref.rttm [--uem ref.uem]] [--out result.json]
                       [--no-offline] [--chunk-ms 85]
    """

var options: [String: String] = [:]
var flags = Set<String>()
var positional: [String] = []
var it = CommandLine.arguments.dropFirst().makeIterator()
while let arg = it.next() {
    if arg == "--no-offline" { flags.insert("no-offline"); continue }
    if arg.hasPrefix("--") {
        guard let value = it.next() else { print(usage); exit(64) }
        options[String(arg.dropFirst(2))] = value
    } else {
        positional.append(arg)
    }
}
guard let audioPath = positional.first,
      let engine = LiveDiarizer.Engine(id: options["diarizer"] ?? LiveDiarizer.Engine.default.id)
else {
    print(usage)
    exit(64)
}
let audioURL = URL(fileURLWithPath: audioPath)
let chunkSamples = Int((Double(options["chunk-ms"] ?? "85") ?? 85) * 16)

struct Report: Encodable {
    struct Live: Encodable {
        let speakers: [String: Double]
        let segmentSeconds: Double
        let segments: [SpeakerSegment]
        let names: [String: String]
        let nameAttempts: [LiveNamer.Attempt]
        let latency: LatencyLog
        let words: Int
        let lastError: String?
    }
    struct Final: Encodable {
        let speakers: [FinalSpeaker]
        let segments: [SpeakerSegment]
        /// Live segments scored against the careful pass's (strict), when there is no human reference.
        let liveVsFinalDER: DERResult
        let reconciliation: Reconciliation
        let percentChanged: Double
        let wallSeconds: Double
    }
    let audio: String
    let audioSeconds: Double
    let diarizer: String
    let galleryNames: [String]
    let liveWallSeconds: Double
    let live: Live
    let liveDERStrict: DERResult?
    let liveDERGenerous: DERResult?
    let final: Final?
}

func f(_ x: Double, _ digits: Int = 1) -> String { String(format: "%.\(digits)f", x) }

do {
    var gallery: [String: [Float]] = [:]
    if let path = options["gallery"] {
        gallery = try JSONDecoder().decode([String: [Float]].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    }
    let clip = try AudioLoader().load(audioURL)
    print("audio \(audioURL.lastPathComponent): \(f(clip.duration)) s · live speakers \(engine.id) · "
          + "gallery \(gallery.keys.sorted().joined(separator: ", "))")

    // Live pass: same pipeline as the app, on the audio clock (no microphone).
    let pipeline = LivePipeline(diarizer: engine, gallery: gallery, audioClock: true)
    let (_, load) = try await measure { try await pipeline.prepare() }
    print("live models loaded in \(f(load, 2)) s")
    await pipeline.start { _ in }
    let converter = StreamConverter()  // the phone's path; identity at 16 kHz
    let anchor = ContinuousClock.now
    let (live, liveWall) = try await measure { () async throws -> LiveResult in
        var offset = 0
        while offset < clip.samples.count {
            let end = min(offset + chunkSamples, clip.samples.count)
            let chunk = Array(clip.samples[offset..<end])
            let seconds = Double(chunk.count) / 16_000
            let samples = try converter.convert(chunk, sampleRate: 16_000)
            pipeline.feed(samples, capturedSeconds: seconds,
                          capturedAt: anchor.advanced(by: .seconds(Double(offset) / 16_000)))
            offset = end
            // Keep at most ~5 s queued, so a long file never sits in memory twice.
            while Double(offset) / 16_000 - (await pipeline.processedSeconds()) > 5 {
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        let tail = try converter.finish()
        pipeline.feed(tail, capturedSeconds: 0, capturedAt: .now)
        return await pipeline.stop()
    }
    let lastError = await pipeline.lastError
    await pipeline.cleanup()

    let speakerTimes = Dictionary(grouping: live.segments, by: \.speaker)
        .mapValues { $0.reduce(0) { $0 + $1.end - $1.start } }
    let segmentSeconds = speakerTimes.values.reduce(0, +)
    print("\nLIVE (\(f(liveWall)) s wall, \(f(clip.duration / max(liveWall, 1e-9), 0))× real time)")
    print("  speakers: " + speakerTimes.sorted { $0.key < $1.key }.map { "\($0.key) \(f($0.value)) s" }
        .joined(separator: ", ") + "  (total \(f(segmentSeconds)) s of \(f(clip.duration)) s audio)")
    print("  live segments: \(live.segments.count), last ends at \(f(live.segments.map(\.end).max() ?? 0, 2)) s")
    print("  names: " + (live.names.isEmpty ? "none" : live.names.sorted { $0.key < $1.key }
        .map { "\($0.key)=\($0.value)" }.joined(separator: ", ")))
    let attempts = live.nameAttempts ?? []
    print("  naming attempts: \(attempts.count)")
    for a in attempts {
        print("    t=\(f(a.at)) s \(a.speaker): \(f(a.audioSeconds)) s audio → best \(a.best ?? "-") "
              + "\(a.score.map { f($0, 3) } ?? "-") [" + a.scores.sorted { $0.key < $1.key }.map { "\($0.key) \(f($0.value, 2))" }
                  .joined(separator: ", ") + "] → name \(a.name ?? "unknown")  (\(f(a.seconds, 3)) s)")
    }
    print("  words: \(live.words.count) (\(live.wordsAddedAtStop) at stop)")
    if let lastError { print("  last error: \(lastError)") }
    print("  latency (median / p90 / max, s; delays in audio time: model look-ahead only):")
    for (key, s) in live.latency.summaries.sorted(by: { $0.key < $1.key }) {
        print("    \(key.padding(toLength: 22, withPad: " ", startingAt: 0)) n=\(s.count)  "
              + "\(f(s.median, 3)) / \(f(s.p90, 3)) / \(f(s.max, 3))")
    }

    var derStrict: DERResult?
    var derGenerous: DERResult?
    if let rttm = options["rttm"] {
        let reference = try RTTM.load(URL(fileURLWithPath: rttm))
        let uem: ClosedRange<Double>
        if let u = options["uem"] {
            let meeting = URL(fileURLWithPath: u).deletingPathExtension().lastPathComponent
            uem = try UEM.load(URL(fileURLWithPath: u), meeting: meeting)
        } else {
            uem = 0...clip.duration
        }
        derStrict = DER.score(reference: reference, hypothesis: live.segments, uem: uem, settings: .strict,
                              name: "strict")
        derGenerous = DER.score(reference: reference, hypothesis: live.segments, uem: uem, settings: .generous,
                                name: "generous")
        for r in [derStrict!, derGenerous!] {
            print("  live DER \(r.settings): \(f(100 * r.der))%  (missed \(f(100 * r.missedSeconds / r.referenceSeconds))%, "
                  + "false alarm \(f(100 * r.falseAlarmSeconds / r.referenceSeconds))%, "
                  + "confusion \(f(100 * r.confusionSeconds / r.referenceSeconds))%; "
                  + "\(Set(reference.map(\.speaker)).count) ref speakers, \(speakerTimes.count) live)")
        }
    }

    var final: Report.Final?
    if !flags.contains("no-offline") {
        let result = try await OfflinePass.run(audioURL: audioURL, gallery: gallery)
        let rec = Reconciliation.compute(shown: live.shown, final: result.transcript.words, finalNames: result.names)
        let vsFinal = DER.score(reference: result.segments, hypothesis: live.segments, uem: 0...clip.duration,
                                settings: .strict, name: "live vs careful pass (strict)")
        final = Report.Final(speakers: result.speakers, segments: result.segments, liveVsFinalDER: vsFinal,
                             reconciliation: rec, percentChanged: rec.percentChanged, wallSeconds: result.wallSeconds)
        print("\nFINAL (careful pass, \(f(result.wallSeconds)) s wall)")
        for s in result.speakers {
            print("  \(s.label) → \(s.displayName)  \(f(s.soloSeconds)) s solo  "
                  + "score \(s.score.map { f($0, 3) } ?? "-")")
        }
        print("  reconciliation: \(f(rec.percentChanged))% of \(rec.comparedWords) compared words changed speaker; "
              + "mapping " + rec.labelMapping.sorted { $0.key < $1.key }.map { "\($0.key)→\($0.value)" }
            .joined(separator: ", ") + "; \(rec.splitFinalSpeakers) final speaker(s) split")
        print("  live DER against the careful pass (strict): \(f(100 * vsFinal.der))%  (missed "
              + "\(f(100 * vsFinal.missedSeconds / max(vsFinal.referenceSeconds, 1e-9)))%, false alarm "
              + "\(f(100 * vsFinal.falseAlarmSeconds / max(vsFinal.referenceSeconds, 1e-9)))%, confusion "
              + "\(f(100 * vsFinal.confusionSeconds / max(vsFinal.referenceSeconds, 1e-9)))%)")
    }

    let report = Report(
        audio: audioURL.path, audioSeconds: clip.duration, diarizer: engine.id, galleryNames: gallery.keys.sorted(),
        liveWallSeconds: liveWall,
        live: .init(speakers: speakerTimes, segmentSeconds: segmentSeconds, segments: live.segments,
                    names: live.names, nameAttempts: attempts, latency: live.latency, words: live.words.count,
                    lastError: lastError),
        liveDERStrict: derStrict, liveDERGenerous: derGenerous, final: final)
    let outURL = URL(fileURLWithPath: options["out"]
        ?? "output/live-replay/\(audioURL.deletingPathExtension().lastPathComponent)-\(engine.id).json")
    try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(report).write(to: outURL)
    print("\nwritten \(outURL.path)")
} catch {
    FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
    exit(1)
}
