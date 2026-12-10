# Measurement Harnesses Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Measure speech detection and cross-meeting speaker identity on the 16 AMI test meetings.

**Architecture:**
- Pure scoring logic lives in `SpeakerEval`, with unit tests.
- Voiceprint extraction lives in `SpeakerKit`, because the product needs it too.
- A new `identity-eval` executable runs harness A (`oracle`: reference segments) and harness B
  (`system`: diarizer output, in two phases), and writes `identity_eval.json`.
- The speech-detection score is added to the existing `speaker-eval` report.

**Tech Stack:** Swift 6.2, Swift Testing, FluidAudio 0.18.6 (`DiarizerManager` / `DiarizerModels`, WeSpeaker 256-d).

**Spec:** `docs/superpowers/specs/2026-12-09-measurement-harnesses-design.md`

## Global Constraints

- No new dependencies. FluidAudio stays `exact: "0.18.6"`, traits `["Diarizer"]`.
- Build per product: `swift build -c release --product <name>`. A plain `swift build -c release` fails inside FluidAudio's CLI.
- One model loaded at a time. Model runs are sequential (16 GB Mac shared with other sessions).
- **No test suites run while building** (projects rule, 2026-11-23). Each task does a compile check: `swift build --build-tests`. `swift test` runs once, in Task 9.
- Commit locally after each task, with messages ending `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Push only when the user approves.
- Defaults from the spec:
  - enrollment: up to **30 s** of solo speech from meeting **a**;
  - test clips: **3 s** and **10 s**, non-overlapping;
  - meetings **b, c, d** are the test meetings;
  - speech detection uses DER's two conventions: strict (no collar) and generous (0.25 s collar per side).
- Embedding window: **10 s** (160,000 samples). Longer audio is cut into ≤10 s chunks; their voiceprints are averaged and L2-renormalized.
- Series: `IS1009`, `ES2004`, `TS3003`, `EN2002`, each with meetings a–d. Speaker IDs are global across a series. EN2002c has 3 of the 4 people.
- Reports must say:
  - that thresholds and EER were measured on the same 16 people they report on;
  - that other-series impostors were recorded in different rooms.

## Review Focus

1. **A person with too little solo speech in a meeting** (EN2002c's absent person; someone quiet):
   skip them for that meeting, count them in the report as `skipped`, and don't crash.
2. **A detected speaker with no usable solo speech** (everything they said overlaps someone, or
   less than 1 s): no voiceprint. Their prediction is "new", and the report counts them as `noVoiceprint`.
3. **No target scores or no impostor scores** for a breakdown, so EER can't be computed: report
   `nil`/`null`, never NaN.
4. **Segments outside the UEM:** never used for enrollment, test clips, or scoring.
5. **No cached diarization for a meeting/diarizer:** phase 1 runs the diarizer and writes the
   cache. A cache that exists but doesn't decode is an error that names the file.

---

### Task 1: Speech detection score

**Files:**
- Create: `Sources/SpeakerEval/SpeechDetection.swift`
- Modify: `Sources/SpeakerEval/EvalReport.swift` (add `speechDetection: [SpeechDetectionResult]`, plus `summary.speechMissStrict` and `summary.speechFalseAlarmStrict`)
- Modify: `Sources/speaker-eval/main.swift` (new section printed after DER)
- Test: `Tests/SpeakerEvalTests/SpeechDetectionTests.swift`

**Interfaces:**
- Consumes: `DERSettings`, `DER.scoredRegions` / `elementaryIntervals` (internal, same module), `SpeakerSegment`.
- Produces:
  - `public struct SpeechDetectionResult: Sendable, Encodable` with `settings: String`, `referenceSeconds`, `missedSeconds`, `falseAlarmSeconds` (Double), and computed `missRate`, `falseAlarmRate`, `errorRate`. Rates are divided by `referenceSeconds`, or 0 when it is 0.
  - `public enum SpeechDetection { static func score(reference: [SpeakerSegment], hypothesis: [SpeakerSegment], uem: ClosedRange<Double>, settings: DERSettings, name: String = "custom") -> SpeechDetectionResult }`
- Approach: relabel every segment on both sides to one label, `"speech"`, then reuse the DER interval walk. Count only missed and false-alarm time; confusion is impossible with one label. With `skipOverlap` set, regions of reference overlap are removed, as DER does.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func speakerIdentityIsIgnored() {
    // ref: alice 0–4, bob 3–6 (overlap counts once); hyp: one label 0–6 → perfect
    let r = SpeechDetection.score(reference: [seg("alice",0,4), seg("bob",3,6)],
                                  hypothesis: [seg("S1",0,6)], uem: 0...10, settings: .strict)
    #expect(r.referenceSeconds == 6); #expect(r.missedSeconds == 0); #expect(r.falseAlarmSeconds == 0)
}
@Test func missAndFalseAlarm() {
    // ref speech 0–4; hyp speech 2–5 → miss 2, FA 1
    let r = SpeechDetection.score(reference: [seg("a",0,4)], hypothesis: [seg("x",2,5)], uem: 0...10, settings: .strict)
    #expect(r.missedSeconds == 2); #expect(r.falseAlarmSeconds == 1); #expect(abs(r.errorRate - 0.75) < 1e-9)
}
@Test func collarForgivesBoundaries() {
    // ref 1–4, hyp 1.2–3.8: strict misses 0.4; generous (0.25 per side) misses 0
    let ref = [seg("a",1,4)], hyp = [seg("x",1.2,3.8)]
    #expect(abs(SpeechDetection.score(reference: ref, hypothesis: hyp, uem: 0...10, settings: .strict).missedSeconds - 0.4) < 1e-9)
    #expect(SpeechDetection.score(reference: ref, hypothesis: hyp, uem: 0...10, settings: .generous).missedSeconds < 1e-9)
}
@Test func outsideUEMIgnored() {
    let r = SpeechDetection.score(reference: [seg("a",0,4)], hypothesis: [seg("x",8,12)], uem: 0...10, settings: .strict)
    #expect(r.falseAlarmSeconds == 2)
}
```

