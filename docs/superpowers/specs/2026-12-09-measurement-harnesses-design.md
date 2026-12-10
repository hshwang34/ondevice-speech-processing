# Measurement harnesses: speech detection and speaker identity

Date: 2026-12-09 · Status: draft for approval (reviewed once)

## Why

The end goal is an iPhone app that, fully on-device, detects speech, works out who spoke
when, recognizes the same person again in later recordings, and stores people and recordings
in a database. Before building that skeleton, we want a way to **measure each piece**, so
every later change gets a number. Diarization (DER) and transcription (WER, cpWER) are
already measured. Two pieces are not: **speech detection** and **recognizing people across
recordings**. This is a learning project: each harness should make clear what it measures
and what it leaves out.

## Goals

1. **Speech detection score**: how much real speech was missed and how much silence or
   noise was called speech, with speaker identity ignored.
2. **Identity harness A, voiceprints only**: how well voiceprints separate the same person
   from other people, using clean clips cut with the human labels.
3. **Identity harness B, full system**: run the real pipeline on one meeting, save its
   speakers, then check whether later meetings link each detected speaker to the right
   saved person (or correctly call them new).
4. Isolate the cost of diarization mistakes: B also runs with the **reference RTTM as its
   "diarizer"** (mode `system --diarizer oracle`). The B-oracle identity error rate minus
   B-real identity error rate is the cost of diarization mistakes, in the same unit. A's
   clip-level numbers explain the B-oracle result. *(Call made after review.)*

## Non-goals (for now)

- Database, iPhone app, live/streaming audio: these come with the skeleton, after the harnesses.
  The end goal is **real-time speaker identification on the iPhone**. Harness B already takes
  any diarizer's segments, so a streaming diarizer can plug in later. A live mode would then
  add one measure: how long after someone starts speaking their correct name appears.
- A standalone speech-detection model. The harness scores whatever speech regions it is
  given; today those come from the diarizer's output, and a dedicated detector plugs in later.
- Updating voiceprints as more meetings arrive (gallery stays fixed after enrollment).
- Choosing the production match threshold. The harness reports how results change with the
  threshold; the product decision comes later.

## Anti-goals (would make this a failure even if it runs)

- **Leakage:** enrolling a person from the same meeting they are tested on.
- **Hidden tuning:** reporting a threshold tuned on the test data as if it were unbiased.
  With only 16 people, any threshold picked here is tuned on the test set; say so in the output.
- Numbers that can't be traced to inputs: every run writes a JSON report next to its outputs,
  like `eval.json` today.

## Constraints

- Swift, in this package; no new dependencies. FluidAudio stays pinned at 0.18.6.
- Mac with 16 GB of RAM shared with other work: one model loaded at a time; runs are sequential.
- Data: the 16 AMI test meetings already downloaded (`audio/*.Mix-Headset.wav`) with their
  RTTM, UEM and word files in `data/ami/`. These are 4 series (IS1009, ES2004, TS3003,
  EN2002) of 4 meetings (a–d) with the same 4 people in each series, so **16 people**.
- Pure scoring logic gets unit tests with hand-built inputs and known answers, as the DER,
  WER and cpWER scorers have.

## Approaches considered (for identity)

- **A. Voiceprints only (oracle segments).** This isolates voiceprint quality but ignores
  diarization errors.
- **B. Full system.** This is realistic, but on its own it can't tell a bad voiceprint from
  bad speaker labels.
- **Picked: A first, then B on top**, the same layering as DER → WER → cpWER. Their
  difference attributes the errors to the right stage.

## Design

### 1. Speech detection score (SpeakerEval, extends `speaker-eval`)

- Reference speech = union of all RTTM segments inside the UEM. Hypothesis speech = union of
  the diarizer's segments.
- Report missed speech, false alarm, and their sum, each as seconds and as % of reference
  speech. Use the same two conventions as DER: strict (no collar), and generous (0.25 s
  collar per side).
- Added as a new section of the existing per-meeting `speaker-eval` report and `eval.json`.
  It reuses the interval helpers in `DER.swift` and `Timeline.swift`.

### 2. Voiceprint extraction (SpeakerKit)

- A small `VoiceprintExtractor` protocol in SpeakerKit (`[Float]` 16 kHz audio → `[Float]`
  voiceprint). The product needs it too, which is why it doesn't live in SpeakerEval.
- First implementation: FluidAudio's `DiarizerManager.extractSpeakerEmbedding(from:)`, which
  gives a 256-d, L2-normalized WeSpeaker embedding. Similarity = cosine.
