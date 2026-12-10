# Pilot: does the iPhone 14 Pro's stereo carry direction? (Camera-app clap tests)

Date: 2026-12-09 · Status: pilot only, study **paused** · Background: `2026-12-09-iphone-mic-research.md`

## Why

Before building the diagnostic app in `../superpowers/specs/2026-12-09-spatial-feasibility-design.md`,
a 2-minute check: record claps around a phone lying flat on a table with the Camera app
(which records stereo sound) and see whether the two channels behave like two real mics.

## Setup

- iPhone 14 Pro, flat and screen-up (the video is black: rear camera against the table).
- Camera app video, AAC stereo, 48 kHz. Audio pulled out with ffmpeg as float WAV.
- Analysis: `pilot/clap_analyze.py` (finds claps; per clap: GCC-PHAT and cross-correlation
  lag, level difference overall and per band, channel correlation) and `pilot/clap_onsets.py`
  (per-channel onset time and 2 ms direct-sound correlation).
  Run with `uv run --no-project --with numpy --with scipy python -I <script> <wav> [times]`.
- Clap positions were **not recorded** for either clip, so direction accuracy could not be checked.

For reference: real mics ~13 cm apart (bottom ↔ top) can differ by at most ~18 samples
at 48 kHz, and two real mics should see nearly the same clap waveform (correlation near 1
once aligned), with the same delay each time from the same spot.

## Clip 1: portrait, 4 positions × double clap (IMG_9135, 13 s)

| Pair (time) | Delay, clap 1 / clap 2 (onset, samples) | Overall level diff L−R |
|---|---|---|
| 1 (1.8 s) | +5 / −5 | +1.0 dB |
| 2 (4.7 s) | −12 / +11 | −1.4 dB |
| 3 (8.0 s) | −21 / +18 | −1.7 dB |
| 4 (11.0 s) | +19 / −17 | −2.7 dB |

- Channels are **different** (correlation 0.0–0.6): not duplicated mono.
- Timing **flips sign** between two claps from the same spot. Real mics would repeat.
- Direct-sound correlation only ~0.5–0.7, sometimes with one channel inverted.
- Level differences are consistent within a pair but small (+1 to −3 dB).
- The stop-button tap at the end (sound through the phone body) gave correlation 0.96 at
  lag 0, so the channels *can* match closely; the low clap correlation is not a pipeline bug.

## Clip 2: landscape, 2 claps (IMG_9136, 13 s)

| Clap | Onset delay (samples) | Overall level diff L−R | Per band 0.3–1k / 1–3k / 3–8k / 8–16k |
|---|---|---|---|
| 3.4 s | +112 | +5.8 dB | +3.7 / +6.1 / +7.1 / +1.4 |
| 9.2 s | +15 | +2.2 dB | −0.3 / +2.8 / +3.7 / +1.8 |

- Left channel louder both times; +6 dB is clearly larger than anything in portrait.
- A 112-sample (2.3 ms) onset gap is physically impossible for mics 13 cm apart; it must be
  processing.
- The overall GCC-PHAT lag sat at ~+4 samples for both claps *and* the end tap, which looks
  like a fixed offset, not direction.

## What this suggests (weak evidence)

1. **Timing cues: not usable as-is.** The delay between channels does not repeat and can
   exceed physics. This fits Apple's "modeled" stereo rather than two raw mics, so classic
   TDOA / GCC-PHAT direction finding on this output looks unlikely to work.
2. **Level cues: maybe a coarse left/right signal**, stronger in landscape (where the stereo
   axis runs along the long mic spacing) than in portrait.
3. Nothing here supports continuous DOA, separating simultaneous speakers, or custom beamforming.

## Caveats

- Camera app, not our own capture: AAC compression and the Camera's own processing may
  differ from `AVAudioSession` `.stereo` with PCM output.
- Clap positions unknown; 10 clap events in total; one room; claps, not speech.

## If resumed

The cheapest decisive next step: landscape, phone flat, claps or a speaker at known
positions (3 repeats each, positions logged), checking whether **level difference** separates
left from right reliably. Only if it does, build the diagnostic app (C1 in the design spec)
to repeat with uncompressed `.stereo` and `.measurement` captures.
