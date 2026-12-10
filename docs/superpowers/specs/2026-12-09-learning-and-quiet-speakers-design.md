# Keep learning new people + catch quiet speakers

Date: 2026-12-09 · Status: approved in chat (user: "1 and 2", then "yes go ahead")

## Why
In harness B, names are learned only from meeting a. In TS3003a two people spoke for only
40 s and 27 s, so pyannote folded them into other speakers. They never got a name, although
later meetings correctly called them "new". The product must keep learning people over time,
and should miss quiet people less often.

## What
1. **Keep learning (harness B, `--learn`).** Process meetings a→d in order. After each meeting,
   take every detected speaker predicted "new" that has ≥ **10 s** of solo speech and maps (by
   strict DER optimal mapping) to a reference person not yet in the gallery. Add that person's
   voiceprint (from this meeting, built the same way as enrollment) under their reference name.
   This simulates the user naming the new person right after the meeting. Speakers predicted
   "new" that map to no one, or to someone already enrolled, are not added; count them.
   - New metric: for each person, the first meeting (a–d) after which they have a name; per
     series, "everyone named by meeting X"; count of people never named.
2. **Speaker-count hint (pyannote).** `DiarizerFactory.make(..., numSpeakers:)` sets
   `OfflineDiarizerConfig.clustering.numSpeakers`. `speaker-cli --speakers N`. In harness B,
   `--speakers reference` passes each meeting's true speaker count from its RTTM. The cache
   directory becomes `<diarizer>-known-count`.
3. **Compare 4 setups** on all 4 series: today's (pyannote); pyannote + learn; LS-EEND (AMI) +
   learn (benchmark cache); pyannote + count hint + learn.

## Not now
Updating voiceprints of people already known; naming after several meetings; unnamed
"unknown-k" people that are tracked but never named.

## Approaches
The alternative to (1) was enrolling from several meetings at once. It was rejected because
names arrive later and it doesn't match how the app is used. (2) tries both a different model
and a hint, so the comparison shows which helps.
