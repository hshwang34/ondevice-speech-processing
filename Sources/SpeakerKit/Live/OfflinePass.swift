import CoreML
import Foundation

/// One speaker found by the after-session pass.
public struct FinalSpeaker: Sendable, Codable, Equatable {
    /// Diarizer label (consistent within the session only).
    public let label: String
    /// Saved person this speaker was matched to, or nil.
    public let person: String?
    /// Best cosine against the saved people (nil when nobody is saved or there was no voiceprint).
    public let score: Double?
    /// What to show: the person's name, or "Unknown N".
    public let displayName: String
    /// Seconds where this speaker talks with nobody else.
    public let soloSeconds: Double
    /// Voiceprint from up to 30 s of solo speech (nil with under 1 s of solo speech).
    public let voiceprint: [Float]?
    /// A few seconds of this speaker's solo speech, to play back.
    public let sample: ClosedRange<Double>?

    public init(label: String, person: String?, score: Double?, displayName: String, soloSeconds: Double,
                voiceprint: [Float]?, sample: ClosedRange<Double>?) {
        self.label = label
        self.person = person
        self.score = score
        self.displayName = displayName
        self.soloSeconds = soloSeconds
        self.voiceprint = voiceprint
        self.sample = sample
    }
}

/// Result of the after-session pass.
public struct OfflineResult: Sendable, Codable {
    public let transcript: SpeakerTranscript
    public let segments: [SpeakerSegment]
    public let speakers: [FinalSpeaker]
    public let stages: [StageMetrics]
    /// Diarizer's own breakdown (segmentation / embedding / clustering ...).
    public let diarizerInternal: [String: Double]
    public let audioSeconds: Double
    /// Wall clock for the whole pass, including model loading.
    public let wallSeconds: Double
    /// Saved people whose voiceprint should be refreshed (name → new voiceprint): matched speakers
    /// with at least `minLearnSeconds` of solo speech, averaged with the stored voiceprint.
    public let galleryUpdates: [String: [Float]]

    /// Final label → saved person's name.
    public var names: [String: String] {
        Dictionary(uniqueKeysWithValues: speakers.compactMap { s in s.person.map { (s.label, $0) } })
    }
}

/// The careful pass after Stop: pyannote diarization (short segments kept), Parakeet transcription,
/// word-to-speaker alignment, then a voiceprint per speaker matched against the saved people.
/// Models run one after another and each is released before the next loads, to stay within the
/// phone's memory.
public enum OfflinePass {
    public enum Phase: String, Sendable {
        case loadingAudio, diarizing, transcribing, aligning, voiceprints, naming, done
    }

