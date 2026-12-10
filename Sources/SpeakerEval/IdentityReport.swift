import Foundation

/// Report types for the identity (speaker recognition) harnesses. JSON style matches `EvalReport`:
/// pretty-printed with sorted keys.
public enum IdentityReport {
    /// Harness A ("oracle"): voiceprints cut from human reference segments, so diarization errors can't interfere.
    public struct Oracle: Encodable {
        public struct Settings: Encodable {
            public let threshold: Double
            public let enrollSeconds: Double
            public let clipLengths: [Double]
            /// Cap on test clips per person per meeting per clip length (0 = no cap).
            public let maxClipsPerPersonPerMeeting: Int
            public let extractor: String
            public let meetings: [String]

            public init(threshold: Double, enrollSeconds: Double, clipLengths: [Double],
                        maxClipsPerPersonPerMeeting: Int, extractor: String, meetings: [String]) {
                self.threshold = threshold; self.enrollSeconds = enrollSeconds; self.clipLengths = clipLengths
                self.maxClipsPerPersonPerMeeting = maxClipsPerPersonPerMeeting
                self.extractor = extractor; self.meetings = meetings
            }
        }

        /// EER over the trials whose clip belongs to one person (their clips vs every gallery entry).
        public struct PersonResult: Encodable {
            public let person: String
            public let series: String
            public let clips: Int
            public let verification: VerificationResult

            public init(person: String, series: String, clips: Int, verification: VerificationResult) {
                self.person = person; self.series = series; self.clips = clips; self.verification = verification
            }
        }

        /// Everything measured for one test-clip length.
        public struct LengthResult: Encodable {
            public let clipSeconds: Double
            public let clips: Int
            /// Impostors from the clip's own series (same people, same room) and from other series (other rooms).
            public let verificationAllImpostors: VerificationResult
            public let verificationSameSeries: VerificationResult
            public let verificationOtherSeries: VerificationResult
            public let identification: IdentificationResult
            public let perPerson: [PersonResult]

            public init(clipSeconds: Double, clips: Int, verificationAllImpostors: VerificationResult,
                        verificationSameSeries: VerificationResult, verificationOtherSeries: VerificationResult,
                        identification: IdentificationResult, perPerson: [PersonResult]) {
                self.clipSeconds = clipSeconds; self.clips = clips
                self.verificationAllImpostors = verificationAllImpostors
                self.verificationSameSeries = verificationSameSeries
                self.verificationOtherSeries = verificationOtherSeries
                self.identification = identification; self.perPerson = perPerson
            }
        }

        public let settings: Settings
        public let galleryPeople: [String]
        public let results: [LengthResult]
        /// "<meeting>/<person>" entries left out: no usable enrollment audio, or no clips in that meeting.
        public let skipped: [String]
        public let notes: [String]

        public init(settings: Settings, galleryPeople: [String], results: [LengthResult],
                    skipped: [String], notes: [String]) {
            self.settings = settings; self.galleryPeople = galleryPeople; self.results = results
            self.skipped = skipped; self.notes = notes
        }

        public func write(to url: URL) throws {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(self).write(to: url)
        }
    }
}
