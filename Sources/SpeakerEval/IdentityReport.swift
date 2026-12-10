import Foundation

/// Report types for the identity (speaker recognition) harnesses. JSON style matches `EvalReport`:
/// pretty-printed with sorted keys.
public enum IdentityReport {
    static func write<T: Encodable>(_ value: T, to url: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(value).write(to: url)
    }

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
            /// How each enrollment voiceprint was made.
            public let enrollmentMethod: String

            public init(threshold: Double, enrollSeconds: Double, clipLengths: [Double],
                        maxClipsPerPersonPerMeeting: Int, extractor: String, meetings: [String],
                        enrollmentMethod: String) {
                self.enrollmentMethod = enrollmentMethod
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

        public func write(to url: URL) throws { try IdentityReport.write(self, to: url) }
    }

    /// Harness B ("system"): the real pipeline. Detected speakers are named from a gallery enrolled on
    /// meeting a, and the meeting is scored as "who spoke when, by name".
    public struct System: Encodable {
        public struct Settings: Encodable {
            public let diarizer: String
            public let threshold: Double
            public let enrollSeconds: Double
            /// "series" (own series' gallery) or "all" (every series' gallery combined).
            public let gallery: String
            public let extractor: String
            public let series: [String]
            /// How each enrollment voiceprint was made.
            public let enrollmentMethod: String
            /// Directory cached diarizations were read from / written to; nil for the oracle diarizer (no cache).
            public let cacheDir: String?
            /// Whether people were added to the gallery after each meeting (`--learn`).
            public let learn: Bool
            /// Speaker-count hint given to the diarizer: "reference" (the meeting's true count) or a fixed number; nil = none.
            public let speakers: String?

            public init(diarizer: String, threshold: Double, enrollSeconds: Double, gallery: String,
                        extractor: String, series: [String], enrollmentMethod: String, cacheDir: String?,
                        learn: Bool = false, speakers: String? = nil) {
                self.learn = learn; self.speakers = speakers
                self.enrollmentMethod = enrollmentMethod; self.cacheDir = cacheDir
                self.diarizer = diarizer; self.threshold = threshold; self.enrollSeconds = enrollSeconds
                self.gallery = gallery; self.extractor = extractor; self.series = series
            }
        }

        /// Error seconds against reference seconds, summed over meetings.
        public struct Totals: Encodable {
            public let referenceSeconds: Double
            public let errorSeconds: Double
            public var rate: Double { referenceSeconds > 0 ? errorSeconds / referenceSeconds : 0 }

            public init(referenceSeconds: Double, errorSeconds: Double) {
                self.referenceSeconds = referenceSeconds; self.errorSeconds = errorSeconds
            }

