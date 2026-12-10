import Foundation
import SpeakerEval
import SpeakerKit

/// Harness B: the full pipeline. A diarizer finds the speakers, voiceprints from the diarizer's own
/// solo speech name them against a gallery enrolled on meeting "a" (the user naming everyone once),
/// and the result is scored as "who spoke when, by name" (identity error rate).
///
/// Two phases keep one model in memory at a time: phase 1 diarizes (or reads cached output) and lets
/// the diarizer go; phase 2 loads the voiceprint model.
enum SystemHarness {
    struct Config {
        let dataDir: URL
        let audioDir: URL
        let outDir: URL
        /// Root of cached diarizations: `<cache>/<diarizer>/<meeting>.Mix-Headset/diarization.json`.
        let cacheDir: URL
        /// A `DiarizerFactory` name, or "oracle" (reference RTTM, no model).
        let diarizer: String
        let threshold: Double
        let enrollSeconds: Double
        /// Match against every series' gallery instead of only the meeting's own series.
        let allGalleries: Bool
        let series: [String]
        /// Add people the gallery missed after each meeting, for the next meeting on (needs the series gallery).
        let learn: Bool
        /// Speaker-count hint for the diarizer; nil = let it decide.
        let speakers: SpeakerHint?
    }

    /// How the diarizer is told how many speakers there are.
    enum SpeakerHint {
        /// The number of distinct speakers in the meeting's reference RTTM.
        case reference
        case fixed(Int)

        /// Subfolder of the cache root: `<diarizer>`, `<diarizer>-known-count`, or `<diarizer>-n<N>`.
        func cacheName(_ diarizer: String) -> String {
            switch self {
            case .reference: return "\(diarizer)-known-count"
            case .fixed(let n): return "\(diarizer)-n\(n)"
            }
        }

        /// Report value and file-name suffix.
        var label: String {
            switch self {
            case .reference: return "reference"
            case .fixed(let n): return String(n)
            }
        }
        var fileSuffix: String {
            switch self {
            case .reference: return "_kc"
            case .fixed(let n): return "_n\(n)"
            }
        }
    }

    static let oracleName = "oracle"
    static let testSuffixes = OracleHarness.testSuffixes

    private static var log: (String) -> Void { OracleHarness.log }

    // MARK: - Phase 1

    /// Detected segments for every meeting a-d of every series, keyed by meeting.
    static func diarize(_ c: Config) async throws -> [String: [SpeakerSegment]] {
        var out: [String: [SpeakerSegment]] = [:]
        // Created only when some meeting has no cache; released when this function returns.
        // One model in memory at a time. A speaker-count hint is fixed when the diarizer is made, so a
        // different count replaces it.
        var diarizer: (any Diarizer)?
        var diarizerCount: Int?
        let loader = AudioLoader()
        for series in c.series {
            for suffix in ["a"] + testSuffixes {
                let meeting = "\(series)\(suffix)"
                if c.diarizer == oracleName {
                    out[meeting] = try RTTM.load(c.dataDir.appendingPathComponent("\(meeting).rttm"))
                    continue
                }
                let cacheName = c.speakers?.cacheName(c.diarizer) ?? c.diarizer
                let dir = c.cacheDir.appendingPathComponent(cacheName).appendingPathComponent("\(meeting).Mix-Headset")
                let file = dir.appendingPathComponent("diarization.json")
                if FileManager.default.fileExists(atPath: file.path) {
                    do {
                        out[meeting] = try JSONDecoder().decode(Diarization.self, from: Data(contentsOf: file)).segments
                    } catch {
                        throw CocoaError(.fileReadCorruptFile, userInfo: [
                            NSFilePathErrorKey: file.path, NSLocalizedDescriptionKey: "cannot decode \(file.path): \(error)"])
                    }
                    log("[\(meeting)] cached \(file.path)")
                    continue
                }
                var count: Int?
                switch c.speakers {
                case .reference?:
                    let reference = try RTTM.load(c.dataDir.appendingPathComponent("\(meeting).rttm"))
                    count = Set(reference.map(\.speaker)).count
                case .fixed(let n)?: count = n
                case nil: break
                }
                if diarizer == nil || diarizerCount != count {
                    diarizer = nil
                    guard let made = DiarizerFactory.make(c.diarizer, numSpeakers: count) else {
                        throw CocoaError(.fileReadUnknown, userInfo: [
                            NSLocalizedDescriptionKey: "unknown diarizer '\(c.diarizer)' (use \(DiarizerFactory.names.joined(separator: ", ")), or \(oracleName))"])
                    }
                    log("loading \(made.name)…")
                    try await made.prepare()
                    diarizer = made
                    diarizerCount = count
                }
                log("[\(meeting)] diarizing (no cache\(count.map { ", \($0) speakers" } ?? ""))")
                let audio = try loader.load(c.audioDir.appendingPathComponent("\(meeting).Mix-Headset.wav"))
                let result = try await diarizer!.diarize(audio)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let enc = JSONEncoder()
                enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                try enc.encode(result).write(to: file)
                out[meeting] = result.segments
            }
        }
        return out
    }

