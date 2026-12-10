import Foundation
import SpeakerEval
import SpeakerKit

/// Harness A: do voiceprints cut from human reference segments identify the right person?
/// Enrolls each person of a series from meeting "a" (solo speech only), then tests clips from
/// meetings b-d against the gallery of everyone enrolled, across all series.
enum OracleHarness {
    struct Config {
        let dataDir: URL
        let audioDir: URL
        let outDir: URL
        let threshold: Double
        let enrollSeconds: Double
        /// Cap on clips per person per meeting per clip length; 0 = no cap.
        let maxClips: Int
        let series: [String]
    }

    /// One test clip with everything needed to score it.
    private struct TestClip {
        let person: String
        let series: String
        let voiceprint: [Float]
    }

    static let clipLengths: [Double] = [3, 10]
    static let testSuffixes = ["b", "c", "d"]
    static let sampleRate = 16_000.0

    static func log(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }

    /// Seconds to a sample index, clamped to the clip.
    static func index(_ t: Double, count: Int) -> Int { min(max(Int((t * sampleRate).rounded()), 0), count) }

    static func slice(_ samples: [Float], _ r: ClosedRange<Double>) -> [Float] {
        let lo = index(r.lowerBound, count: samples.count), hi = index(r.upperBound, count: samples.count)
        return hi > lo ? Array(samples[lo..<hi]) : []
    }

    /// A fixed-length test clip: starts where `r` starts and is exactly `length` seconds of samples
    /// (`Int((length * sampleRate).rounded())`, so 10 s is 160,000 samples). Nil when that runs past the audio.
    static func clip(_ samples: [Float], _ r: ClosedRange<Double>, length: Double) -> [Float]? {
        let lo = index(r.lowerBound, count: samples.count)
        let hi = lo + Int((length * sampleRate).rounded())
        return hi <= samples.count ? Array(samples[lo..<hi]) : nil
    }

    /// Method text recorded in both reports' settings.
    static let enrollmentMethod = "concatenated solo regions, ≤10 s chunks averaged and L2-renormalized"

    /// `limit` items spread evenly across `items` (all of them when `limit` is 0 or not smaller than the count).
    static func evenlySpaced<T>(_ items: [T], limit: Int) -> [T] {
        guard limit > 0, items.count > limit else { return items }
        return (0..<limit).map { items[$0 * items.count / limit] }
    }

    static func run(_ c: Config) async throws {
        let extractor = WeSpeakerVoiceprintExtractor()
        log("loading \(extractor.name)…")
        try await extractor.prepare()
        let loader = AudioLoader()

        var gallery: [String: [Float]] = [:]
        var seriesOf: [String: String] = [:]
        var skipped: [String] = []
        var clips: [Double: [TestClip]] = [:]
        var meetings: [String] = []

        for series in c.series {
            let enrollMeeting = "\(series)a"
            meetings.append(enrollMeeting)
            log("[\(enrollMeeting)] enrolling")
            let enrollSegments = try RTTM.load(c.dataDir.appendingPathComponent("\(enrollMeeting).rttm"))
            let people = Set(enrollSegments.map(\.speaker)).sorted()
            let enrollUEM = try UEM.load(c.dataDir.appendingPathComponent("\(enrollMeeting).uem"), meeting: enrollMeeting)
            let enrollAudio = try loader.load(c.audioDir.appendingPathComponent("\(enrollMeeting).Mix-Headset.wav"))
            let enrollRegions = SoloSpeech.regions(enrollSegments, uem: enrollUEM)

            for person in people {
                seriesOf[person] = series
                let chosen = SoloSpeech.enrollment(enrollRegions[person] ?? [], maxSeconds: c.enrollSeconds)
                // One concatenated buffer: the extractor chunks and averages inside, so no sliver chunks.
                let samples = chosen.flatMap { slice(enrollAudio.samples, $0) }
                guard samples.count >= Int(sampleRate) else {
                    skipped.append("\(enrollMeeting)/\(person)")
                    log("  \(person): no enrollment audio, skipped")
                    continue
                }
                gallery[person] = try await extractor.voiceprint(samples)
                log(String(format: "  %@: enrolled from %.1f s", person, Double(samples.count) / sampleRate))
            }

            for suffix in testSuffixes {
                let meeting = "\(series)\(suffix)"
                meetings.append(meeting)
                log("[\(meeting)] cutting clips")
                let segments = try RTTM.load(c.dataDir.appendingPathComponent("\(meeting).rttm"))
                let uem = try UEM.load(c.dataDir.appendingPathComponent("\(meeting).uem"), meeting: meeting)
                let audio = try loader.load(c.audioDir.appendingPathComponent("\(meeting).Mix-Headset.wav"))
                let regions = SoloSpeech.regions(segments, uem: uem)

                for person in people {
                    var any = false
                    for length in clipLengths {
                        let cut = evenlySpaced(SoloSpeech.clips(regions[person] ?? [], length: length), limit: c.maxClips)
                        if !cut.isEmpty { any = true }
                        for r in cut {
                            guard let samples = clip(audio.samples, r, length: length) else { continue }
                            let vp = try await extractor.voiceprint(samples)
                            clips[length, default: []].append(TestClip(person: person, series: series, voiceprint: vp))
                        }
                    }
                    if !any { skipped.append("\(meeting)/\(person)") }
                }
                log("  done: \(clipLengths.map { "\(Int($0)) s: \(clips[$0]?.count ?? 0) clips so far" }.joined(separator: ", "))")
            }
        }

        let results = clipLengths.map { score(length: $0, clips: clips[$0] ?? [], gallery: gallery, seriesOf: seriesOf, threshold: c.threshold) }

        let notes = [
            "Thresholds and EER were measured on the same \(Set(seriesOf.keys).count) people they report on, so they are optimistic for unseen speakers.",
            "Other-series impostors were recorded in different rooms, so other-series rejection is easier than same-series (same room, same people) and overstates real-world separation.",
        ]
        let report = IdentityReport.Oracle(
            settings: .init(threshold: c.threshold, enrollSeconds: c.enrollSeconds, clipLengths: clipLengths,
                            maxClipsPerPersonPerMeeting: c.maxClips, extractor: extractor.name, meetings: meetings,
                            enrollmentMethod: enrollmentMethod),
            galleryPeople: gallery.keys.sorted(), results: results, skipped: skipped, notes: notes)

        try FileManager.default.createDirectory(at: c.outDir, withIntermediateDirectories: true)
        let out = c.outDir.appendingPathComponent(String(format: "identity_eval_oracle_t%.2f.json", c.threshold))
        try report.write(to: out)
        printTable(results, threshold: c.threshold)
        if !skipped.isEmpty { print("skipped: \(skipped.joined(separator: ", "))") }
        print("wrote \(out.path)")
    }

