# iPhone 14 Pro microphones: what the hardware and APIs actually give us

Date: 2026-12-09 · Status: desk research only, nothing tested on a device yet

Labels: **VERIFIED** = stated in an Apple doc/WWDC session (link given). **REPORTED** =
forums, mailing lists, third parties. **INFERENCE** = our reasoning. **UNKNOWN** = must be
measured on the phone (each one maps to a test in the diagnostic app).

## Bottom line

Apple's public APIs give apps, from the built-in mics: **mono** (one mic or one beam),
**processed stereo** (iOS 14+), and on newer iPhones **processed first-order ambisonics**
(4 channels, iOS 18/26 capture APIs). No public API gives **raw per-mic channels**. Whether
the processed stereo keeps usable inter-channel *timing* is undocumented, so it is the
first thing to measure.

## 1. Physical microphones

| Fact | Status | Source |
|---|---|---|
| "Bottom microphones" (plural) next to the Lightning port | VERIFIED | [Apple 14 Pro internal view](https://support.apple.com/en-gb/100371) |
| Further mics near the earpiece (front, top) and by the rear camera | REPORTED | third-party guides; consistent with the data-source names below |
| Total count (3? 4?) | UNKNOWN | not confirmed from a primary source; we will not infer channel access from it anyway |

Geometry estimates (INFERENCE; phone 147.5 × 71.5 × 7.85 mm, c = 343 m/s, 48 kHz):

| Pair | Spacing | Max delay | Samples @48 kHz |
|---|---|---|---|
| Bottom ↔ top-front | ~13 cm | ~380 µs | ~18 |
| Bottom ↔ rear camera | ~11–12 cm | ~330 µs | ~16 |
| Top-front ↔ rear | ~1–2 cm | ~30–60 µs | ~1.5–3 |
| Bottom ↔ bottom | ~1–2 cm | ~30–60 µs | ~1.5–3 |

What this means: only the long bottom↔top axis has a delay range big enough for useful
angles (±18 samples ≈ a few degrees per sample near broadside, much coarser near the ends).
One pair of mics gives a **cone** of directions: with the phone flat on a table it can say
"how far toward the top end vs the bottom end", with a mirror ambiguity left/right of that
axis. Short pairs (1–2 cm) can only give a rough hint, and only at high frequencies.

## 2. AVAudioSession data sources and polar patterns

- VERIFIED: a data source is one mic **or a beamformer** ("virtualized microphone"), not
  necessarily a physical mic ([WWDC20 10226](https://developer.apple.com/videos/play/wwdc2020/10226/),
  [QA1799](https://developer.apple.com/library/ios/qa/qa1799/_index.html)).
- VERIFIED: patterns are omni (a single mic), cardioid/subcardioid (mono beams from several
  mics), and `.stereo` (front-facing or back-facing variant).
- REPORTED: omni on "Front" may already combine two mics ([coreaudio-api list, 2020](https://lists.apple.com/archives/coreaudio-api/2020/May/msg00002.html)).
- UNKNOWN: the exact sources/patterns on the 14 Pro. Read `dataSources`,
  `supportedPolarPatterns`, `location`, `orientation` at runtime.

## 3. Stereo capture (iOS 14+)

- VERIFIED: the phone records from all mics and runs a "modeling process" to produce a
  binaural-like stereo image with the forward direction slightly boosted (WWDC20 10226).
  **It is processed audio, not two raw mics.**
- VERIFIED requirements ([Apple sample](https://developer.apple.com/documentation/avfaudio/capturing-stereo-audio-from-built-in-microphones)):
  category `.record`/`.playAndRecord`; built-in mic as preferred input; front or back data
  source with `.stereo` selected; `setPreferredInputOrientation` (portrait, upside-down,
  landscape L/R), not changed mid-recording; check `supportedPolarPatterns` first. Works
  with `AVAudioRecorder` and `AVAudioEngine`.
- VERIFIED: `setPreferredInputNumberOfChannels` fails above `maximumInputNumberOfChannels`;
  read back `inputNumberOfChannels` after activating.
- REPORTED: "dual mono" stereo files caused by AAC/.m4a; WAV fixed it
  ([forum 758619](https://developer.apple.com/forums/thread/758619)). We record PCM only.
- UNKNOWN: whether stereo keeps the true inter-mic delay or synthesizes it.

## 4. More than two channels

- VERIFIED: no documented raw multichannel path from built-in mics via AVAudioSession,
  AVAudioEngine or RemoteIO. Stereo is the documented ceiling there.
- REPORTED: before iOS 14, asking for 2 channels gave two identical copies of one mic
  ([coreaudio-api 2013](https://lists.apple.com/archives/coreaudio-api/2013/Oct/msg00046.html)).
- VERIFIED: `AVCaptureDeviceInput.multichannelAudioMode = .firstOrderAmbisonics` gives
  4-channel FOA (W + X/Y/Z dipoles, ACN/SN3D) via `AVCaptureAudioDataOutput`
  ([WWDC25 251](https://developer.apple.com/videos/play/wwdc2025/251/)). Apple's sample asks
  for iPhone 16 Pro or later.
- INFERENCE: FOA is computed from the mic array, not 4 raw mics. If the 14 Pro allowed it,
  FOA would actually be the best DOA input (azimuth comes straight from X/Y intensity).
- UNKNOWN: whether the 14 Pro supports FOA. Likely not, but cheap to check at runtime.
- Core Audio (RemoteIO/AUHAL) sits under AVAudioSession on iOS and is bound by the same
  session routing; no extra mic channels are documented there.

## 5. Turning off processing

- VERIFIED: `.measurement` mode "minimizes system-supplied signal processing" and disables
  some dynamics processing; it does not list AGC/noise suppression/beamforming individually.
  It **uses the primary mic** on multi-mic devices, so it may not combine with stereo
  ([doc](https://developer.apple.com/documentation/avfaudio/avaudiosession/mode-swift.struct/measurement)).
- VERIFIED: Voice Processing I/O (`.voiceChat`, `setVoiceProcessingEnabled`) adds echo
  cancellation, noise suppression and AGC; AGC and bypass have properties
  ([Voice I/O](https://developer.apple.com/documentation/audiotoolbox/audio-unit-voice-i-o)).
  REPORTED: toggling them can fail (-10879) and the gain drop stays. We avoid VPIO except as a
  contrast condition.
- VERIFIED: Voice Isolation / Wide Spectrum (`AVCaptureDevice.preferredMicrophoneMode`) is
  read-only and set by the user in Control Center. The app can only record which one was active.

## 6. Prior work

- No iPhone TDOA/DOA paper or repo found. Android two-mic phones: GCC-PHAT works but mics
  have mismatched responses ([arXiv 2508.16908](https://arxiv.org/html/2508.16908v1),
  [UCT thesis](https://open.uct.ac.za/handle/11427/24295)).
- [SpeechCompass](https://arxiv.org/pdf/2502.08848) argues phone mic placement is poor for
  localization (occlusion, table reflections) and used a 4-mic case instead.
- FluidAudio is mono only (16 kHz for diarization). Spatial features would be our own code.

## Questions the device must answer

1. Which sources/patterns/orientations does the 14 Pro list, and what channel counts/sample
   rates actually come back?
2. Are the two stereo channels different signals, or duplicated mono?
3. Does the stereo inter-channel delay follow the source angle the way geometry predicts
   (up to ~±18 samples), stay near zero, or carry only level differences?
4. Is the delay stable across repeats, distances and rooms?
5. Does `.measurement` + stereo still give two distinct channels?
6. Is FOA capture available on the 14 Pro?