    /// - Parameters:
    ///   - computeUnits: for every model in the pass. nil keeps FluidAudio's defaults (all units, GPU
    ///     included); `.cpuAndNeuralEngine` keeps working when the screen locks, since iOS refuses GPU
    ///     work from background apps.
    public static func run(audioURL: URL, gallery: [String: [Float]],
                           threshold: Double = VoiceprintMatcher.defaultThreshold,
                           minLearnSeconds: Double = 10,
                           computeUnits: MLComputeUnits? = nil,
                           progress: @escaping @Sendable (Phase) -> Void = { _ in }) async throws -> OfflineResult {
        let (result, wall) = try await measure { () async throws -> OfflineResult in
            var stages: [StageMetrics] = []
            var audioLoadSeconds = 0.0
            var audioSeconds = 0.0

            // The audio is loaded after each model, and dropped before the next model loads, so the
            // full recording is never in memory while a model is being loaded and compiled.
            func loadAudio() async throws -> AudioClip {
                let (clip, seconds) = try await measure { try AudioLoader().load(audioURL) }
                audioLoadSeconds += seconds
                audioSeconds = clip.duration
                return clip
            }

            progress(.diarizing)
            let diarization: Diarization
            do {
                guard let diarizer = DiarizerFactory.make("pyannote", minSegmentDuration: 0,
                                                          computeUnits: computeUnits) else {
                    throw DiarizerError.notPrepared
                }
                let (_, load) = try await measure { try await diarizer.prepare() }
                progress(.loadingAudio)
                let clip = try await loadAudio()
                try Task.checkCancellation()
                progress(.diarizing)
                let (d, run) = try await measure { try await diarizer.diarize(clip) }
                diarization = d
                stages.append(StageMetrics(stage: "diarization", loadSeconds: load, processingSeconds: run,
                                           audioSeconds: audioSeconds))
            }
            try Task.checkCancellation()

            progress(.transcribing)
            let transcript: Transcript
            do {
                let transcriber = ParakeetTranscriber(computeUnits: computeUnits)
                let (_, load) = try await measure { try await transcriber.prepare() }
                let clip = try await loadAudio()
                try Task.checkCancellation()
                let (t, run) = try await measure { try await transcriber.transcribe(clip) }
                transcript = t
                stages.append(StageMetrics(stage: "transcription", loadSeconds: load, processingSeconds: run,
                                           audioSeconds: audioSeconds))
            }
            try Task.checkCancellation()

            progress(.aligning)
            let (aligned, alignSeconds) = await measure { TranscriptAligner().align(transcript, diarization) }
            stages.append(StageMetrics(stage: "alignment", processingSeconds: alignSeconds, audioSeconds: audioSeconds))

            progress(.voiceprints)
            let solo = SpeechRegions.solo(diarization.segments)
            var voiceprints: [String: [Float]] = [:]
            do {
                let extractor = WeSpeakerVoiceprintExtractor(computeUnits: computeUnits)
                let (_, load) = try await measure { try await extractor.prepare() }
                let clip = try await loadAudio()
                try Task.checkCancellation()
                let (_, run) = try await measure {
                    for speaker in diarization.speakers {
                        let regions = SpeechRegions.earliest(solo[speaker] ?? [], maxSeconds: 30)
                        let audio = SpeechRegions.samples(regions, from: clip.samples)
                        guard audio.count >= 16_000 else { continue }
                        voiceprints[speaker] = try await extractor.voiceprint(audio)
                    }
                }
                stages.append(StageMetrics(stage: "voiceprints", loadSeconds: load, processingSeconds: run,
                                           audioSeconds: audioSeconds))
            }

            progress(.naming)
            let (named, namingSeconds) = await measure {
                naming(speakers: diarization.speakers, solo: solo, voiceprints: voiceprints, gallery: gallery,
                       threshold: threshold, minLearnSeconds: minLearnSeconds)
            }
            stages.append(StageMetrics(stage: "naming", processingSeconds: namingSeconds, audioSeconds: audioSeconds))
            stages.insert(StageMetrics(stage: "audio", processingSeconds: audioLoadSeconds, audioSeconds: audioSeconds),
                          at: 0)

            progress(.done)
            return OfflineResult(transcript: aligned, segments: diarization.segments, speakers: named.speakers,
                                 stages: stages, diarizerInternal: diarization.internalTimings,
                                 audioSeconds: audioSeconds, wallSeconds: 0, galleryUpdates: named.updates)
        }
        return OfflineResult(transcript: result.transcript, segments: result.segments, speakers: result.speakers,
                             stages: result.stages, diarizerInternal: result.diarizerInternal,
                             audioSeconds: result.audioSeconds, wallSeconds: wall,
                             galleryUpdates: result.galleryUpdates)
    }

    /// Names each speaker (best saved match at or above `threshold`), numbers the rest "Unknown 1", ...
    /// in order of first appearance, and works out which saved voiceprints to refresh. Pure logic.
    public static func naming(speakers: [String], solo: [String: [ClosedRange<Double>]], voiceprints: [String: [Float]],
                              gallery: [String: [Float]], threshold: Double, minLearnSeconds: Double)
        -> (speakers: [FinalSpeaker], updates: [String: [Float]]) {
        var out: [FinalSpeaker] = []
        // Per person, the best-scoring speaker heard clearly enough to refresh their voiceprint:
        // a person matched by two final speakers is updated once, from the better match.
        var learn: [String: (voiceprint: [Float], score: Double)] = [:]
        var unknown = 0
        for label in speakers {
            let regions = solo[label] ?? []
            let soloSeconds = SpeechRegions.total(regions)
            let vp = voiceprints[label]
            let match = vp.map { VoiceprintMatcher.best($0, gallery: gallery, threshold: threshold) }
            let person = match?.name
            let display: String
            if let person {
                display = person
                if let vp, let score = match?.score, soloSeconds >= minLearnSeconds, score > (learn[person]?.score ?? -.infinity) {
                    learn[person] = (vp, score)
                }
            } else {
                unknown += 1
                display = "Unknown \(unknown)"
            }
            out.append(FinalSpeaker(label: label, person: person, score: match?.score ?? nil, displayName: display,
                                    soloSeconds: soloSeconds, voiceprint: vp,
                                    sample: SpeechRegions.longest(regions, maxSeconds: 6)))
        }
        var updates: [String: [Float]] = [:]
        for (person, best) in learn {
            if let old = gallery[person], old.count == best.voiceprint.count {
                updates[person] = Chunking.average([old, best.voiceprint])
            }
        }
        return (out, updates)
    }
}
