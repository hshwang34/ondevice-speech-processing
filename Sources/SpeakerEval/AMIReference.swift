import Foundation
import SpeakerKit

/// A word from a human reference transcript.
public struct ReferenceWord: Sendable, Equatable {
    public let text: String
    /// Global participant ID, e.g. "FEE013" (same IDs as the reference RTTM).
    public let speaker: String
    public let start: Double
    public let end: Double
    /// Annotator marked the word as cut off mid-way ("Tu-"), typical of false starts.
    public let truncated: Bool
}

/// Human reference for one AMI meeting: every word, with speaker and timing.
public struct AMIReference: Sendable {
    public let meeting: String
    /// NXT channel letter ("A"…"D") → global participant ID.
    public let speakers: [String: String]
    /// All words from all participants, sorted by start time.
    public let words: [ReferenceWord]
    /// Words the annotation had without timestamps (dropped from `words`).
    public let untimedWordCount: Int
}

/// Reads the AMI manual annotations (NXT XML, release 1.6.2).
///
/// Layout used: `<root>/corpusResources/meetings.xml` maps each meeting's channel letters to
/// participant IDs; `<root>/words/<meeting>.<letter>.words.xml` holds one participant's tokens.
/// Token types in the words files:
///   `<w>`              a word, or punctuation when `punc="true"` (zero duration) — punctuation is skipped
///   `<vocalsound>`     laugh, cough, ... — not a word, skipped
///   `<disfmarker>`, `<gap>`, `<pause>` — markers, skipped
public enum AMIReferenceLoader {
    public static func load(meeting: String, annotationsDir: URL) throws -> AMIReference {
        let meetingsFile = annotationsDir.appendingPathComponent("corpusResources/meetings.xml")
        let speakers = try SpeakerMapParser.parse(meetingsFile, meeting: meeting)
        guard !speakers.isEmpty else { throw AMIError.meetingNotFound(meeting) }

        var words: [ReferenceWord] = []
        var untimed = 0
        for (letter, globalName) in speakers.sorted(by: { $0.key < $1.key }) {
            let file = annotationsDir.appendingPathComponent("words/\(meeting).\(letter).words.xml")
            guard FileManager.default.fileExists(atPath: file.path) else { throw AMIError.missingFile(file) }
            let parsed = try WordsParser.parse(file, speaker: globalName)
            words += parsed.words
            untimed += parsed.untimed
        }
        words.sort { ($0.start, $0.end) < ($1.start, $1.end) }
        return AMIReference(meeting: meeting, speakers: speakers, words: words, untimedWordCount: untimed)
    }
}

/// Reads a reference RTTM ("who spoke when"): one `SPEAKER <file> <chan> <start> <dur> ... <speaker>` per line.
public enum RTTM {
    public static func load(_ url: URL) throws -> [SpeakerSegment] {
        try String(contentsOf: url, encoding: .utf8)
            .split(whereSeparator: \.isNewline)
            .compactMap { line -> SpeakerSegment? in
                let f = line.split(whereSeparator: \.isWhitespace)
                guard f.count >= 8, f[0] == "SPEAKER", let start = Double(f[3]), let dur = Double(f[4]) else {
                    return nil
                }
                return SpeakerSegment(speaker: String(f[7]), start: start, end: start + dur)
            }
            .sorted { ($0.start, $0.end) < ($1.start, $1.end) }
    }
}

public enum AMIError: Error, LocalizedError {
    case meetingNotFound(String)
    case missingFile(URL)
    case parseFailed(URL, Error?)

    public var errorDescription: String? {
        switch self {
        case .meetingNotFound(let m): "Meeting \(m) not found in meetings.xml"
        case .missingFile(let url): "Missing annotation file: \(url.path)"
        case .parseFailed(let url, let error): "Could not parse \(url.path): \(error?.localizedDescription ?? "unknown")"
        }
    }
}

// MARK: - XML parsing (Foundation's streaming SAX parser; available on macOS and iOS)

private final class SpeakerMapParser: NSObject, XMLParserDelegate {
    private let meeting: String
    private var inMeeting = false
    private var map: [String: String] = [:]

    private init(meeting: String) { self.meeting = meeting }

    static func parse(_ url: URL, meeting: String) throws -> [String: String] {
        let delegate = SpeakerMapParser(meeting: meeting)
        guard let parser = XMLParser(contentsOf: url) else { throw AMIError.missingFile(url) }
        parser.delegate = delegate
        guard parser.parse() else { throw AMIError.parseFailed(url, parser.parserError) }
        return delegate.map
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        if name == "meeting" {
            inMeeting = attributes["observation"] == meeting
        } else if name == "speaker", inMeeting, let letter = attributes["nxt_agent"],
                  let global = attributes["global_name"] {
            map[letter] = global
        }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if name == "meeting" { inMeeting = false }
    }
}

private final class WordsParser: NSObject, XMLParserDelegate {
    private let speaker: String
    private var words: [ReferenceWord] = []
    private var untimed = 0
    // State for the <w> element currently open.
    private var current: (start: Double?, end: Double?, punc: Bool, trunc: Bool)?
    private var text = ""

    private init(speaker: String) { self.speaker = speaker }

    static func parse(_ url: URL, speaker: String) throws -> (words: [ReferenceWord], untimed: Int) {
        let delegate = WordsParser(speaker: speaker)
        guard let parser = XMLParser(contentsOf: url) else { throw AMIError.missingFile(url) }
        parser.delegate = delegate
        guard parser.parse() else { throw AMIError.parseFailed(url, parser.parserError) }
        return (delegate.words, delegate.untimed)
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        guard name == "w" else { return }
        current = (attributes["starttime"].flatMap(Double.init), attributes["endtime"].flatMap(Double.init),
                   attributes["punc"] == "true", attributes["trunc"] == "true")
        text = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if current != nil { text += string }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard name == "w", let w = current else { return }
        current = nil
        let token = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !w.punc, !token.isEmpty else { return }
        guard let start = w.start, let end = w.end else {
            untimed += 1
            return
        }
        words.append(ReferenceWord(text: token, speaker: speaker, start: start, end: end, truncated: w.trunc))
    }
}
