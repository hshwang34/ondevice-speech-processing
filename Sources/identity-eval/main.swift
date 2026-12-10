import Foundation

// usage: identity-eval oracle [--data data/ami] [--audio audio] [--out output/identity]
//        [--threshold 0.5] [--enroll-seconds 30] [--max-clips 50] [--series IS1009,ES2004,TS3003,EN2002]
let usage = """
usage: identity-eval oracle [--data data/ami] [--audio audio] [--out output/identity] \
[--threshold 0.5] [--enroll-seconds 30] [--max-clips 50] [--series IS1009,ES2004,TS3003,EN2002]
"""

var args = Array(CommandLine.arguments.dropFirst())
guard let mode = args.first, mode == "oracle" else {
    print(usage)
    exit(64)
}
args.removeFirst()

var options: [String: String] = [:]
var it = args.makeIterator()
while let flag = it.next() {
    guard flag.hasPrefix("--"), let value = it.next() else {
        print(usage)
        exit(64)
    }
    options[String(flag.dropFirst(2))] = value
}

guard let threshold = Double(options["threshold"] ?? "0.5"),
      let enrollSeconds = Double(options["enroll-seconds"] ?? "30"),
      let maxClips = Int(options["max-clips"] ?? "50"), maxClips >= 0
else {
    print(usage)
    exit(64)
}

let config = OracleHarness.Config(
    dataDir: URL(fileURLWithPath: options["data"] ?? "data/ami"),
    audioDir: URL(fileURLWithPath: options["audio"] ?? "audio"),
    outDir: URL(fileURLWithPath: options["out"] ?? "output/identity"),
    threshold: threshold,
    enrollSeconds: enrollSeconds,
    maxClips: maxClips,
    series: (options["series"] ?? "IS1009,ES2004,TS3003,EN2002").split(separator: ",").map(String.init))

do {
    try await OracleHarness.run(config)
} catch {
    FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
    exit(1)
}
