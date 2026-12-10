import Foundation

/// Everything one evaluation run measured, in one file (`eval.json`), so runs can be compared over time
/// (other meetings, other diarizers, other settings) without re-reading console output.
public struct EvalReport: Sendable, Encodable {
    public struct Stats: Sendable, Encodable {
        public let words: Int
        public let speakers: Int
        public let speechSeconds: Double
        public let overlapSeconds: Double
        public init(words: Int, speakers: Int, speechSeconds: Double, overlapSeconds: Double) {
            self.words = words; self.speakers = speakers
            self.speechSeconds = speechSeconds; self.overlapSeconds = overlapSeconds
        }
    }
    public struct Summary: Sendable, Encodable {
        public let derStrict: Double
        public let derGenerous: Double
        public let wer: Double
        public let cpwer: Double
        /// cpWER − WER: share of reference words lost to speaker attribution rather than recognition.
        public let attributionCost: Double
        /// Share of reference speech time the diarizer missed / invented, speakers ignored (strict convention).
        public let speechMissStrict: Double
        public let speechFalseAlarmStrict: Double
    }

    public let meeting: String
    public let transcriber: String
    public let diarizer: String
    /// Inputs that determine the numbers, so a report is reproducible.
    public let referenceFiles: [String]
    public let hypothesisDir: String
    public let normalization: String
    public let reference: Stats
    public let hypothesis: Stats
    public let summary: Summary
    public let der: [DERResult]
    public let speechDetection: [SpeechDetectionResult]
    public let wer: WERResult
    public let cpwer: CPWERResult

    public init(meeting: String, transcriber: String, diarizer: String, referenceFiles: [String],
                hypothesisDir: String, reference: Stats, hypothesis: Stats,
                derStrict: DERResult, derGenerous: DERResult,
                speechStrict: SpeechDetectionResult, speechGenerous: SpeechDetectionResult, wer: WERResult, cpwer: CPWERResult) {
        self.meeting = meeting; self.transcriber = transcriber; self.diarizer = diarizer
        self.referenceFiles = referenceFiles; self.hypothesisDir = hypothesisDir
        self.normalization = "lowercase; punctuation stripped; hyphens split; numbers spelled out; "
            + "fillers removed (\(TextNormalizer.fillers.sorted().joined(separator: ", "))); "
            + "AMI letter sequences joined; contractions and British spellings mapped"
        self.reference = reference; self.hypothesis = hypothesis
        self.summary = Summary(derStrict: derStrict.der, derGenerous: derGenerous.der, wer: wer.wer,
                               cpwer: cpwer.cpwer, attributionCost: cpwer.cpwer - wer.wer,
                               speechMissStrict: speechStrict.missRate,
                               speechFalseAlarmStrict: speechStrict.falseAlarmRate)
        self.der = [derStrict, derGenerous]
        self.speechDetection = [speechStrict, speechGenerous]; self.wer = wer; self.cpwer = cpwer
    }

    public func write(to url: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(self).write(to: url)
    }
}
