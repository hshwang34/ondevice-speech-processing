// SpeakerKit: on-device transcription, diarization and speaker-attributed alignment.
//
// Placeholder for step 1 (scaffold). Components are added one per step:
//   Audio/          — decode + resample to 16 kHz mono (step 2)
//   Transcription/  — Transcriber protocol + Parakeet implementation (step 3)
//   Diarization/    — Diarizer protocol + pyannote offline implementation (step 4)
//   Alignment/      — word-to-speaker alignment, pure logic (step 5)
//   Metrics/        — per-stage load / inference time and RTF (steps 2–6)
import FluidAudio

public enum SpeakerKit {
    public static let version = "0.1.0"
}