- [ ] **Step 2: Implement `SpeechDetection.score` as described in Interfaces**
- [ ] **Step 3: Add the report section and EvalReport fields.** Print one row per convention: ref seconds, missed (s and %), false alarm (s and %), total %. Hypothesis = `diarization.segments`.
- [ ] **Step 4: Compile check.** Run `swift build --build-tests`. Expected: build succeeds.
- [ ] **Step 5: Commit:** `Add speech detection score (missed / false-alarm speech, speakers ignored)`

### Task 2: DER with names fixed (identity mapping policy)

**Files:**
- Modify: `Sources/SpeakerEval/DER.swift`
- Test: `Tests/SpeakerEvalTests/DERTests.swift` (add tests)

**Interfaces:**
- Produces:
  - `public enum DERMapping: Sendable { case optimal; case byName(remappable: Set<String>, onto: Set<String>) }`
  - A new trailing parameter on `DER.score(..., mapping: DERMapping = .optimal)`, so existing callers don't change.
- `.byName` behavior:
  - Hypothesis labels that are not in `remappable` map to themselves, even when the reference has no such name; then their time counts as confusion or false alarm.
  - Labels in `remappable` (the `new-k` labels) are optimally mapped, one-to-one, onto reference names in `onto` (people who were never enrolled). Use the existing Hungarian solver on that sub-matrix only.
  - `DERResult.mapping` reports the final mapping.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func byNameDoesNotRemap() {
    // hyp says "bob" where alice spoke → confusion, even though optimal would swap names
    let ref = [seg("alice",0,4), seg("bob",5,9)], hyp = [seg("bob",0,4), seg("alice",5,9)]
    let r = DER.score(reference: ref, hypothesis: hyp, uem: uem, settings: .strict, mapping: .byName(remappable: [], onto: []))
    #expect(r.confusionSeconds == 8)
}
@Test func newLabelsMapOnlyOntoUnenrolled() {
    // carol never enrolled; "new-1" covers carol → correct. "new-2" covers alice (enrolled) → confusion.
    let ref = [seg("alice",0,4), seg("carol",5,9)], hyp = [seg("new-2",0,4), seg("new-1",5,9)]
    let r = DER.score(reference: ref, hypothesis: hyp, uem: uem, settings: .strict,
                      mapping: .byName(remappable: ["new-1","new-2"], onto: ["carol"]))
    #expect(r.confusionSeconds == 4); #expect(r.mapping["new-1"] == "carol")
}
```

- [ ] **Step 2: Implement the `mapping` parameter**
- [ ] **Step 3: Compile check.** Run `swift build --build-tests`. Expected: succeeds.
- [ ] **Step 4: Commit:** `DER: score with fixed speaker names (identity error rate)`

### Task 3: Verification and identification metrics

**Files:**
- Create: `Sources/SpeakerEval/IdentityMetrics.swift`
- Test: `Tests/SpeakerEvalTests/IdentityMetricsTests.swift`

**Interfaces:**
- Produces:
  - `public struct Trial: Sendable { let score: Double; let isTarget: Bool }`
  - `public struct VerificationResult: Sendable, Encodable`:
    - `targets: Int`, `impostors: Int`;
    - `eer: Double?` and `eerThreshold: Double?`, both nil if either class is empty;
    - `threshold: Double`, `falseAcceptRate: Double?`, `falseRejectRate: Double?`.
  - `public enum Verification { static func score(_ trials: [Trial], threshold: Double) -> VerificationResult }`
    - A trial is accepted when `score >= threshold`.
    - EER: sort the unique scores as candidate thresholds. Pick the candidate that minimizes |FAR − FRR|, and report EER = (FAR + FRR) / 2 at that threshold.
  - `public static func cosine(_ a: [Float], _ b: [Float]) -> Double` (in the same file, on `enum Voiceprints`).
  - `public struct IdentificationResult: Sendable, Encodable`:
    - `closedSetTrials: Int`, `closedSetCorrect: Int`, `closedSetAccuracy: Double?`;
    - `openSetTrials: Int`, `openSetRejected: Int`, `openSetRejectionRate: Double?`.
  - `public enum Identification { static func score(clips: [(person: String, voiceprint: [Float])], gallery: [String: [Float]], threshold: Double) -> IdentificationResult }`
    - Closed set: the top cosine over the whole gallery; correct when it is the clip's person.
    - Open set: remove the clip's person from the gallery; the clip is rejected when the top score is `< threshold`.
    - Clips whose person isn't in the gallery count only toward the open set.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func perfectSeparationHasZeroEER() {
    let t = [Trial(score: 0.9, isTarget: true), Trial(score: 0.8, isTarget: true), Trial(score: 0.2, isTarget: false)]
    let r = Verification.score(t, threshold: 0.5)
    #expect(r.eer == 0); #expect(r.falseAcceptRate == 0); #expect(r.falseRejectRate == 0)
}
@Test func knownEER() {
    // targets 0.6,0.4 ; impostors 0.5,0.3 → at threshold 0.5: FRR 0.5, FAR 0.5 → EER 0.5
    let t = [0.6,0.4].map { Trial(score: $0, isTarget: true) } + [0.5,0.3].map { Trial(score: $0, isTarget: false) }
    #expect(Verification.score(t, threshold: 0.5).eer == 0.5)
}
@Test func eerNilWithoutImpostors() {
    #expect(Verification.score([Trial(score: 0.9, isTarget: true)], threshold: 0.5).eer == nil)
}
@Test func identificationClosedAndOpenSet() {
    let g: [String: [Float]] = ["a": [1,0], "b": [0,1]]
    let clips: [(person: String, voiceprint: [Float])] = [("a", [0.9,0.1]), ("b", [0.6,0.8])]
    let r = Identification.score(clips: clips, gallery: g, threshold: 0.7)
    #expect(r.closedSetCorrect == 2)
    // open set: clip a vs {b}: cos≈0.11 → rejected; clip b vs {a}: cos=0.6 → rejected
    #expect(r.openSetRejected == 2)
}
```

