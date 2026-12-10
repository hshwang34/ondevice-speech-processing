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

    public static func run(audioURL: URL, gallery: [String: [Float]],
                           threshold: Double = VoiceprintMatcher.defaultThreshold,
                           minLearnSeconds: Double = 10,
                           progress: @escaping @Sendable (Phase) -> Void = { _ in }) async throws -> OfflineResult {
        let (result, wall) = try await measure { () async throws -> OfflineResult in
            var stages: [StageMetrics] = []

            progress(.loadingAudio)
            let (clip, loadAudio) = try await measure { try AudioLoader().load(audioURL) }
            let audioSeconds = clip.duration
            stages.append(StageMetrics(stage: "audio", processingSeconds: loadAudio, audioSeconds: audioSeconds))

            progress(.diarizing)
            let diarization: Diarization
            do {
                guard let diarizer = DiarizerFactory.make("pyannote", minSegmentDuration: 0) else {
                    throw DiarizerError.notPrepared
                }
                let (_, load) = try await measure { try await diarizer.prepare() }
                let (d, run) = try await measure { try await diarizer.diarize(clip) }
                diarization = d
                stages.append(StageMetrics(stage: "diarization", loadSeconds: load, processingSeconds: run,
                                           audioSeconds: audioSeconds))
            }

            progress(.transcribing)
            let transcript: Transcript
            do {
                let transcriber = ParakeetTranscriber()
                let (_, load) = try await measure { try await transcriber.prepare() }
                let (t, run) = try await measure { try await transcriber.transcribe(clip) }
                transcript = t
                stages.append(StageMetrics(stage: "transcription", loadSeconds: load, processingSeconds: run,
                                           audioSeconds: audioSeconds))
            }

            progress(.aligning)
            let (aligned, alignSeconds) = await measure { TranscriptAligner().align(transcript, diarization) }
            stages.append(StageMetrics(stage: "alignment", processingSeconds: alignSeconds, audioSeconds: audioSeconds))

            progress(.voiceprints)
            let solo = SpeechRegions.solo(diarization.segments)
            var voiceprints: [String: [Float]] = [:]
            do {
                let extractor = WeSpeakerVoiceprintExtractor()
                let (_, load) = try await measure { try await extractor.prepare() }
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
        var updates: [String: [Float]] = [:]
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
                if let vp, soloSeconds >= minLearnSeconds, let old = updates[person] ?? gallery[person],
                   old.count == vp.count {
                    updates[person] = Chunking.average([old, vp])
                }
            } else {
                unknown += 1
                display = "Unknown \(unknown)"
            }
            out.append(FinalSpeaker(label: label, person: person, score: match?.score ?? nil, displayName: display,
                                    soloSeconds: soloSeconds, voiceprint: vp,
                                    sample: SpeechRegions.longest(regions, maxSeconds: 6)))
        }
        return (out, updates)
    }
}
