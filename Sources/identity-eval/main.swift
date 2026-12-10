import Foundation
import SpeakerKit

// usage: identity-eval system --diarizer <name|oracle> [--cache output/bench] [--gallery series|all] [same flags]
//        identity-eval oracle [--data data/ami] [--audio audio] [--out output/identity]
//        [--threshold 0.5] [--enroll-seconds 30] [--max-clips 50] [--series IS1009,ES2004,TS3003,EN2002]
let usage = """
usage: identity-eval oracle [--data data/ami] [--audio audio] [--out output/identity] \
[--threshold 0.5] [--enroll-seconds 30] [--max-clips 50] [--series IS1009,ES2004,TS3003,EN2002]
       identity-eval system --diarizer <\(DiarizerFactory.names.joined(separator: "|"))|oracle> [--cache output/bench] \
[--gallery series|all] [--data data/ami] [--audio audio] [--out output/identity] [--threshold 0.5] \
[--enroll-seconds 30] [--series IS1009,ES2004,TS3003,EN2002] [--learn] [--speakers reference|<N>]
"""

var args = Array(CommandLine.arguments.dropFirst())
guard let mode = args.first, mode == "oracle" || mode == "system" else {
    print(usage)
    exit(64)
}
args.removeFirst()

let common: Set<String> = ["data", "audio", "out", "threshold", "enroll-seconds", "series"]
let allowed: Set<String> = mode == "oracle"
    ? common.union(["max-clips"])
    : common.union(["diarizer", "cache", "gallery", "speakers"])

var options: [String: String] = [:]
var it = args.makeIterator()
while let flag = it.next() {
    if flag == "--learn" && mode == "system" {
        options["learn"] = "yes"
        continue
    }
    guard flag.hasPrefix("--"), let value = it.next() else {
        print(usage)
        exit(64)
    }
    let name = String(flag.dropFirst(2))
    guard allowed.contains(name) else {
        FileHandle.standardError.write(Data("error: unknown flag --\(name) for \(mode)\n".utf8))
        print(usage)
        exit(64)
    }
    options[name] = value
}

guard let threshold = Double(options["threshold"] ?? "0.5"),
      let enrollSeconds = Double(options["enroll-seconds"] ?? "30"),
      let maxClips = Int(options["max-clips"] ?? "50"), maxClips >= 0
else {
    print(usage)
    exit(64)
}

let seriesList = (options["series"] ?? "IS1009,ES2004,TS3003,EN2002").split(separator: ",").map(String.init)

if mode == "system" {
    let gallery = options["gallery"] ?? "series"
    guard let diarizer = options["diarizer"], gallery == "series" || gallery == "all" else {
        print(usage)
        exit(64)
    }
    guard diarizer == SystemHarness.oracleName || DiarizerFactory.names.contains(diarizer) else {
        FileHandle.standardError.write(Data("error: unknown diarizer '\(diarizer)' (use \(DiarizerFactory.names.joined(separator: ", ")), or oracle)\n".utf8))
        exit(64)
    }
    let learn = options["learn"] != nil
    if learn && gallery == "all" {
        FileHandle.standardError.write(Data("error: --learn works with --gallery series only\n".utf8))
        exit(64)
    }
    var hint: SystemHarness.SpeakerHint?
    if let value = options["speakers"] {
        if value == "reference" {
            hint = .reference
        } else if let n = Int(value), n > 0 {
            hint = .fixed(n)
        } else {
            FileHandle.standardError.write(Data("error: --speakers takes 'reference' or a positive number, got '\(value)'\n".utf8))
            exit(64)
        }
        if diarizer == SystemHarness.oracleName {
            FileHandle.standardError.write(Data("error: --speakers does not apply to --diarizer oracle (it already uses the reference)\n".utf8))
            exit(64)
        }
        if diarizer != "pyannote" {
            FileHandle.standardError.write(Data("error: only the pyannote diarizer accepts a speaker count (--speakers); '\(diarizer)' would ignore it\n".utf8))
            exit(64)
        }
    }
    let system = SystemHarness.Config(
        dataDir: URL(fileURLWithPath: options["data"] ?? "data/ami"),
        audioDir: URL(fileURLWithPath: options["audio"] ?? "audio"),
        outDir: URL(fileURLWithPath: options["out"] ?? "output/identity"),
        cacheDir: URL(fileURLWithPath: options["cache"] ?? "output/bench"),
        diarizer: diarizer, threshold: threshold, enrollSeconds: enrollSeconds,
        allGalleries: gallery == "all", series: seriesList, learn: learn, speakers: hint)
    do {
        try await SystemHarness.run(system)
    } catch {
        FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
        exit(1)
    }
    exit(0)
}

let config = OracleHarness.Config(
    dataDir: URL(fileURLWithPath: options["data"] ?? "data/ami"),
    audioDir: URL(fileURLWithPath: options["audio"] ?? "audio"),
    outDir: URL(fileURLWithPath: options["out"] ?? "output/identity"),
    threshold: threshold,
    enrollSeconds: enrollSeconds,
    maxClips: maxClips,
    series: seriesList)

do {
    try await OracleHarness.run(config)
} catch {
    FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
    exit(1)
}
