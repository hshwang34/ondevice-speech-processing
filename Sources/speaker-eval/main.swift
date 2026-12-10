import Foundation
import SpeakerEval
import SpeakerKit

// usage: speaker-eval --meeting ES2004a [--data data/ami] [--hyp output/ES2004a.Mix-Headset]
var options: [String: String] = [:]
var it = CommandLine.arguments.dropFirst().makeIterator()
while let flag = it.next() {
    guard flag.hasPrefix("--"), let value = it.next() else {
        print("usage: speaker-eval --meeting <id> [--data data/ami] [--hyp output/<id>.Mix-Headset]")
        exit(64)
    }
    options[String(flag.dropFirst(2))] = value
}
guard let meeting = options["meeting"] else {
    print("usage: speaker-eval --meeting <id> [--data data/ami] [--hyp output/<id>.Mix-Headset]")
    exit(64)
}
let dataDir = URL(fileURLWithPath: options["data"] ?? "data/ami")
let hypDir = URL(fileURLWithPath: options["hyp"] ?? "output/\(meeting).Mix-Headset")

func readJSON<T: Decodable>(_ type: T.Type, _ name: String) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(contentsOf: hypDir.appendingPathComponent(name)))
}

func row(_ label: String, _ ref: String, _ hyp: String) {
    print(label.padding(toLength: 30, withPad: " ", startingAt: 0)
          + ref.padding(toLength: 14, withPad: " ", startingAt: 0) + hyp)
}

