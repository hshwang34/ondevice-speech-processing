# AMI reference data (for accuracy evaluation)

Reference annotations for the 16 AMI test meetings (IS1009a–d, ES2004a–d, TS3003a–d, EN2002a–d), used by `speaker-eval` and `identity-eval`.
The audio itself (`ES2004a.Mix-Headset.wav`) is not stored here; download it into `audio/`.

## Contents and sources

| Path | Source | License |
|---|---|---|
| `manual/words/<meeting>.{A,B,C,D}.words.xml` | AMI Meeting Corpus manual annotations v1.6.2 (word-level transcripts, one file per participant) | CC BY 4.0 |
| `manual/corpusResources/meetings.xml` | same release (channel letter → participant ID) | CC BY 4.0 |
| `manual/LICENCE.txt` | same release (license text, unmodified) | — |
| `<meeting>.rttm`, `<meeting>.uem` (test split, `only_words`) | [pyannote/AMI-diarization-setup](https://github.com/pyannote/AMI-diarization-setup) `only_words` references (fork of [BUTSpeechFIT/AMI-diarization-setup](https://github.com/BUTSpeechFIT/AMI-diarization-setup)), derived from the same v1.6.2 annotations | Apache-2.0 |

The XML files are extracted unmodified from
`https://groups.inf.ed.ac.uk/ami/AMICorpusAnnotations/ami_public_manual_1.6.2.zip`.
The zip itself (22.9 MB, all meetings) is git-ignored; re-download it to add more meetings.

## Attribution

AMI Meeting Corpus, © University of Edinburgh and the AMI Consortium, released under the
[Creative Commons Attribution 4.0 International License](https://creativecommons.org/licenses/by/4.0/).

> J. Carletta et al., "The AMI Meeting Corpus: A Pre-Announcement," Machine Learning for
> Multimodal Interaction (MLMI), Springer, 2006, pp. 28–39.

Diarization references:

> F. Landini, J. Profant, M. Diez, L. Burget, "Bayesian HMM clustering of x-vector sequences (VBx)
> in speaker diarization: theory, implementation and analysis on standard tasks," Computer Speech &
> Language, 2022.