- [ ] **Step 2: Implement**
- [ ] **Step 3: Compile check.** Run `swift build --build-tests`. Expected: succeeds.
- [ ] **Step 4: Commit:** `Add voiceprint verification (EER) and identification metrics`

### Task 4: Voiceprint extractor (SpeakerKit)

**Files:**
- Create: `Sources/SpeakerKit/Identity/VoiceprintExtractor.swift` (protocol and chunk-average helper)
- Create: `Sources/SpeakerKit/Identity/WeSpeakerVoiceprintExtractor.swift`
- Test: `Tests/SpeakerKitTests/VoiceprintExtractorTests.swift`

**Interfaces:**
- Produces:
  - `public protocol VoiceprintExtractor: Sendable { var name: String { get }; func prepare() async throws; func voiceprint(_ samples: [Float]) async throws -> [Float] }`
    - `samples` is 16 kHz mono of any length ≥ 1 s. The result is L2-normalized.
  - `public enum Chunking { static func chunks(_ count: Int, window: Int = 160_000) -> [Range<Int>]; static func average(_ vs: [[Float]]) -> [Float] }`
    - Chunks are equal-length pieces, each ≤ `window`. Use `ceil(count / window)` pieces of near-equal size, so there's no tiny remainder.
    - `average` takes the elementwise mean and L2-renormalizes it.
  - `public actor WeSpeakerVoiceprintExtractor: VoiceprintExtractor`
    - `name = "wespeaker-fluidaudio-0.18.6"`.
    - `prepare()` calls `DiarizerModels.downloadIfNeeded()`, then `DiarizerManager().initialize(models:)`.
    - `voiceprint` splits the audio with `Chunking.chunks`, runs `extractSpeakerEmbedding(from:)` on each chunk, then calls `Chunking.average`.
    - Throws `VoiceprintError.tooShort` under 1 s (16,000 samples).

