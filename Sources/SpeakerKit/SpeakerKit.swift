// SpeakerKit: on-device transcription, diarization and speaker-attributed alignment.
//
//   Audio/          — decode + resample to 16 kHz mono
//   Metrics/        — per-stage load / processing time and RTF
//   Transcription/  — Transcriber protocol + Parakeet implementation (step 3)
//   Diarization/    — Diarizer protocol + pyannote offline implementation (step 4)
//   Alignment/      — word-to-speaker alignment, pure logic (step 5)

public enum SpeakerKit {
    public static let version = "0.1.0"
}