            enum CodingKeys: String, CodingKey { case referenceSeconds, errorSeconds, rate }
            public func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: CodingKeys.self)
                try c.encode(referenceSeconds, forKey: .referenceSeconds)
                try c.encode(errorSeconds, forKey: .errorSeconds)
                try c.encode(rate, forKey: .rate)
            }
        }

        /// Who was enrolled from meeting a of a series, and who could not be.
        public struct Enrollment: Encodable {
            public let series: String
            /// Reference person → seconds of solo speech the voiceprint was made from.
            public let enrolledSeconds: [String: Double]
            /// Detected speakers of meeting a left out: no mapping to a person, or under 1 s of solo speech.
            public let notEnrolled: [String]

            public init(series: String, enrolledSeconds: [String: Double], notEnrolled: [String]) {
                self.series = series; self.enrolledSeconds = enrolledSeconds; self.notEnrolled = notEnrolled
            }
        }

        /// A person added to a series' gallery after a meeting.
        public struct Learned: Encodable {
            public let person: String
            /// The meeting after which the person was added (used from the next meeting on).
            public let meeting: String
            /// The detected speaker label whose voiceprint was used.
            public let detected: String
            public let soloSeconds: Double

            public init(person: String, meeting: String, detected: String, soloSeconds: Double) {
                self.person = person; self.meeting = meeting; self.detected = detected; self.soloSeconds = soloSeconds
            }
        }

        /// How the gallery of one series grew with `--learn`.
        public struct Learning: Encodable {
            public let series: String
            public let learned: [Learned]
            /// Person → the meeting after which the gallery could name them (meeting a for enrolled people).
            /// People are those enrolled plus every reference speaker of meetings a-d. A person learned after the
            /// last meeting still counts as named after it, though no later meeting uses them.
            public let namedAfter: [String: String]
            /// The first meeting after which every person (enrolled + reference speakers of a-d) was named; nil if someone never was.
            public let everyoneNamedBy: String?
            /// People (enrolled + reference speakers of a-d) the gallery never learned, even after the last meeting.
            public let neverNamed: [String]
            /// New speakers that mapped to nobody in the reference, summed over meetings.
            public let skippedUnmapped: Int
            /// New speakers that mapped to a person already in the gallery (not added again), summed over meetings.
            public let skippedAlreadyKnown: Int

            public init(series: String, learned: [Learned], namedAfter: [String: String], everyoneNamedBy: String?,
                        neverNamed: [String], skippedUnmapped: Int, skippedAlreadyKnown: Int) {
                self.series = series; self.learned = learned; self.namedAfter = namedAfter
                self.everyoneNamedBy = everyoneNamedBy; self.neverNamed = neverNamed
                self.skippedUnmapped = skippedUnmapped; self.skippedAlreadyKnown = skippedAlreadyKnown
            }

            /// Builds the summary. `meetings` is the series in time order; `enrolled` are named after the first one,
            /// `learned` after the meeting each was added; `everyone` is every person in the series' references.
            public static func summarize(series: String, meetings: [String], everyone: Set<String>, enrolled: Set<String>,
                                         learned: [Learned], skippedUnmapped: Int, skippedAlreadyKnown: Int) -> Learning {
                var named: [String: String] = [:]
                if let first = meetings.first { for p in enrolled { named[p] = first } }
                for l in learned where named[l.person] == nil { named[l.person] = l.meeting }
                let never = everyone.filter { named[$0] == nil }.sorted()
                var by: String?
                if never.isEmpty, !everyone.isEmpty {
                    let last = everyone.compactMap { named[$0].flatMap(meetings.firstIndex(of:)) }.max()
                    by = last.map { meetings[$0] }
                }
                return Learning(series: series, learned: learned, namedAfter: named.filter { everyone.contains($0.key) },
                                everyoneNamedBy: by, neverNamed: never,
                                skippedUnmapped: skippedUnmapped, skippedAlreadyKnown: skippedAlreadyKnown)
            }
        }

        /// One test meeting (b-d).
        public struct Meeting: Encodable {
            public let meeting: String
            public let series: String
            /// Identity error rate: DER with speakers renamed to their predicted names, no optimal remapping.
            public let identityStrict: DERResult
            public let identityGenerous: DERResult
            /// Plain DER (optimal mapping, strict), for comparison.
            public let plainStrict: DERResult
            public let decisions: [SpeakerDecision]
            public let outcomeCounts: [String: Int]

            public init(meeting: String, series: String, identityStrict: DERResult, identityGenerous: DERResult,
                        plainStrict: DERResult, decisions: [SpeakerDecision], outcomeCounts: [String: Int]) {
                self.meeting = meeting; self.series = series; self.identityStrict = identityStrict
                self.identityGenerous = identityGenerous; self.plainStrict = plainStrict
                self.decisions = decisions; self.outcomeCounts = outcomeCounts
            }
        }

        public let settings: Settings
        public let enrollment: [Enrollment]
        public let meetings: [Meeting]
        public let pooledIdentityStrict: Totals
        public let pooledIdentityGenerous: Totals
        public let pooledPlainStrict: Totals
        public let pooledOutcomeCounts: [String: Int]
        public let notes: [String]
        /// One entry per series; present only with `--learn`.
        public let learning: [Learning]?

        public init(settings: Settings, enrollment: [Enrollment], meetings: [Meeting], pooledIdentityStrict: Totals,
                    pooledIdentityGenerous: Totals, pooledPlainStrict: Totals, pooledOutcomeCounts: [String: Int],
                    notes: [String], learning: [Learning]? = nil) {
            self.notes = notes; self.learning = learning
            self.settings = settings; self.enrollment = enrollment; self.meetings = meetings
            self.pooledIdentityStrict = pooledIdentityStrict; self.pooledIdentityGenerous = pooledIdentityGenerous
            self.pooledPlainStrict = pooledPlainStrict; self.pooledOutcomeCounts = pooledOutcomeCounts
        }

        public func write(to url: URL) throws { try IdentityReport.write(self, to: url) }
    }
}