    // MARK: - Phase 2

    /// Voiceprint of each detected speaker's solo speech (enrollment-style: up to `enrollSeconds`, regions of
    /// at least 1 s, concatenated and passed once). Speakers with under 1 s of such speech are left out.
    /// Also returns the seconds each voiceprint was made from.
    private static func voiceprints(segments: [SpeakerSegment], uem: ClosedRange<Double>, samples: [Float],
                                    extractor: any VoiceprintExtractor, enrollSeconds: Double)
        async throws -> (prints: [String: [Float]], seconds: [String: Double]) {
        let regions = SoloSpeech.regions(segments, uem: uem)
        var prints: [String: [Float]] = [:], seconds: [String: Double] = [:]
        for speaker in Set(segments.map(\.speaker)).sorted() {
            let chosen = SoloSpeech.enrollment(regions[speaker] ?? [], maxSeconds: enrollSeconds)
            let audio = chosen.flatMap { OracleHarness.slice(samples, $0) }
            guard audio.count >= Int(OracleHarness.sampleRate) else { continue }
            prints[speaker] = try await extractor.voiceprint(audio)
            seconds[speaker] = Double(audio.count) / OracleHarness.sampleRate
        }
        return (prints, seconds)
    }

    static func run(_ c: Config) async throws {
        log("phase 1: diarization (\(c.diarizer))")
        let detected = try await diarize(c)

        log("phase 2: voiceprints")
        let extractor = WeSpeakerVoiceprintExtractor()
        log("loading \(extractor.name)…")
        try await extractor.prepare()
        let loader = AudioLoader()

        // Enrollment from meeting a of each series.
        var galleries: [String: [String: [Float]]] = [:]
        var enrollment: [IdentityReport.System.Enrollment] = []
        for series in c.series {
            let meeting = "\(series)a"
            log("[\(meeting)] enrolling")
            let reference = try RTTM.load(c.dataDir.appendingPathComponent("\(meeting).rttm"))
            let uem = try UEM.load(c.dataDir.appendingPathComponent("\(meeting).uem"), meeting: meeting)
            let audio = try loader.load(c.audioDir.appendingPathComponent("\(meeting).Mix-Headset.wav"))
            let segments = detected[meeting] ?? []
            let mapping = DER.score(reference: reference, hypothesis: segments, uem: uem, settings: .strict).mapping
            let (prints, secs) = try await voiceprints(segments: segments, uem: uem, samples: audio.samples,
                                                       extractor: extractor, enrollSeconds: c.enrollSeconds)
            var gallery: [String: [Float]] = [:], enrolledSeconds: [String: Double] = [:], left: [String] = []
            for speaker in Set(segments.map(\.speaker)).sorted() {
                if let person = mapping[speaker], let vp = prints[speaker] {
                    gallery[person] = vp
                    enrolledSeconds[person] = secs[speaker]
                    log(String(format: "  %@ -> %@ enrolled from %.1f s", speaker, person, secs[speaker] ?? 0))
                } else {
                    left.append(speaker)
                    log("  \(speaker): not enrolled (\(mapping[speaker] == nil ? "maps to nobody" : "under 1 s of solo speech"))")
                }
            }
            galleries[series] = gallery
            enrollment.append(.init(series: series, enrolledSeconds: enrolledSeconds, notEnrolled: left))
        }
        let combined = galleries.values.reduce(into: [String: [Float]]()) { $0.merge($1) { a, _ in a } }

        // Test meetings b-d.
        var meetings: [IdentityReport.System.Meeting] = []
        var learning: [IdentityReport.System.Learning] = []
        for series in c.series {
            // A person learned after a meeting joins `seriesGallery` only after that meeting is scored.
            var seriesGallery = galleries[series] ?? [:]
            let enrolledAtStart = Set(seriesGallery.keys)
            var everyone = enrolledAtStart
            var learnedHere: [IdentityReport.System.Learned] = []
            var skippedUnmapped = 0, skippedAlreadyKnown = 0
            if c.learn {
                let first = try RTTM.load(c.dataDir.appendingPathComponent("\(series)a.rttm"))
                everyone.formUnion(first.map(\.speaker))
            }
            for suffix in testSuffixes {
                let meeting = "\(series)\(suffix)"
                let gallery = c.allGalleries ? combined : seriesGallery
                let enrolled = Set(gallery.keys)
                let reference = try RTTM.load(c.dataDir.appendingPathComponent("\(meeting).rttm"))
                let uem = try UEM.load(c.dataDir.appendingPathComponent("\(meeting).uem"), meeting: meeting)
                let audio = try loader.load(c.audioDir.appendingPathComponent("\(meeting).Mix-Headset.wav"))
                let segments = detected[meeting] ?? []
                let speakers = Diarization(engine: c.diarizer, segments: segments).speakers

                let (prints, _) = try await voiceprints(segments: segments, uem: uem, samples: audio.samples,
                                                        extractor: extractor, enrollSeconds: c.enrollSeconds)
                let predicted = IdentitySystem.predict(voiceprints: prints, gallery: gallery, threshold: c.threshold)
                let names = predicted.mapValues { $0.name }
                let scores = predicted.compactMapValues { $0.score }
                let (relabeled, newLabels) = IdentitySystem.relabel(segments, predictions: names)

                let people = Set(reference.map(\.speaker))
                let policy = DERMapping.byName(remappable: newLabels, onto: people.subtracting(enrolled))
                let strict = DER.score(reference: reference, hypothesis: relabeled, uem: uem, settings: .strict,
                                       name: "strict", mapping: policy)
                let generous = DER.score(reference: reference, hypothesis: relabeled, uem: uem, settings: .generous,
                                         name: "generous", mapping: policy)
                let plain = DER.score(reference: reference, hypothesis: segments, uem: uem, settings: .strict, name: "strict")
                let decisions = IdentitySystem.decisions(
                    detected: speakers, predictions: names, truthMapping: plain.mapping, enrolled: enrolled,
                    withoutVoiceprint: Set(speakers).subtracting(prints.keys), scores: scores)
                var counts: [String: Int] = [:]
                for d in decisions { counts[d.outcome.rawValue, default: 0] += 1 }

                let m = IdentityReport.System.Meeting(
                    meeting: meeting, series: series, identityStrict: strict, identityGenerous: generous,
                    plainStrict: plain, decisions: decisions, outcomeCounts: counts)
                meetings.append(m)
                print(line(m))

                if c.learn {
                    everyone.formUnion(people)
                    let regions = SoloSpeech.regions(segments, uem: uem)
                    let solo = regions.mapValues { $0.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) } }
                    let result = IdentitySystem.learn(decisions: decisions, soloSeconds: solo, voiceprints: prints,
                                                      gallery: seriesGallery)
                    seriesGallery.merge(result.added) { old, _ in old }
                    skippedUnmapped += result.skippedUnmapped
                    skippedAlreadyKnown += result.skippedAlreadyKnown
                    for l in result.learned {
                        learnedHere.append(.init(person: l.person, meeting: meeting, detected: l.detected, soloSeconds: l.soloSeconds))
                    }
                    if !result.learned.isEmpty {
                        print("  learned: " + result.learned.map {
                            String(format: "%@ (from %@, %.1f s solo)", $0.person, $0.detected, $0.soloSeconds)
                        }.joined(separator: ", "))
                    }
                }
            }
            if c.learn {
                learning.append(.summarize(
                    series: series, meetings: (["a"] + testSuffixes).map { "\(series)\($0)" }, everyone: everyone, enrolled: enrolledAtStart,
                    learned: learnedHere, skippedUnmapped: skippedUnmapped, skippedAlreadyKnown: skippedAlreadyKnown))
            }
        }

        func totals(_ pick: (IdentityReport.System.Meeting) -> DERResult) -> IdentityReport.System.Totals {
            .init(referenceSeconds: meetings.map { pick($0).referenceSeconds }.reduce(0, +),
                  errorSeconds: meetings.map { pick($0).errorSeconds }.reduce(0, +))
        }
        var pooledCounts: [String: Int] = [:]
        for m in meetings { for (k, v) in m.outcomeCounts { pooledCounts[k, default: 0] += v } }
        let pooledStrict = totals { $0.identityStrict }, pooledGenerous = totals { $0.identityGenerous }
        let pooledPlain = totals { $0.plainStrict }
        print("pooled: identity \(pct(pooledStrict.rate)) strict / \(pct(pooledGenerous.rate)) generous, "
              + "plain DER \(pct(pooledPlain.rate)) strict, \(counts(pooledCounts))")

        if c.learn { print(learningSummary(learning)) }

        let notes = [
            "Thresholds and EER were measured on the same \(c.series.count) series they report on, so they are optimistic for unseen speakers.",
            "Identity error counts named time attributed to the wrong person; new-k labels may map only onto never-enrolled people.",
        ]
        let report = IdentityReport.System(
            settings: .init(diarizer: c.diarizer, threshold: c.threshold, enrollSeconds: c.enrollSeconds,
                            gallery: c.allGalleries ? "all" : "series", extractor: extractor.name, series: c.series,
                            enrollmentMethod: OracleHarness.enrollmentMethod,
                            cacheDir: c.diarizer == oracleName ? nil : c.cacheDir.path,
                            learn: c.learn, speakers: c.speakers?.label),
            enrollment: enrollment, meetings: meetings, pooledIdentityStrict: pooledStrict,
            pooledIdentityGenerous: pooledGenerous, pooledPlainStrict: pooledPlain, pooledOutcomeCounts: pooledCounts, notes: notes,
            learning: c.learn ? learning : nil)
        try FileManager.default.createDirectory(at: c.outDir, withIntermediateDirectories: true)
        let name = String(format: "identity_eval_system_%@_%@_t%.2f", c.diarizer, c.allGalleries ? "all" : "series", c.threshold)
            + (c.learn ? "_learn" : "") + (c.speakers?.fileSuffix ?? "") + ".json"
        let out = c.outDir.appendingPathComponent(name)
        try report.write(to: out)
        print("wrote \(out.path)")
    }

    /// Pooled over series: how many people the gallery could name after each meeting, and who never got named.
    private static func learningSummary(_ learning: [IdentityReport.System.Learning]) -> String {
        var counts: [String: Int] = [:]
        var never: [String] = []
        for l in learning {
            for (_, meeting) in l.namedAfter { counts[String(meeting.last ?? "?"), default: 0] += 1 }
            never += l.neverNamed.map { "\(l.series)/\($0)" }
        }
        let named = ["a"] + testSuffixes
        return "named after " + named.map { "\($0) \(counts[$0] ?? 0)" }.joined(separator: " / ")
            + ", never named \(never.count)" + (never.isEmpty ? "" : " (\(never.sorted().joined(separator: ", ")))")
    }

    private static func pct(_ v: Double) -> String { String(format: "%.1f%%", v * 100) }

    private static func counts(_ c: [String: Int]) -> String {
        c.isEmpty ? "no speakers" : c.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
    }

    private static func line(_ m: IdentityReport.System.Meeting) -> String {
        "\(m.meeting): identity \(pct(m.identityStrict.der)) strict / \(pct(m.identityGenerous.der)) generous, "
            + "plain DER \(pct(m.plainStrict.der)) strict, \(counts(m.outcomeCounts))"
    }
}