- [ ] **Step 1: Write the failing tests** (pure helpers only, no model)

```swift
@Test func chunksAreNearEqualAndCoverAll() {
    let c = Chunking.chunks(400_000)            // 25 s → 3 chunks of ~133k
    #expect(c.count == 3); #expect(c.first!.lowerBound == 0); #expect(c.last!.upperBound == 400_000)
    #expect(c.allSatisfy { $0.count <= 160_000 })
}
@Test func shortAudioIsOneChunk() { #expect(Chunking.chunks(48_000).count == 1) }
@Test func averageIsUnitLength() {
    let v = Chunking.average([[1,0],[0,1]])
    #expect(abs(sqrt(v.map { $0*$0 }.reduce(0,+)) - 1) < 1e-6)
}
```

- [ ] **Step 2: Implement**
- [ ] **Step 3: Compile check.** Run `swift build --build-tests`. Expected: succeeds.
- [ ] **Step 4: Commit:** `Add VoiceprintExtractor with WeSpeaker implementation`

### Task 5: Solo-speech selection

**Files:**
- Create: `Sources/SpeakerEval/SoloSpeech.swift`
- Test: `Tests/SpeakerEvalTests/SoloSpeechTests.swift`

**Interfaces:**
- Consumes: `Timeline.sweep(_:)`.
- Produces:
  - `public enum SoloSpeech`
  - `static func regions(_ segments: [SpeakerSegment], uem: ClosedRange<Double>) -> [String: [ClosedRange<Double>]]`
    - Per speaker: the time where they are the only active speaker, clipped to the UEM, with adjacent pieces merged.
  - `static func enrollment(_ regions: [ClosedRange<Double>], maxSeconds: Double = 30, minRegion: Double = 1.0) -> [ClosedRange<Double>]`
    - Take regions ≥ `minRegion` in time order, truncating the last one so the total is ≤ `maxSeconds`. Returns `[]` if the total is under `minRegion`.
  - `static func clips(_ regions: [ClosedRange<Double>], length: Double) -> [ClosedRange<Double>]`
    - Non-overlapping clips of exactly `length`, each inside a single region. Remainders are dropped.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func overlapIsRemovedFromSolo() {
    let r = SoloSpeech.regions([seg("a",0,5), seg("b",4,8)], uem: 0...10)
    #expect(r["a"] == [0...4]); #expect(r["b"] == [5...8])
}
@Test func uemClips() { #expect(SoloSpeech.regions([seg("a",0,5)], uem: 2...10)["a"] == [2...5]) }
@Test func enrollmentCapsAt30s() {
    let e = SoloSpeech.enrollment([0...20, 30...50], maxSeconds: 30)
    #expect(e == [0...20, 30...40])
}
@Test func enrollmentSkipsTinyRegions() { #expect(SoloSpeech.enrollment([0...0.5]) == []) }
@Test func clipsDropRemainders() {
    #expect(SoloSpeech.clips([0...7, 10...12], length: 3) == [0...3, 3...6])
}
```

- [ ] **Step 2: Implement**
- [ ] **Step 3: Compile check.** Run `swift build --build-tests`. Expected: succeeds.
- [ ] **Step 4: Commit:** `Add solo-speech selection for enrollment and test clips`

### Task 6: `identity-eval` mode `oracle` (harness A)

**Files:**
- Modify: `Package.swift`: add `.executableTarget(name: "identity-eval", dependencies: ["SpeakerEval", "SpeakerKit"])` and the matching product.
- Create: `Sources/identity-eval/main.swift` (argument parsing and dispatch only)
- Create: `Sources/identity-eval/OracleHarness.swift`
- Create: `Sources/SpeakerEval/IdentityReport.swift` (Encodable report structs and `write(to:)`, same JSON style as `EvalReport`)

**Interfaces:**
- Consumes:
  - Task 3: `Verification`, `Identification`, `Voiceprints.cosine`.
  - Task 4: `VoiceprintExtractor`.
  - Task 5: `SoloSpeech`.
  - Existing: `RTTM.load`, `UEM.load`, `AudioLoader`.
- CLI: `identity-eval oracle [--data data/ami] [--audio audio] [--out output/identity] [--threshold 0.5] [--enroll-seconds 30] [--series IS1009,ES2004,TS3003,EN2002]`
- Behavior:
  1. Load the extractor once.
  2. For each series:
     - Enroll each person from meeting `<series>a`.
     - For each of meetings b–d and each person, cut 3 s and 10 s clips with `SoloSpeech.clips`, and make a voiceprint per clip.
  3. The gallery holds all enrolled people across all series (16). For each clip length:
     - **Verification trials:** clip vs every gallery entry. Tag each impostor trial as same-series or other-series.
     - **Identification:** closed and open set, via `Identification.score`.
- `IdentityReport.Oracle` contains:
  - settings (threshold, enrollSeconds, clipLengths, extractor name, meetings);
  - per clip length: `VerificationResult` for all impostors, same-series only, and other-series only, plus `IdentificationResult`;
  - per-person EER;
  - `skipped: [String]` (`"<meeting>/<person>"` where the person has no clips or no enrollment);
  - `notes: [String]` with the two caveats from Global Constraints.
- Prints a short table: one row per clip length with EER, FAR/FRR at the threshold, closed-set accuracy, and open-set rejection. Writes `output/identity/identity_eval_oracle.json`.

- [ ] **Step 1: Write the code above**
- [ ] **Step 2: Build.** Run `swift build -c release --product identity-eval`. Expected: build complete.
- [ ] **Step 3: Smoke run on one series.**
  - Run `.build/release/identity-eval oracle --series ES2004`.
  - Expected: a table with 3 s and 10 s rows, EER between 0 and 0.5, and the JSON written.
  - Same-series and other-series impostor rows exist, though with one series the other-series rows are null.
- [ ] **Step 4: Commit:** `Add identity-eval oracle mode (harness A: voiceprints on reference segments)`

### Task 7: System identity scoring (pure)

**Files:**
- Create: `Sources/SpeakerEval/IdentitySystem.swift`
- Test: `Tests/SpeakerEvalTests/IdentitySystemTests.swift`

**Interfaces:**
- Consumes: Task 2 `DER.score(..., mapping: .byName)`, Task 3 `Voiceprints.cosine`.
- Produces:
  - `public enum Outcome: String, Encodable { case correct, wrongPerson, wronglyNew, correctlyNew, missedKnown, noVoiceprint }`
    - `missedKnown` means the truth is an enrolled person, but the prediction is "new".
    - `wronglyNew` means the truth is no reference person, but the prediction is a name.
    - If the truth is not enrolled and the prediction is "new", the outcome is `correctlyNew`.
  - `public struct SpeakerDecision: Encodable { let detected: String; let predicted: String?; let bestScore: Double?; let truth: String?; let outcome: Outcome }`
    - `predicted == nil` means "new".
  - `public enum IdentitySystem`:
    - `static func predict(voiceprints: [String: [Float]], gallery: [String: [Float]], threshold: Double) -> [String: (name: String?, score: Double?)]`
      - The prediction is the top gallery name when its score is `>= threshold`, otherwise nil. Speakers missing from `voiceprints` get `(nil, nil)`.
    - `static func relabel(_ segments: [SpeakerSegment], predictions: [String: String?]) -> (segments: [SpeakerSegment], newLabels: Set<String>)`
      - A named speaker gets that name; speakers predicted as the same name merge into one label.
      - Each "new" speaker gets `new-1`, `new-2`, … in order of first appearance.
    - `static func decisions(detected: [String], predictions:, truthMapping: [String: String], enrolled: Set<String>) -> [SpeakerDecision]`
      - `truthMapping` is the DER optimal mapping from detected speaker to reference person for this meeting.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func belowThresholdIsNew() {
    let p = IdentitySystem.predict(voiceprints: ["S1": [1,0]], gallery: ["alice": [0.6,0.8]], threshold: 0.7)
    #expect(p["S1"]!.name == nil)
}
@Test func sameNameMerges() {
    let (s, new) = IdentitySystem.relabel([seg("S1",0,2), seg("S2",3,5), seg("S3",6,8)],
                                          predictions: ["S1": "alice", "S2": "alice", "S3": nil])
    #expect(Set(s.map(\.speaker)) == ["alice", "new-1"]); #expect(new == ["new-1"])
}
@Test func outcomes() {
    let d = IdentitySystem.decisions(detected: ["S1","S2","S3"],
        predictions: ["S1": "alice", "S2": nil, "S3": nil],
        truthMapping: ["S1": "alice", "S2": "bob", "S3": "carol"], enrolled: ["alice","bob"])
    #expect(d.map(\.outcome) == [.correct, .missedKnown, .correctlyNew])
}
```

- [ ] **Step 2: Implement**
- [ ] **Step 3: Compile check.** Run `swift build --build-tests`. Expected: succeeds.
- [ ] **Step 4: Commit:** `Add system identity scoring (predictions, relabeling, outcomes)`

### Task 8: `identity-eval` mode `system` (harness B)

**Files:**
- Create: `Sources/identity-eval/SystemHarness.swift`
- Modify: `Sources/identity-eval/main.swift` (dispatch)
- Modify: `Sources/SpeakerEval/IdentityReport.swift` (add `System`)

**Interfaces:**
- Consumes: Task 7, Task 4, Task 5, `DiarizerFactory.make`, `DER.score`, `RTTM.load`, `UEM.load`.
- CLI: `identity-eval system --diarizer <pyannote|lseend-ami|sortformer|...|oracle> [--threshold 0.5] [--enroll-seconds 30] [--series ...] [--cache output/bench]`
- **Phase 1 (diarize):** for every meeting a–d of the chosen series, get its segments.
  - `--diarizer oracle` uses the reference RTTM and runs no model.
  - Otherwise, read `<cache>/<config>/<meeting>.Mix-Headset/diarization.json` if it exists; the config directory is the diarizer name, and `pyannote` maps to `output/bench/pyannote`.
  - If no cache exists, run the diarizer, write `diarization.json` there, and release the diarizer before phase 2.
- **Phase 2 (voiceprints):** prepare the extractor.
  - For meeting a: compute the DER optimal mapping (strict) between detected speakers and the reference. For each mapped speaker, build `SoloSpeech.enrollment` from the **detected** segments and make its voiceprint. The gallery key is the mapped reference name.
  - For meetings b–d:
    1. Make a voiceprint per detected speaker from its enrollment-style solo speech (same 30 s cap). Under 1 s means no voiceprint.
    2. Run `predict` against the series gallery, then `relabel`.
    3. Score with `DER.score(..., mapping: .byName(remappable: newLabels, onto: referencePeople − enrolled))`, both strict and generous. This is the identity error rate.
    4. `truthMapping` = the DER optimal mapping (strict) of the raw detected segments. Then compute `decisions`.
  - Variant `--gallery all`: match against all series' galleries combined. The default is the series' own gallery.
- `IdentityReport.System` contains:
  - settings (with diarizer);
  - per meeting: identity error rate (strict and generous), plain DER (strict) for comparison, and decisions;
  - pooled totals (summed seconds) and outcome counts.
- Writes `output/identity/identity_eval_system_<diarizer>.json`.

- [ ] **Step 1: Write the code above**
- [ ] **Step 2: Build.** Run `swift build -c release --product identity-eval`. Expected: build complete.
- [ ] **Step 3: Smoke run.**
  - Run `.build/release/identity-eval system --diarizer oracle --series ES2004`.
  - Expected: identity error rate per meeting b–d. Every reference person is enrolled, and the oracle has no labeling mistakes, so most decisions should be `correct`.
- [ ] **Step 4: Commit:** `Add identity-eval system mode (harness B: full pipeline, two phases)`

### Task 9: Gate and first numbers

- [ ] **Step 1:** Run `swift test`. Expected: all tests pass (27 existing plus the new ones).
- [ ] **Step 2:** Re-run `speaker-eval` for one meeting. Expected: the speech-detection section appears and `eval.json` has `speechDetection`.
- [ ] **Step 3:** Run all four series, sequentially:
  - `identity-eval oracle`;
  - `identity-eval system --diarizer oracle`;
  - `identity-eval system --diarizer pyannote`, which uses the benchmark cache.
- [ ] **Step 4:** Report to the user in plain language, in a few sentences:
  - harness A: EER and accuracy at 3 s and 10 s;
  - harness B: identity error rate, oracle vs pyannote, and the gap between them;
  - caveats: 16 people, same-data thresholds.
- [ ] **Step 5:** Commit any fixes. Ask the user before pushing.
