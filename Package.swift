// swift-tools-version: 6.2
// 6.2 is required for package traits, which let us drop FluidAudio subsystems we don't use.
import PackageDescription

let package = Package(
    name: "VoiceAI",
    platforms: [
        .macOS(.v14),  // FluidAudio's minimum; the offline diarizer needs macOS 14 / iOS 17
        .iOS(.v17),
    ],
    products: [
        .library(name: "SpeakerKit", targets: ["SpeakerKit"]),
        .executable(name: "speaker-cli", targets: ["speaker-cli"]),
    ],
    dependencies: [
        // Pinned exactly: FluidAudio is pre-1.0 and its API changes between minor releases.
        // Traits: only "Diarizer" — drops TTS and the NeMo text-normalization engine.
        .package(
            url: "https://github.com/FluidInference/FluidAudio.git",
            exact: "0.18.6",
            traits: ["Diarizer"]
        ),
    ],
    targets: [
        // Reusable pipeline components (audio, transcription, diarization, alignment, metrics).
        .target(
            name: "SpeakerKit",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")]
        ),
        // Thin command-line front end: parses arguments, runs stages, writes outputs.
        .executableTarget(
            name: "speaker-cli",
            dependencies: ["SpeakerKit"]
        ),
        // Unit tests for pure logic (alignment); no models are loaded.
        .testTarget(
            name: "SpeakerKitTests",
            dependencies: ["SpeakerKit"]
        ),
    ]
)