- The model's window is fixed at 10 s (shorter audio is repeat-padded). The protocol accepts
  any length and hides the chunking: audio longer than 10 s is split into ≤10 s chunks, one
  voiceprint per chunk, then averaged and renormalized. The 30 s enrollment is three averaged
  chunks. *(Call made after review: this replaces the "concatenated clip" option.)*
- A and B both use **this same extractor**, so their difference reflects only the segments
  fed in, not a model change. B does **not** use the diarizer's internal cluster centroids,
  because the end-to-end diarizers (LS-EEND, Sortformer) have none.

### 3. Identity harness A (new executable `identity-eval`, mode `oracle`)

- **Solo speech:** reference segments where exactly one person is talking (overlap removed),
  inside the UEM.
- **Enrollment:** for each of the 16 people, take solo speech from meeting **a** of their series,
  up to **30 s** (configurable), and make one voiceprint. If clips are averaged, renormalize.
- **Test clips:** from meetings **b, c and d**, cut each person's solo speech into
  non-overlapping clips of **3 s** and **10 s**, then make a voiceprint per clip. Results are
  reported separately per length, because short clips are the hard case.
- **Verification:** score every test clip against every enrolled person. Same person =
  target, other person = impostor. Report the **EER** (equal error rate) and the threshold
  where it occurs, plus false-accept and false-reject at a given `--threshold`.
- **Identification, closed set:** the gallery holds all 16; is the top match the right person?
  Report accuracy.
- **Identification, open set (strangers):** for each test clip, remove its true person from
  the gallery. At the threshold, is it correctly rejected as "new"? Report the rejection rate.
  This simulates meeting someone for the first time without needing extra people.
- **Breakdowns:** per person; same-series impostors versus other-series impostors. Other
  series were recorded in different rooms, so those impostors are easier, and the report must
  show that.

### 4. Identity harness B (`identity-eval`, mode `system`, `--diarizer` as in speaker-cli)

- **Per series, meeting a:** run the chosen diarizer. Map each detected speaker to a
  reference person with the existing DER optimal mapping; this simulates the user naming the
  speakers once. From each mapped speaker's solo segments in the diarizer's own output, take
  up to 30 s and make an enrolled voiceprint with the same extractor.
- **Meetings b–d:** run the diarizer. Make each detected speaker's voiceprint the same way and
  match it against the series' enrolled gallery (and, as a harder variant, all 16 people). The
  result is a known person if the best score is at or above the threshold, otherwise "new".
- **Truth per detected speaker:** the reference person it maps to under the DER optimal
  mapping for that meeting. If that person was **never enrolled** (meeting a's diarizer
  merged or missed them), the correct answer is "new". *(Call made after review.)*
- **Main metric, identity error rate:** re-score the meeting's DER with detected speakers
  renamed to their **predicted identities**, with **no optimal remapping**. Speech time
  attributed to the wrong person counts as error. This is "who spoke when, by name", and it
  reuses the DER scorer with a fixed mapping. Labeling rules *(calls made after review)*:
  - Detected speakers predicted as the same person are merged into one label (that person's
    name). This mirrors what the product would show.
  - Each detected speaker predicted "new" keeps its own label, `new-1`, `new-2`, …. The new
    labels may be optimally mapped **only** to reference people who were never enrolled, so a
    correct "new" isn't counted as an error. Known names are never remapped.
  - Report both strict and generous, as DER does.
- **Also report:** per detected speaker, whether it was correct, wrong-person, wrongly called
  "new", or missed (a known person labeled "new").
- **Two phases** *(call made after review)*: phase 1 runs the diarizer and caches its
  segments; phase 2 unloads it and loads the voiceprint model. This keeps one model loaded
  at a time on this 16 GB Mac, including for LS-EEND and Sortformer.
- **Caching:** diarization output can be cached per meeting and diarizer (reuse
  `output/bench/<config>/` when present), so B doesn't re-run models just to try another threshold.

### Outputs

- `identity-eval` writes `identity_eval.json` (all numbers plus settings: clip lengths,
  enrollment seconds, threshold, diarizer) and prints a short table.
- `speaker-eval` gains the speech-detection section in its existing outputs.

- EN2002c has only 3 of its series' 4 people; per-meeting counts must handle that.

## Left to the builder

- File and type names; how the CLI flags are spelled.
- How clips shorter than the embedding model's window are padded or skipped, as long as the
  rule is stated in the report.
- How EER is computed (threshold sweep or sorted scores), as long as it's unit-tested.
- Whether enrollment voiceprints come from averaging several per-clip voiceprints or from one
  concatenated clip. Pick one, state it in the report, and make the other easy to try.
