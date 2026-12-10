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
        .executable(name: "speaker-eval", targets: ["speaker-eval"]),
        .executable(name: "identity-eval", targets: ["identity-eval"]),
        .executable(name: "live-replay", targets: ["live-replay"]),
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
        // Accuracy evaluation against reference annotations. Kept out of SpeakerKit so an
        // app embedding the pipeline doesn't carry scoring code or dataset parsers.
        .target(
            name: "SpeakerEval",
            dependencies: ["SpeakerKit"]
        ),
        .executableTarget(
            name: "speaker-eval",
            dependencies: ["SpeakerEval", "SpeakerKit"]
        ),
        // Speaker-recognition measurement harnesses (voiceprint accuracy on AMI meetings).
        .executableTarget(
            name: "identity-eval",
            dependencies: ["SpeakerEval", "SpeakerKit"]
        ),
        // Replays a recording through the app's live pass (Mac only), then the careful pass.
        .executableTarget(
            name: "live-replay",
            dependencies: ["SpeakerEval", "SpeakerKit"]
        ),
        // Unit tests for pure logic (alignment); no models are loaded.
        .testTarget(
            name: "SpeakerKitTests",
            dependencies: ["SpeakerKit"]
        ),
        // Unit tests for the scorers (DER); hand-built timelines with known answers.
        .testTarget(
            name: "SpeakerEvalTests",
            dependencies: ["SpeakerEval", "SpeakerKit"]
        ),
    ]
)
