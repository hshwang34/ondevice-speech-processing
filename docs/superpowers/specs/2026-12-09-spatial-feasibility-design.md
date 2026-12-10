# Spatial feasibility study: diagnostic app, analysis, experiment

Date: 2026-12-09 · Status: paused after pilot (see `docs/spatial/2026-12-09-pilot-clap-tests.md`) · Research: `docs/spatial/2026-12-09-iphone-mic-research.md`

## Why

We want to know whether an iPhone 14 Pro lying still on a table can tell *where* a voice
comes from, well enough to help diarization ("same voice, same place → probably same
person"). The research says Apple gives only processed audio (mono, processed stereo, maybe
FOA), so the question is empirical: **does the processed stereo still carry direction?**
Nothing here touches the existing pipeline.

## Non-goals

- Integration with SpeakerKit / the FluidAudio pipeline (only a sketch at the end).
- Private APIs, external mic arrays, a polished UI.
- Real-time DOA on device. Analysis runs offline on exported WAVs first.

## Components (built one at a time, each reviewed)

### C1. MicLab, the diagnostic iOS app (`ios/MicLab/`)

A small SwiftUI app, separate from the Swift package.

1. **Inventory screen**: dumps everything the session reports: inputs, data sources
   (name, location, orientation), supported polar patterns, max input channels, sample rate,
   IO buffer duration, active microphone mode (Voice Isolation etc.), and whether the
   capture device supports FOA. Saved as JSON.
2. **Config picker**: category × mode × data source × polar pattern × input orientation ×
   requested channels × sample rate. After applying, it shows what was actually negotiated
   (the "asked vs got" diff is the main output).
3. **Recorder**: `AVAudioEngine` input tap writing **Float32 PCM WAV** at the native rate,
   no conversion. Live per-channel waveform and level meters, plus a live L/R correlation
   and lag readout as a sanity check.
4. **Export**: each take is a folder `take-<timestamp>/` with `audio.wav` and `meta.json`
   (requested config, negotiated config, device/iOS, orientation, user-entered angle,
   distance, room, notes). Shared through the Files app / AirDrop.
5. **Optional FOA path** (only if the inventory says it is supported): `AVCaptureSession`
   with `multichannelAudioMode = .firstOrderAmbisonics`, written the same way.
6. **Test signal player**: a second phone or a laptop plays the stimuli (below); MicLab can
   also play a sync chirp so takes are easy to line up.

Configurations to compare (each a preset in the app):

| ID | Setup | What it tells us |
|---|---|---|
| M-bottom / M-front / M-back | omni, mono, one data source each | per-source baseline, mic response |
| S-front-{orientation} | `.stereo`, front source, each of 4 orientations | does stereo carry direction; does orientation rotate it |
| S-back-{orientation} | same with back source | front vs back variant |
| S-measure | stereo + `.measurement` | can we get stereo with less processing |
| S-2ch-omni | ask for 2 channels without `.stereo` | duplicated-mono check |
| V-voicechat | `.voiceChat` | contrast: heavy processing |
| FOA | ambisonics capture, if supported | best-case DOA input |

Build/verification: compile check only (`xcodebuild build`). The app needs the physical
phone; you install and run it.

### C2. Analysis toolkit (offline)

Reads a take folder, writes `analysis.json` plus plots. Per take, per sliding window:

- **Channel identity tests**: sample-exact difference, correlation at lag 0, coherence vs
  frequency. Duplicated mono shows difference ≈ 0 and coherence ≈ 1 at every frequency.
- **Cross-correlation** and **GCC-PHAT** lag (sub-sample by parabolic fit), with peak
  sharpness as a confidence value.
- **ILD**: level difference per frequency band (low bands carry little level difference on
  a phone-sized body; high bands carry more).
- **Inter-channel phase difference** vs frequency. Real time delay shows up as a straight
  line through zero, slope = delay. Synthesized stereo usually does not.
- **DOA estimate** from lag, only where the lag follows geometry: θ = arcsin(τ·c / d), with
  d fitted from the data, not assumed.
- **Across-take summaries**: lag/ILD vs true angle (curve + spread), repeatability, and a
  left/right classification accuracy per distance and room.

Verdict rule per configuration:
- **duplicated mono**: channels equal or coherence ≈ 1 with lag 0 everywhere;
- **processed stereo, level-only**: ILD varies with angle but lag stays ≈ 0 or random;
- **time cues present**: GCC-PHAT lag changes monotonically with angle, inside ±~18
  samples, repeatable within a few samples.

Tested on synthetic signals (known delays/gains, duplicated mono, noise) before any
real data.

### C3. Experiment protocol (`docs/spatial/experiment-protocol.md`)

- Phone flat, screen up, centered on a printed polar grid (every 30°, 0°–330°). 0° = the
  phone's top edge. Distances 0.5, 1, 2 m. Source height ≈ seated mouth height.
- Source: a small speaker (laptop or second phone) playing (a) a log chirp, (b) white-noise
  bursts, (c) a short recorded speech clip. Same volume every time (check with a meter app).
- Each config × angle × distance: 3 repeats of ~10 s. Full grid = long, so a **core run**
  first: S-front-portrait and M-bottom, 12 angles × 1 m × 3 repeats in one quiet room (~45 min).
- Then widen: other orientations/configs at 4 angles (0/90/180/270), 3 distances, 2 rooms
  (quiet small room, larger reverberant room).
- Two-source test: two speakers at e.g. 90° and 270° talking at the same time.
- Notes per take: room, phone case on/off, anything in the way.

### C4. Feasibility report (`docs/spatial/feasibility.md`)

Written from the data. For each capability (left/right, continuous DOA, two simultaneous
speakers, software beamforming, spatially assisted diarization) it gives numbers: angle
error and spread, left/right accuracy by distance/room, minimum separable angle, how
results degrade with reverb, and what is not possible and why (e.g. one usable axis →
mirror ambiguity; no raw channels → no custom beamforming beyond what Apple provides).

### C5. Integration sketch (only if C4 is positive)

Per diarized segment, compute a direction feature (lag/ILD histogram + confidence). Use it
as a **soft prior** next to embedding similarity: e.g. a combined score
`s = s_embed + w · conf · s_dir`, with `w` tuned on our AMI-style harness, and used only to
(a) break ties between similar voices and (b) flag speaker changes inside a segment.
Never overrides a confident voice match; ignored when the phone moves or confidence is low.

## Decisions for you

1. **App project setup**: (a) XcodeGen spec (`project.yml`, installed already), reproducible
   and diff-friendly; (b) hand-made Xcode project; (c) Swift Playgrounds `.swiftpm` app.
   Recommend **(a)**.
2. **Analysis language**: (a) Python + numpy/scipy/matplotlib in a venv, fastest to iterate
   and plot (needs a venv; numpy isn't installed); (b) Swift in a new `SpatialKit` target,
   reusable on device later but slower to explore. Recommend **(a)** now, port the winning
   bits to Swift only if feasibility passes.
3. **Build order**: C1 → C2 → C3 → (you record) → C4 → C5.
