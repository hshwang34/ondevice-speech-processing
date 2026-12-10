import Foundation
import SpeakerKit
import SwiftData

/// One recorded conversation. Large results are stored as JSON blobs (SpeakerKit's Codable types).
@Model
final class Session {
    var id: UUID
    var date: Date
    /// Seconds of audio recorded.
    var duration: Double
    /// File name of the 16 kHz mono WAV in the app's Documents folder. A name rather than a full URL,
    /// because the container path changes between installs.
    var audioFileName: String
    /// Live speaker model used ("ls-eend-..." or "sortformer-...").
    var liveDiarizer: String
    var statusRaw: String
    var errorMessage: String?
    /// `LiveResult`: live words with speakers, live segments, live names, latency log.
    var liveWordsJSON: Data?
    /// `OfflineResult`: final words with speakers, final speakers (with voiceprints), stage timings.
    var finalWordsJSON: Data?
    /// `SessionTimings`: live + after-session timings, the exported numbers.
    var timingsJSON: Data?
    /// `Reconciliation`: live vs final speaker changes.
    var reconciliationJSON: Data?
    /// Final label → name the user typed for an unknown speaker.
    var assignedNamesJSON: Data?

    init(id: UUID = UUID(), date: Date = .now, liveDiarizer: String) {
        self.id = id
        self.date = date
        self.duration = 0
        self.audioFileName = "session-\(id.uuidString).wav"
        self.liveDiarizer = liveDiarizer
        self.statusRaw = Status.recording.rawValue
    }

    enum Status: String {
        case recording, processing, done, failed
    }

    var status: Status {
        get { Status(rawValue: statusRaw) ?? .failed }
        set { statusRaw = newValue.rawValue }
    }

    var audioURL: URL { URL.documentsDirectory.appending(path: audioFileName) }

    var liveResult: LiveResult? { JSON.decode(liveWordsJSON) }
    var finalResult: OfflineResult? { JSON.decode(finalWordsJSON) }
    var timings: SessionTimings? { JSON.decode(timingsJSON) }
    var reconciliation: Reconciliation? { JSON.decode(reconciliationJSON) }
    var assignedNames: [String: String] {
        get { JSON.decode(assignedNamesJSON) ?? [:] }
        set { assignedNamesJSON = JSON.encode(newValue) }
    }
}

/// A saved person: a name and the voiceprint used to recognize them.
@Model
final class Person {
    var name: String
    /// 256 Float32 values (WeSpeaker voiceprint, L2-normalized).
    var voiceprint: Data
    var createdAt: Date
    var updatedAt: Date

    init(name: String, voiceprint: [Float]) {
        self.name = name
        self.voiceprint = Person.data(voiceprint)
        self.createdAt = .now
        self.updatedAt = .now
    }

    var vector: [Float] {
        get {
            // Copy out with unaligned loads: Data's storage need not be Float-aligned.
            voiceprint.withUnsafeBytes { raw in
                (0..<raw.count / MemoryLayout<Float>.size).map {
                    raw.loadUnaligned(fromByteOffset: $0 * MemoryLayout<Float>.size, as: Float.self)
                }
            }
        }
        set {
            voiceprint = Person.data(newValue)
            updatedAt = .now
        }
    }

    static func data(_ v: [Float]) -> Data { v.withUnsafeBufferPointer { Data(buffer: $0) } }

    /// name → voiceprint for matching. With duplicate names the most recently updated wins.
    static func gallery(_ people: [Person]) -> [String: [Float]] {
        var out: [String: [Float]] = [:]
        for p in people.sorted(by: { $0.updatedAt < $1.updatedAt }) { out[p.name] = p.vector }
        return out
    }
}

/// Timings kept per session and exported through the share sheet.
struct SessionTimings: Codable, Sendable {
    var audioSeconds: Double
    var liveCaptioner: String
    var liveDiarizer: String
    var live: LatencyLog
    /// Live model load times (seconds) by model name.
    var liveLoadSeconds: [String: Double]
    var offlineStages: [StageMetrics]
    var offlineDiarizerInternal: [String: Double]
    var offlineWallSeconds: Double?
    /// How the numbers were produced (compute units, chunk size, threshold, capture gaps).
    var settings: [String: String]?

    /// Processing seconds summed over the after-session stages.
    var offlineProcessingSeconds: Double { offlineStages.map(\.processingSeconds).reduce(0, +) }
    /// Audio seconds per second of after-session processing (excluding model loading).
    var offlineSpeedup: Double? {
        offlineProcessingSeconds > 0 ? audioSeconds / offlineProcessingSeconds : nil
    }
}

/// What the Share button exports.
struct SessionExport: Encodable, Sendable {
    let date: Date
    let audioSeconds: Double
    let timings: SessionTimings?
    let reconciliation: Reconciliation?
    let percentWordsChangedSpeaker: Double?
}

enum JSON {
    static func encode<T: Encodable>(_ value: T) -> Data? {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return try? e.encode(value)
    }

    static func decode<T: Decodable>(_ data: Data?) -> T? {
        guard let data else { return nil }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try? d.decode(T.self, from: data)
    }
}
