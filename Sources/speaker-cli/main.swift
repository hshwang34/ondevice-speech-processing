import Foundation
import SpeakerKit

let args = CommandLine.arguments.dropFirst()

guard let path = args.first else {
    print("speaker-cli \(SpeakerKit.version)")
    print("usage: speaker-cli <audio-file>")
    exit(64)  // EX_USAGE
}

print("speaker-cli \(SpeakerKit.version) — input: \(path)")
print("(pipeline stages not implemented yet)")