do {
    // Reference: human word transcript (NXT XML) and the standard "who spoke when" RTTM.
    let ref = try AMIReferenceLoader.load(meeting: meeting, annotationsDir: dataDir.appendingPathComponent("manual"))
    let refSegments = try RTTM.load(dataDir.appendingPathComponent("\(meeting).rttm"))

    // Hypothesis: our pipeline's outputs, read back from JSON (no models are run here).
    let transcript = try readJSON(Transcript.self, "transcript.json")
    let diarization = try readJSON(Diarization.self, "diarization.json")

    print("meeting \(meeting): reference vs hypothesis\n")
    row("", "reference", "hypothesis")
    row("words", "\(ref.words.count)", "\(transcript.words.count)")
    row("speakers", "\(Set(refSegments.map(\.speaker)).count)", "\(diarization.speakers.count)")
    row("speaker segments", "\(refSegments.count)", "\(diarization.segments.count)")
    row("speech time (s)", String(format: "%.1f", Timeline.speechTime(refSegments)),
        String(format: "%.1f", Timeline.speechTime(diarization.segments)))
    row("overlapped speech (s)", String(format: "%.1f", Timeline.overlapTime(refSegments)),
        String(format: "%.1f", Timeline.overlapTime(diarization.segments)))

    print("\nreference speakers (channel → participant):")
    let refWordsBySpeaker = Dictionary(grouping: ref.words, by: \.speaker)
    let refTimes = Timeline.speakerTimes(refSegments)
    for (letter, id) in ref.speakers.sorted(by: { $0.key < $1.key }) {
        print(String(format: "  %@ → %@  %4d words  %6.1f s speech",
                     letter, id, refWordsBySpeaker[id]?.count ?? 0, refTimes[id] ?? 0))
    }
    print("hypothesis speakers:")
    let hypTimes = Timeline.speakerTimes(diarization.segments)
    for s in diarization.speakers { print(String(format: "  %@  %6.1f s speech", s, hypTimes[s] ?? 0)) }

    // Consistency: the RTTM was derived from these same annotations, so nearly every reference word
    // should sit inside a segment of its own speaker. A low number would mean we parsed or mapped wrong.
    let bySpeaker = Dictionary(grouping: refSegments, by: \.speaker)
    let consistent = ref.words.filter { w in
        let mid = (w.start + w.end) / 2
        return bySpeaker[w.speaker]?.contains { $0.start <= mid && mid <= $0.end } ?? false
    }.count
    print(String(format: "\nreference words inside own-speaker RTTM segment: %d / %d (%.1f%%)",
                 consistent, ref.words.count, 100 * Double(consistent) / Double(ref.words.count)))
    print("truncated words: \(ref.words.filter(\.truncated).count), untimed words dropped: \(ref.untimedWordCount)")
    print(String(format: "reference span: %.2f – %.2f s",
                 ref.words.first?.start ?? 0, ref.words.last?.end ?? 0))

    // E2: diarization error rate, under both scoring conventions.
    let uem = try UEM.load(dataDir.appendingPathComponent("\(meeting).uem"), meeting: meeting)
    let results = [
        DER.score(reference: refSegments, hypothesis: diarization.segments, uem: uem,
                  settings: .strict, name: "strict (no collar, overlap scored)"),
        DER.score(reference: refSegments, hypothesis: diarization.segments, uem: uem,
                  settings: .generous, name: "generous (0.25 s collar, overlap skipped)"),
    ]
    print(String(format: "\nDER (scored window %.1f–%.1f s)", uem.lowerBound, uem.upperBound))
    print("  " + "".padding(toLength: 44, withPad: " ", startingAt: 0)
          + "  ref (s)   missed      false alarm  confusion    DER")
    for r in results {
        func pct(_ x: Double) -> String { String(format: "%6.1f %4.1f%%", x, 100 * x / r.referenceSeconds) }
        print("  " + r.settings.padding(toLength: 44, withPad: " ", startingAt: 0)
              + String(format: "%7.1f   ", r.referenceSeconds)
              + pct(r.missedSeconds) + "  " + pct(r.falseAlarmSeconds) + "  " + pct(r.confusionSeconds)
              + String(format: "  %5.1f%%", 100 * r.der))
    }
    print("  mapping: " + results[0].mapping.sorted { $0.key < $1.key }.map { "\($0.key)→\($0.value)" }
        .joined(separator: ", "))

    // Speech detection: the same two conventions, but only "is anyone speaking?" (speakers ignored).
    let speech = [
        SpeechDetection.score(reference: refSegments, hypothesis: diarization.segments, uem: uem,
                              settings: .strict, name: results[0].settings),
        SpeechDetection.score(reference: refSegments, hypothesis: diarization.segments, uem: uem,
                              settings: .generous, name: results[1].settings),
    ]
    print("\nSpeech detection (speakers ignored; same scored window)")
    print("  " + "".padding(toLength: 44, withPad: " ", startingAt: 0)
          + "  ref (s)   missed      false alarm  total")
    for r in speech {
        func pct(_ x: Double) -> String { String(format: "%6.1f %4.1f%%", x, 100 * x / r.referenceSeconds) }
        print("  " + r.settings.padding(toLength: 44, withPad: " ", startingAt: 0)
              + String(format: "%7.1f   ", r.referenceSeconds)
              + pct(r.missedSeconds) + "  " + pct(r.falseAlarmSeconds)
              + String(format: "  %5.1f%%", 100 * r.errorRate))
    }

    // E3: word error rate on the text alone, speakers ignored. The reference is every speaker's words
    // merged in start-time order; during overlap that order is a guess, which E4 (cpWER) avoids.
    let refText = TextNormalizer.normalize(ref.words.sorted { $0.start < $1.start }.map(\.text))
    let hypText = TextNormalizer.normalize(transcript.words.map(\.text))
    let w = WER.score(reference: refText, hypothesis: hypText)
    print("\nWER (normalized: lowercase, no punctuation, numbers spelled out, fillers removed)")
    print(String(format: "  reference %d words, hypothesis %d words", w.referenceWords, w.hypothesisWords))
    print(String(format: "  substitutions %d (%.1f%%)  deletions %d (%.1f%%)  insertions %d (%.1f%%)  →  WER %.1f%%",
                 w.substitutions, 100 * Double(w.substitutions) / Double(w.referenceWords),
                 w.deletions, 100 * Double(w.deletions) / Double(w.referenceWords),
                 w.insertions, 100 * Double(w.insertions) / Double(w.referenceWords), 100 * w.wer))
    // The normalized texts, for inspection and for cross-checking with other WER tools.
    try (refText.joined(separator: " ") + "\n").write(to: hypDir.appendingPathComponent("wer_ref.txt"), atomically: true, encoding: .utf8)
    try (hypText.joined(separator: " ") + "\n").write(to: hypDir.appendingPathComponent("wer_hyp.txt"), atomically: true, encoding: .utf8)

    // E4: cpWER — words must also land under the right speaker. Each side's words are grouped by
    // speaker (reference: annotated speaker; hypothesis: the aligner's label) before comparing.
    let attributed = try readJSON(SpeakerTranscript.self, "speaker_transcript.json")
    let refBySpeaker = Dictionary(grouping: ref.words, by: \.speaker)
        .mapValues { TextNormalizer.normalize($0.sorted { $0.start < $1.start }.map(\.text)) }
    let hypBySpeaker = Dictionary(grouping: attributed.words.filter { $0.speaker != nil }, by: { $0.speaker! })
        .mapValues { TextNormalizer.normalize($0.sorted { $0.word.start < $1.word.start }.map(\.word.text)) }
    let unattributed = TextNormalizer.normalize(attributed.words.filter { $0.speaker == nil }.map(\.word.text)).count
    let cp = CPWER.score(reference: refBySpeaker, hypothesis: hypBySpeaker, unattributedWords: unattributed)
    print("\ncpWER (same normalization; each reference speaker paired with one hypothesis speaker)")
    for p in cp.pairs {
        let words = p.reference.map { refBySpeaker[$0]!.count } ?? 0
        print(String(format: "  %@ ↔ %@  %4d ref words  S %3d  D %3d  I %3d  WER %5.1f%%",
                     (p.reference ?? "(none)").padding(toLength: 7, withPad: " ", startingAt: 0),
                     (p.hypothesis ?? "(none)").padding(toLength: 6, withPad: " ", startingAt: 0),
                     words, p.result.substitutions, p.result.deletions, p.result.insertions, 100 * p.result.wer))
    }
    print(String(format: "  unattributed hypothesis words (counted as insertions): %d", cp.unattributedWords))
    print(String(format: "  substitutions %d  deletions %d  insertions %d  →  cpWER %.1f%%",
                 cp.substitutions, cp.deletions, cp.insertions, 100 * cp.cpwer))
    print(String(format: "  attribution cost (cpWER − WER): %.1f points", 100 * (cp.cpwer - w.wer)))
    // Per-speaker texts in meeteval's SegLST format (one segment per speaker), for cross-checking.
    func segLST(_ bySpeaker: [String: [String]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: bySpeaker.keys.sorted().map {
            ["session_id": meeting, "speaker": $0, "words": bySpeaker[$0]!.joined(separator: " "),
             "start_time": 0, "end_time": 1] as [String: Any]
        }, options: [.prettyPrinted, .sortedKeys])
    }
    try segLST(refBySpeaker).write(to: hypDir.appendingPathComponent("cpwer_ref.json"))
    try segLST(hypBySpeaker).write(to: hypDir.appendingPathComponent("cpwer_hyp.json"))

    // E5: the whole evaluation in one machine-readable file next to the outputs it scores.
    let report = EvalReport(
        meeting: meeting, transcriber: transcript.engine, diarizer: diarization.engine,
        referenceFiles: ["\(meeting).rttm", "\(meeting).uem", "manual/words/\(meeting).*.words.xml"]
            .map { dataDir.appendingPathComponent($0).relativePath },
        hypothesisDir: hypDir.relativePath,
        reference: .init(words: refText.count, speakers: Set(refSegments.map(\.speaker)).count,
                         speechSeconds: Timeline.speechTime(refSegments), overlapSeconds: Timeline.overlapTime(refSegments)),
        hypothesis: .init(words: hypText.count, speakers: diarization.speakers.count,
                          speechSeconds: Timeline.speechTime(diarization.segments),
                          overlapSeconds: Timeline.overlapTime(diarization.segments)),
        derStrict: results[0], derGenerous: results[1],
        speechStrict: speech[0], speechGenerous: speech[1], wer: w, cpwer: cp)
    let reportURL = hypDir.appendingPathComponent("eval.json")
    try report.write(to: reportURL)
    print(String(format: "\nsummary  DER %.1f%% strict / %.1f%% generous   WER %.1f%%   cpWER %.1f%%",
                 100 * results[0].der, 100 * results[1].der, 100 * w.wer, 100 * cp.cpwer))
    print("report written to \(reportURL.relativePath)")
} catch {
    FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
    exit(1)
}
