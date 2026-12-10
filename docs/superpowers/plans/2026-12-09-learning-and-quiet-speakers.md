# Keep Learning + Quiet Speakers Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:subagent-driven-development. Steps use `- [ ]`.

**Goal:** Harness B learns new people after each meeting, and pyannote can take a speaker-count hint. Compare 4 setups.

**Architecture:**
- Pure gallery-growth logic goes in `SpeakerEval/IdentitySystem.swift`, with tests.
- `SystemHarness` wires it in behind `--learn`.
- The count hint flows `DiarizerFactory` → `PyannoteOfflineDiarizer` config. It is exposed in `speaker-cli` and `identity-eval`.

**Tech Stack:** Swift 6.2, Swift Testing, FluidAudio 0.18.6.

**Spec:** `docs/superpowers/specs/2026-12-09-learning-and-quiet-speakers-design.md`

## Global Constraints

- Same as the previous plan: no new dependencies; build per product with `--scratch-path /private/tmp/claude-501/s/427391948987/scratchpad/build`; compile-check only while building; `swift test` once at the end; one model at a time; commit messages end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- Minimum solo speech to learn a new person: **10 s**.
- Cache dir for hinted runs: `<diarizer>-known-count`.
- Existing behavior is unchanged without `--learn` and `--speakers`.

## Review Focus

1. A "new" speaker mapping to a person already enrolled must not be added (no duplicate gallery entries); it is counted.
2. A person learned after meeting b must not affect scoring of meeting b itself, only c and d.
3. `--speakers reference` with the oracle diarizer: reject it with a usage error.
4. An unknown `--speakers` value (not `reference` and not a positive integer): usage error.

---

### Task 1: Gallery growth logic (pure)

**Files:**
- Modify: `Sources/SpeakerEval/IdentitySystem.swift`
- Test: `Tests/SpeakerEvalTests/IdentitySystemTests.swift`

**Interfaces:**
- Produces:
  - `public struct LearnedPerson: Sendable, Encodable { let person: String; let detected: String; let soloSeconds: Double }`
  - `public static func learn(decisions: [SpeakerDecision], soloSeconds: [String: Double], voiceprints: [String: [Float]], gallery: [String: [Float]], minSoloSeconds: Double = 10) -> (added: [String: [Float]], learned: [LearnedPerson], skippedUnmapped: Int, skippedAlreadyKnown: Int)`
- Rule:
  - Only decisions whose prediction is "new" (`predicted == nil`, outcome is not `noVoiceprint`) are considered.
  - Skip when `truth == nil`, counted in `skippedUnmapped`.
  - Skip when the truth is already in the gallery, counted in `skippedAlreadyKnown`.
  - Skip when `soloSeconds < minSoloSeconds` or there is no voiceprint.
  - Otherwise add `gallery[truth] = voiceprint`.
  - If two detected speakers map to the same new truth, keep the one with more solo seconds.

- [ ] **Step 1: Tests.**
  - Learns an unenrolled person with 12 s of solo speech.
  - Skips at 9 s.
  - Skips a person who is already known (counted).
  - Skips an unmapped speaker (counted).
  - With two speakers mapping to the same person, the one with more solo seconds wins.
- [ ] **Step 2: Implement.**
- [ ] **Step 3: Compile-check.**
- [ ] **Step 4: Commit:** `Add gallery growth (learn new people after a meeting)`

### Task 2: Speaker-count hint

**Files:**
- Modify: `Sources/SpeakerKit/Diarization/DiarizerFactory.swift`: add `numSpeakers: Int? = nil`, applied to the pyannote config as `config.clustering.numSpeakers`. Ignored by the other diarizers, with a doc note.
- Modify: `Sources/speaker-cli/main.swift`: add `--speakers N`.

- [ ] **Step 1: Implement.**
- [ ] **Step 2: Compile-check the `speaker-cli` product.**
- [ ] **Step 3: Commit:** `Diarizer speaker-count hint (pyannote numSpeakers)`

### Task 3: Harness B: `--learn` and `--speakers reference`

**Files:**
- Modify: `Sources/identity-eval/SystemHarness.swift`, `Sources/identity-eval/main.swift` (allow-list), `Sources/SpeakerEval/IdentityReport.swift`

**Behavior:**
- **`--learn`:**
  - After scoring each meeting b–d (and after meeting a's enrollment), call `IdentitySystem.learn` and merge `added` into the series gallery. It is used from the **next** meeting on.
  - For meeting a with `--learn`, enrollment stays as is.
  - Report per series:
    - `learned` (person and meeting);
    - `namedAfter: [person: meeting]` (a for enrolled people);
    - `everyoneNamedBy: meeting?` (nil if someone is never named);
    - `neverNamed: [person]`;
    - the skip counts.
  - The pooled line prints people named after a/b/c and those never named.
- **`--speakers reference` (or `--speakers N`):**
  - Passes the meeting's RTTM speaker count, or N, to `DiarizerFactory.make`.
  - The cache dir becomes `<diarizer>-known-count`, or `<diarizer>-n<N>` for a fixed N.
  - Error when combined with `--diarizer oracle`.
- **Output filename:** add `_learn` and `_kc` / `_n<N>` suffixes when the flags are set, so runs don't overwrite each other.
- Solo seconds for each detected speaker come from `SoloSpeech.regions` on that meeting's detected segments, summed.

- [ ] **Step 1: Implement.**
- [ ] **Step 2: Build the `identity-eval` product.**
- [ ] **Step 3: Smoke run:** `identity-eval system --diarizer pyannote --series TS3003 --learn`. Expected: the 2 people missed in TS3003a are learned after TS3003b, and `everyoneNamedBy` is TS3003b.
- [ ] **Step 4: Commit:** `identity-eval: keep learning new people (--learn) and speaker-count hint (--speakers)`

### Task 4: Gate and comparison (controller)

- [ ] Run `swift test`.
- [ ] Run all 4 series × 4 setups:
  - pyannote;
  - pyannote + learn;
  - lseend-ami + learn;
  - pyannote + `--speakers reference` + learn.
- [ ] Report in plain language.