    private static func score(length: Double, clips: [TestClip], gallery: [String: [Float]],
                              seriesOf: [String: String], threshold: Double) -> IdentityReport.Oracle.LengthResult {
        struct Tagged { let trial: Trial; let person: String; let sameSeries: Bool }
        var tagged: [Tagged] = []
        for clip in clips {
            for (name, vp) in gallery {
                tagged.append(Tagged(
                    trial: Trial(score: Voiceprints.cosine(clip.voiceprint, vp), isTarget: name == clip.person),
                    person: clip.person, sameSeries: seriesOf[name] == clip.series))
            }
        }
        // Targets count in every view; impostors are filtered by where they were recorded.
        func verify(_ keep: (Tagged) -> Bool) -> VerificationResult {
            Verification.score(tagged.filter { $0.trial.isTarget || keep($0) }.map(\.trial), threshold: threshold)
        }
        let people = Set(clips.map(\.person)).sorted()
        let perPerson = people.map { p in
            IdentityReport.Oracle.PersonResult(
                person: p, series: seriesOf[p] ?? "", clips: clips.filter { $0.person == p }.count,
                verification: Verification.score(tagged.filter { $0.person == p }.map(\.trial), threshold: threshold))
        }
        let ident = Identification.score(clips: clips.map { ($0.person, $0.voiceprint) }, gallery: gallery, threshold: threshold)
        return .init(
            clipSeconds: length, clips: clips.count,
            verificationAllImpostors: verify { _ in true },
            verificationSameSeries: verify { $0.sameSeries },
            verificationOtherSeries: verify { !$0.sameSeries },
            identification: ident, perPerson: perPerson)
    }

    private static func printTable(_ results: [IdentityReport.Oracle.LengthResult], threshold: Double) {
        func pct(_ v: Double?) -> String { v.map { String(format: "%.1f%%", $0 * 100) } ?? "n/a" }
        func cell(_ s: String, _ w: Int) -> String { s.padding(toLength: w, withPad: " ", startingAt: 0) }
        print("\noracle identification (threshold \(threshold))")
        print(cell("clip", 7) + cell("view", 16) + cell("EER", 9) + cell("FAR", 9) + cell("FRR", 9)
              + cell("closed acc", 12) + "open rejection")
        for r in results {
            let views: [(String, VerificationResult)] = [
                ("all", r.verificationAllImpostors), ("same-series", r.verificationSameSeries),
                ("other-series", r.verificationOtherSeries),
            ]
            for (i, (label, v)) in views.enumerated() {
                print(cell(i == 0 ? "\(Int(r.clipSeconds)) s" : "", 7) + cell(label, 16) + cell(pct(v.eer), 9)
                      + cell(pct(v.falseAcceptRate), 9) + cell(pct(v.falseRejectRate), 9)
                      + cell(i == 0 ? pct(r.identification.closedSetAccuracy) : "", 12)
                      + (i == 0 ? pct(r.identification.openSetRejectionRate) : ""))
            }
        }
    }
}
