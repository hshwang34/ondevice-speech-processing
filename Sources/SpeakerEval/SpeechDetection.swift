import Foundation
import SpeakerKit

/// How well the diarizer found WHEN anyone is speaking, ignoring who. Seconds, plus rates over the reference.
public struct SpeechDetectionResult: Sendable, Encodable {
    public let settings: String
    /// Reference speech time scored (overlap counts once, since there is only one label). The denominator.
    public let referenceSeconds: Double
    /// Reference speech with no hypothesis speech to cover it.
    public let missedSeconds: Double
    /// Hypothesis speech where the reference has none.
    public let falseAlarmSeconds: Double

    public var missRate: Double { referenceSeconds > 0 ? missedSeconds / referenceSeconds : 0 }
    public var falseAlarmRate: Double { referenceSeconds > 0 ? falseAlarmSeconds / referenceSeconds : 0 }
    public var errorRate: Double { missRate + falseAlarmRate }

    enum CodingKeys: String, CodingKey {
        case settings, referenceSeconds, missedSeconds, falseAlarmSeconds, missRate, falseAlarmRate, errorRate
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(settings, forKey: .settings)
        try c.encode(referenceSeconds, forKey: .referenceSeconds)
        try c.encode(missedSeconds, forKey: .missedSeconds)
        try c.encode(falseAlarmSeconds, forKey: .falseAlarmSeconds)
        try c.encode(missRate, forKey: .missRate)
        try c.encode(falseAlarmRate, forKey: .falseAlarmRate)
        try c.encode(errorRate, forKey: .errorRate)
    }
}

public enum SpeechDetection {
    /// Speech-vs-silence error of `hypothesis` against `reference`, inside the scoring window `uem`.
    ///
    /// The scored regions (UEM, collars, reference overlap) are decided from the original multi-speaker
    /// reference, exactly as DER does. Only then are both sides collapsed to one label, "speech",
    /// so speaker identity cannot matter and confusion cannot exist: only missed and false-alarm time remain.
    public static func score(reference: [SpeakerSegment], hypothesis: [SpeakerSegment],
                             uem: ClosedRange<Double>, settings: DERSettings,
                             name: String = "custom") -> SpeechDetectionResult {
        let scored = DER.scoredRegions(reference: reference, uem: uem, settings: settings)
        func collapse(_ segments: [SpeakerSegment]) -> [SpeakerSegment] {
            segments.map { SpeakerSegment(speaker: "speech", start: $0.start, end: $0.end) }
        }
        let intervals = DER.elementaryIntervals(reference: collapse(reference), hypothesis: collapse(hypothesis),
                                                within: scored)
        var total = 0.0, miss = 0.0, fa = 0.0
        for iv in intervals {
            let d = iv.end - iv.start
            if !iv.ref.isEmpty { total += d }
            if !iv.ref.isEmpty && iv.hyp.isEmpty { miss += d }
            if iv.ref.isEmpty && !iv.hyp.isEmpty { fa += d }
        }
        return SpeechDetectionResult(settings: name, referenceSeconds: total,
                                     missedSeconds: miss, falseAlarmSeconds: fa)
    }
}
