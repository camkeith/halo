# Gap: real-audio dictation and meeting quality on the M4 Max

Status: measured 2026-11-30 (22:58 to about 00:40 PST) on the Halo dev machine. This report closes, as far as a
machine with no human speaker attached can, the gap that report 09 left open: 09 measured only LibriSpeech read speech
and one synthetic 10-minute concatenation. Every number below is tagged:

- **(M)** measured on this Mac with the scripts in [Reproduce](#reproduce),
- **(S)** a simulation run on this Mac, labelled as such (codec or echo simulation, never a real headset or room),
- **(V)** a vendor or third-party claim, with a link.

Confidence tags: **[H]** high, **[M]** medium, **[L]** low.

## TL;DR

1. **Parakeet Ultra is the only safe FluidAudio dictation model on real spontaneous speech. Do not ship v3 as the
   "conservative fallback".** On 266 real earnings-call clips (spontaneous, accented, telephone-band, full of names),
   Ultra had 14.1 % WER and **0** clips that lost more than half their words. FluidAudio's v3 Core ML build had 19.7 %
   WER and **12 of 266 (4.5 %) truncated or empty outputs**; v2 had 16.3 % and 4 truncations. The same v3 weights in
   bf16 (parakeet-mlx) truncated 3, so the 6-bit Core ML v3 encoder makes a real model weakness about 4x worse
   (M, [H]). This reverses 09's "v3 as fallback" advice.
2. **CTC keyword boosting is the single biggest dictation win and it is cheap, but with default settings it
   over-fires.** With a realistic per-call dictionary of about 25 names (distractors included), Ultra's recall of the
   names actually spoken went from **48.6 % to 82.2 %** and WER from 14.07 % to 12.34 % (paired difference 1.72 points,
   CI 1.37 to 2.08), for about 20 ms of extra compute per 15 s clip; but 17 % of replacements were wrong.
   On ordinary meeting speech, an unrelated 50-term developer dictionary wrongly changed **7 % of utterances** ("code"
   to "Xcode", "gotta" to "Okta", "shall" to "Halo"). Setting `cbw 1, minSimilarity 0.6` kept recall at 74 % and cut
   wrong changes to 1.4 % (M, [H]). FluidAudio's headline "99.3 % dictionary recall" is not a transcript metric: its
   benchmark uses an oracle per-clip vocabulary and credits acoustic detections that never reach the text
   (source-verified, [H]). The spotter's vocabulary is ASCII-only, so non-English spellings cannot be boosted.
3. **Apple has no usable custom-vocabulary path.** `AnalysisContext.contextualStrings` changed **nothing** on
   `SpeechTranscriber` (byte-identical output on 266 clips). It does work on `DictationTranscriber` (name recall 28 % to
   40 %), but that module's WER is 28 % and it takes 1.3 s per 15 s clip. SpeechTranscriber itself was 3.7 to 3.9 points
   worse than Ultra on spontaneous speech, and 4.8 points worse on meetings (M, [H]).
4. **Bluetooth: the codec is not the problem.** Simulated AAC-ELD at 24 kHz, mSBC and 8 kHz narrowband changed Ultra's
   WER by at most 0.15 points, and no codec effect was significant for any engine, on both telephone-band and wideband
   spontaneous speech (S).
   What remains is capture: Wispr's own docs say AirPods "may start slowly and produce more dictation errors" and
   recommend the built-in mic (V), and on macOS there is no public API for AirPods "high quality recording" (the iOS 26
   option is `API_UNAVAILABLE(macos)` in the SDK, [H]). Real AirPods and built-in-mic recordings could not be made here
   (no human speaker; AirPods not connected); section G has a 30-minute protocol.
5. **Meetings: FluidAudio's batch multi-window path is the most accurate long-form path tested, not the weak link.**
   On four real AMI meetings (93 min, 15k words), batch Ultra (15 s windows, 2 s overlap, library defaults) was best.
   Paired differences against it: the same Ultra weights in parakeet-mlx with 30 s windows +0.9 points and with 120 s
   windows +2.1; Silero-VAD segmentation into single windows +1.3; sliding-window streaming a tie at 11 s chunks and
   +0.6 at 5 s; mel-context on +0.4; v3 +1.4; v2 +2.2; Apple SpeechTranscriber +4.8; and the true streaming models
   Nemotron 560 ms +4.8, Parakeet Unified 2080 ms +5.3 and 320 ms +7.2, almost all deleted words. The "loses accuracy
   above 15 s" finding from 09's verification is real on LibriSpeech, but no alternative tested here does better on
   meetings (M, [H] for the ranking).
6. **Diarization on the remote track: FluidAudio's offline pyannote community-1 pipeline was best** (DER 20.8 %
   lenient, 33.2 % strict, over three meetings' Them tracks), ahead of LS-EEND (29.7 / 38.1 %, mostly speaker
   confusion) and Sortformer v2.1 (35 to 37 / 43 to 44 %, it misses about a quarter of the speech). On the four-speaker
   mixed track the offline pipeline reproduced the vendor's numbers (11.9 % vs 12.0 % lenient, same four meetings) and
   LS-EEND matched it. LS-EEND's code is MIT since 2025-12-12, but the licence of its Google-Drive-hosted weights is
   unconfirmed upstream; Sortformer v2.1 is NVIDIA Open Model License while v2 is CC-BY-4.0 (M, [M]).
7. **Echo: without cancellation the Me track is unusable on speakers, and both candidate cancellers fix the leak,
   but which one keeps your words depends on the echo path.** In a simulated speaker echo on three AMI meetings, the
   Me transcript grew to 1.75 to 1.92 times its true length with remote words, even with the echo 10 dB below the
   user's voice. WebRTC AEC3 (BSD-3, via LiveKit's APM) and LocalVQE (Apache-2.0, beta) both brought leaked words back to
   about 1 %. On AEC-Challenge clips (which LocalVQE was fine-tuned on) LocalVQE kept far more near-end speech in
   double-talk (90 % vs 71 % recall); on the AMI simulation AEC3 did (Me-track WER 9.5 to 12.0 % vs 13.4 to 15.5 %, clean
   7.8 %). Apple VPIO and the 8 dB ducking could **not** be measured: the Mac's output was muted at volume 0 and this
   run did not unmute it. Whether VPIO in Halo's process cancels audio that Zoom plays is still the decisive unknown.

## Contents

- [Test conditions](#test-conditions)
- [A. Dictation on real spontaneous speech](#a-dictation-on-real-spontaneous-speech)
- [B. Long-form meeting accuracy](#b-long-form-meeting-accuracy)
- [C. Diarization on the remote track](#c-diarization-on-the-remote-track)
- [D. Echo bleed and echo cancellation](#d-echo-bleed-and-echo-cancellation)
- [E. What this changes in earlier reports (conflicts resolved)](#e-what-this-changes-in-earlier-reports)
- [F. Recommendations for Halo](#f-recommendations-for-halo)
- [G. What is still unmeasured, and the 30-minute protocol to measure it](#g-still-unmeasured)
- [H. Proposed CLAUDE.md and README lines](#h-proposed-claudemd-and-readme-lines)
- [Reproduce](#reproduce)
- [Sources](#sources)

## Test conditions

| Item | Value |
|---|---|
| Machine | MacBook Pro, Apple M4 Max, 48 GB, macOS 26.1 (25B78), Xcode 26.0.1 / Swift 6.2, on AC power |
| Load | **Not a quiet machine.** Several of this report's jobs ran concurrently (ASR on the Neural Engine, diarization, parakeet-mlx on the GPU, Apple's speech service), and other agents were active; load average 13 to 18. Accuracy should not depend on load (but see the v3 run-to-run note in A1); **every latency and RTFx number below is a loaded-machine number** and is only useful for relative ordering. |
| FluidAudio | v0.18.5 (tag, commit 84f3724, 2026-11-28), CLI built in release mode, plus a small harness (`gapbench`) that calls the public API |
| Models | Parakeet TDT v2, v3 (6-bit palettized encoder), Ultra (int8 encoder), Parakeet Unified EN (streaming tiers), Nemotron Speech Streaming EN 0.6B (560 ms), parakeet-ctc-110m (boosting), Silero VAD, pyannote community-1 offline diarizer, Sortformer v2.1, LS-EEND (AMI variant), LocalVQE v1.3. Reference implementation: parakeet-mlx 0.8.0 with bf16 Ultra and v3 weights on the GPU. Apple `SpeechTranscriber` and `DictationTranscriber` from macOS 26.1. |
| Scoring | jiwer 4.0.0 with Whisper's `EnglishTextNormalizer` (Open ASR Leaderboard convention); bootstrap 95 % CIs over clips (dictation) or 50-reference-word blocks (long-form); paired bootstraps for model-vs-model claims. DER with pyannote.metrics 3.2.1. |
| Model caches | All FluidAudio downloads were redirected into the scratch directory with `CFFIXED_USER_HOME` (nothing written to `~/Library/Application Support`). |

### Data

| Set | What it is | Size | Licence | Why |
|---|---|---|---|---|
| Earnings-22 contextual (argmaxinc/contextual-earnings22) | Real earnings calls, 15 s chunks, each with the entity names spoken in it (`dictionary`) and the whole call's entity list (`keywords`, about 25 names) | 266 clips (up to 6 per call, 54 calls), 66.5 min, 461 (clip, spoken name) pairs | Same as Earnings-22 (Rev, CC-BY-SA-4.0) | Spontaneous speech, accents, proper nouns: the hard part of dictation. **81 % of clips have less than 0.1 % of their energy above 4 kHz**, i.e. they are telephone-band. |
| AMI utterances | 3 to 14.5 s transcriber segments cut from each participant's individual headset mic in ES2004a, IS1009a, EN2002a | 356 utterances, 42.8 min, 7,082 words after normalization | AMI, CC-BY-4.0 | Wideband spontaneous speech at dictation length; used for the Bluetooth codec simulation and dictionary over-firing |
| AMI meetings, Mix-Headset | Sum of all headsets for ES2004a, IS1009a, TS3003a, EN2002a (the "ami-sdm" files FluidAudio benchmarks with) | 93 min, 14,990 reference words | CC-BY-4.0 | Long-form, overlapping conversational speech |
| AMI two-track | Per meeting: "Me" = the PM's headset (most talkative speaker in EN2002a), "Them" = sum of the other three headsets. Each headset is hard-gated to its speaker's own word times (+/- 0.3 s, 50 ms ramps; zero outside, plus a -65 dBFS white-noise floor), to remove in-room crosstalk that a real remote call would not have; raw (ungated) versions kept too | 3 meetings, 67 min per track | CC-BY-4.0 | Simulates Halo's mic track and process-tap track |
| AEC-Challenge synthetic mini (FluidInference mirror of the first 200 Microsoft AEC-Challenge synthetic examples) | Mic (near-end speech + echo, often noise), loopback reference, clean near-end; SER -10 to +10 dB | 200 clips, 10 s | Mixed (LibriVox PD, CC-BY, CC0) | Echo cancellation with known ground truth |

## A. Dictation on real spontaneous speech

### A1. Earnings-22: accuracy, truncations, names, and keyword boosting

Protocol (M): each clip transcribed once with FluidAudio batch `AsrManager` (Ultra, v3, v2), then rescored with
`VocabularyBoostingSession` (parakeet-ctc-110m) under three vocabularies: **none**; **file-vocab**, the whole call's
entity list (about 25 terms, most of them not in the clip, which is what a personal dictionary looks like);
**oracle-vocab**, only the 1 to 10 names actually spoken in the clip (FluidAudio's default benchmark mode). Apple
`SpeechTranscriber` ran with and without `AnalysisContext.contextualStrings` set to the file vocabulary. "Term
recall" counts spoken names that appear in the output (case-insensitive, word-bounded); "exact casing" also requires the
listed spelling and capitalisation. "Distractor false alarms" counts listed names that were **not** spoken but appear in
the output, out of all (clip, unspoken name) pairs.

Clips are exactly 15.000 s, 40 ms longer than FluidAudio's 14.96 s visible window, so FluidAudio decodes them as two windows.
To test the dictation path (one window), every clip was also trimmed to 14.9 s ("14.9 s" rows). Apple ran on the 15 s clips.

| Clip length | Engine | Vocabulary | WER % (95 % CI) | Term recall % (n = 461) | Exact casing % | Distractor false alarms | Clips losing over 50 % of words |
|---|---|---|---|---|---|---|---|
| 14.9 s | FluidAudio Ultra | none | 14.07 (12.92 to 15.25) | 48.6 | 45.1 | 10 / 3,452 | **0** |
| 14.9 s | FluidAudio Ultra | file (about 25 terms) | **12.34** (11.18 to 13.54) | **82.2** | 78.7 | 41 / 3,452 | 0 |
| 14.9 s | FluidAudio Ultra | oracle (spoken names only) | 11.96 (10.78 to 13.18) | 87.6 | 83.7 | 2 / 3,452 | 0 |
| 14.9 s | FluidAudio v2 | none | 16.29 (14.67 to 18.21) | 45.8 | 41.9 | 9 / 3,452 | 4 |
| 14.9 s | FluidAudio v2 | file | 14.65 (13.04 to 16.45) | 80.5 | 76.6 | 47 / 3,452 | 4 |
| 14.9 s | FluidAudio v3 | none | 19.70 (17.63 to 22.06) | 43.0 | 39.5 | 7 / 3,452 | **12** (2 empty) |
| 14.9 s | FluidAudio v3 | file | 18.24 (16.04 to 20.62) | 76.4 | 73.1 | 41 / 3,452 | 12 |
| 14.9 s | parakeet-mlx v3 bf16 (GPU, reference) | none | 15.48 | n/a | n/a | n/a | 3 (2 empty) |
| 15.0 s | FluidAudio Ultra | none | 13.77 (12.55 to 15.01) | 49.5 | 45.6 | 9 / 3,452 | 0 |
| 15.0 s | FluidAudio Ultra | file | 11.98 (10.77 to 13.24) | 82.9 | 79.0 | 41 / 3,452 | 0 |
| 15.0 s | FluidAudio v2 | none | 14.85 (13.48 to 16.27) | 47.9 | 43.8 | 9 / 3,452 | 3 |
| 15.0 s | FluidAudio v3 | none | 17.60 (15.79 to 19.82) | 44.0 | 40.1 | 8 / 3,452 | 10 (2 empty) |
| 15.0 s | Apple SpeechTranscriber | none | 17.47 (16.08 to 18.97) | 39.5 | 34.9 | 3 / 3,452 | n/a |
| 15.0 s | Apple SpeechTranscriber | contextualStrings = file | 17.47 (identical output) | 39.5 | 34.9 | 3 / 3,452 | n/a |
| 15.0 s | Apple DictationTranscriber | none | 28.73 (27.04 to 30.57) | 28.0 | 24.3 | 1 / 3,452 | n/a |
| 15.0 s | Apple DictationTranscriber | contextualStrings = file | 27.95 (26.24 to 29.71) | 40.1 | 38.6 | 7 / 3,452 | n/a |

Paired differences (positive means the first is worse): v3 minus Ultra **+5.63** points (CI 3.89 to 7.51) at 14.9 s and
+3.83 (2.16 to 5.74) at 15.0 s; v2 minus Ultra +2.21 (1.03 to 3.53) and +1.08 (0.10 to 2.14); Ultra without minus
with file-vocab boosting **+1.72** (1.37 to 2.08); Apple SpeechTranscriber minus Ultra +3.70 (2.83 to 4.64).

What the table says:

- **v3's failure mode is truncation, and the Core ML conversion amplifies it** (M, [H]). FluidAudio v3 deleted 9.1 %
  of all words on 14.9 s clips (Ultra 3.9 %). The 12 truncated clips were re-run through parakeet-mlx's bf16 v3: 9 of
  12 came back as long as Ultra's output (15 to 38 words, where FluidAudio v3 gave 0 to 22), 3 failed there too. FluidAudio's own tracker
  documents the class: [#909](https://github.com/FluidInference/FluidAudio/issues/909) (whole-window blank on 11 to 13 s
  spans, closed 2026-09-11) and [#760](https://github.com/FluidInference/FluidAudio/issues/760) (window-position
  instability of the v3 Core ML export, closed 2026-08-19). Both are closed, yet v0.18.5 still truncates 4.5 % of these
  clips. **Which clips fail is unstable.** It moves with a 0.1 s trim (the 15.0 s and 14.9 s failure sets share 7 of
  10 and 12 clips), matching #909's "not monotonic" description. It also moved between process runs: an early
  isolated run returned complete transcripts for 3 clips that failed in the batch run and in two later reruns, from
  byte-identical 14.9 s audio (the two reruns agreed with the batch run exactly). That fits #967's report of run-to-run
  differences under load (possibly a Core ML re-specialization; not established). **Ultra truncated none, at either length, in any run.** 09's
  verification found the 6-bit v3 encoder tied with bf16 on single-window LibriSpeech; on spontaneous telephone speech
  it is 4.2 points worse (19.70 vs 15.48 %).
- **Boosting is cheap**: the CTC 110M spotter plus rescoring took a median of 19 to 22 ms per 15 s clip (ASR itself
  60 to 80 ms) in the less-loaded runs, and 35 to 97 ms in the most heavily loaded ones. FluidAudio's docs quote "26x
  real-time" for this path (V); on the M4 Max it is far faster than that.
- **Boosting fixes most name errors but does wrong replacements**: across 266 Ultra clips with the file vocabulary,
  179 replacements were correct and **36 were wrong (17 %)**; 116 clips improved, 13 got worse. Examples of wrong ones:
  "margin" to "Mariani", "constantly" to "Constantinos", "CapEx" to "Rafael", "telecom" to "Telkom", "Joshua" to "Josu".
  Exact-casing recall trails case-insensitive recall by about 4 points, so a fraction of fixes still render the name
  in the wrong case.
- **Oracle vocabularies overstate boosting.** With only the spoken names in the list, false alarms fall to 2 and recall
  rises to 87.6 %. A personal dictionary is mostly terms that are not in any given utterance, so the file-vocab row is
  the realistic one, and dictation (where the terms are rarer than on an earnings call) will see a
  worse ratio of right to wrong swaps (A2).
- **The boosting vocabulary is ASCII-only.** The parakeet-ctc-110m tokenizer that does the spotting has 1,024 tokens
  and none of them contains a non-ASCII character (checked in its `vocab.json`). Names such as "Müller", "Øresund" or
  any Cyrillic term cannot be spotted. FluidAudio issue [#1180](https://github.com/FluidInference/FluidAudio/issues/1180)
  (open, 2026-11-20) reports the same for a Ukrainian fine-tune. Ultra's 25 languages get recognition, but not
  dictionary boosting, outside English spelling (M + V, [H]).
- **Apple:** `SpeechTranscriber` ignores contextual strings entirely (outputs byte-identical across 266 clips with and
  without them), which matches Apple documenting biasing only for `DictationTranscriber` (04). `DictationTranscriber`
  does use them (+12 points of name recall) but starts from 28.7 % WER, and took a median 1.3 s per 15 s clip under
  load versus 0.3 to 0.4 s for `SpeechTranscriber`. Neither is a substitute for Ultra plus boosting (M, [H]).

#### How FluidAudio's own boosting numbers are produced (source-verified)

FluidAudio documents "Dict Recall 99.4 %", "Vocab Precision 99.3 %" and "Vocab Recall 85.2 %" on Earnings-22
([Benchmarks.md](https://github.com/FluidInference/FluidAudio/blob/v0.18.5/Documentation/Benchmarks.md),
[CustomVocabulary.md](https://github.com/FluidInference/FluidAudio/blob/v0.18.5/Documentation/ASR/CustomVocabulary.md)) (V).
Reading `Sources/FluidAudioCLI/Commands/ASR/Parakeet/SlidingWindow/CtcEarningsBenchmark.swift` at v0.18.5:

1. The default `--keywords chunk` mode builds the vocabulary from `dictionary.txt`, i.e. **only the names spoken in that
   15 s chunk** (an oracle). `--keywords file` (the realistic case) is opt-in.
2. "Dict Pass (Recall)" counts a name as found if the **CTC spotter detected it with score >= -15**, even when the
   final transcript does not contain it; only names the spotter missed fall back to a transcript check.
3. Precision/recall TP/FP/FN are computed only over the names that are in the chunk, so a listed name inserted where
   it was not said is never counted as a false positive.

So "99.4 %" is keyword-spotting recall with an oracle list, not dictation accuracy. The same document's later table
(issue #1151, streaming, 599 chunks) does count "listed terms written anywhere else" and is the honest one: floors on,
943 of 1,056 terms at the right position and 67 written elsewhere (V). The measurement above (82 % transcript recall,
17 % wrong replacements with a realistic list) is consistent with that table.

Independent field evidence (V, [M]): the developer of EnviousWispr, a shipping FluidAudio v3 dictation app, measured
500 real dictations from one user with a 51-term personal list
([#967](https://github.com/FluidInference/FluidAudio/issues/967), 2026-09-26, v0.17.4): defaults changed 278 of 500
transcripts, with wrong swaps such as "Maya" to "EMEA" (114 times) and "Xcode" to "Codex"; `cbw 0 / minSimilarity 0.7`
changed only 40, nearly all correctly. The re-test on v0.18.3
([#1151](https://github.com/FluidInference/FluidAudio/issues/1151), open, 2026-11-11) shows the bugs fixed (non-determinism
0 of 500, median rescore 77 ms) but still 194 replacements on 500 dictations including non-homophone swaps ("test." to
"Tuist", "brands" to "beads"), and an unspoken nonsense term replacing three words once.

### A2. Wideband spontaneous utterances, Bluetooth codec simulation and dictionary over-firing

Protocol: 356 dictation-length utterances (3 to 14.5 s, 7,082 normalized words) of spontaneous design-meeting speech,
each cut from the speaker's own close-talk headset (wideband). Each was also passed through three Bluetooth-like codec
chains (S): **AAC-ELD at 24 kHz, 32 kb/s** (`afconvert -d aace@24000`; macOS reports AirPods mics at 24 kHz, and AAC-ELD
is a plausible but unconfirmed codec), **mSBC** (16 kHz wideband hands-free, `ffmpeg -c:a sbc -msbc 1`), and **8 kHz
narrowband** (300 to 3,400 Hz band-pass, mu-law, a stand-in for CVSD headsets). For over-firing, every utterance was
rescored with a fixed 50-term "developer" dictionary (Halo, FluidAudio, Parakeet, SwiftUI, Xcode, Kubernetes, kubectl,
pgvector, Figma, Linear, Notion, Claude, Qwen, Slack, Zoom, Jira, ten personal names and so on). None of these terms is
spoken in these meetings, so every change the dictionary makes is an error.

| Engine | Codec (simulated) | WER % (95 % CI) | Utterances losing over 50 % of words | WER with the 50-term dictionary | Utterances changed by the dictionary (all wrong) |
|---|---|---|---|---|---|
| FluidAudio Ultra | none | **9.87** (8.70 to 11.11) | **0** | 10.32 | **25 of 356 (7.0 %)** |
| FluidAudio Ultra | AAC-ELD 24 kHz | 9.83 (8.69 to 11.01) | 0 | 10.27 | 24 |
| FluidAudio Ultra | mSBC | 9.98 (8.82 to 11.21) | 0 | 10.48 | 26 |
| FluidAudio Ultra | 8 kHz narrowband | 9.97 (8.83 to 11.25) | 0 | 10.49 | 27 |
| FluidAudio v2 | none | 11.28 (9.83 to 12.84) | 5 | 11.90 | 36 (10.1 %) |
| FluidAudio v2 | mSBC | 11.88 (10.34 to 13.59) | 5 | 12.47 | 34 |
| FluidAudio v3 | none | 11.82 (10.37 to 13.45) | 3 | 12.54 | 39 (11.0 %) |
| FluidAudio v3 | AAC-ELD / mSBC / 8 kHz | 11.79 / 12.27 / 11.95 | 7 / 7 / 5 | 12.40 / 12.85 / 12.61 | 38 / 38 / 40 |
| Apple SpeechTranscriber | none | 13.75 (12.32 to 15.22) | 1 | n/a | n/a |
| Apple SpeechTranscriber | AAC-ELD / mSBC / 8 kHz | 13.30 / 13.99 / 13.20 | 2 / 1 / 1 | n/a | n/a |

Paired: v3 minus Ultra +1.97 (1.03 to 3.02); v2 minus Ultra +1.42 (0.50 to 2.40); Apple minus Ultra +3.89 (3.02 to 4.80).
Codec effects on Ultra: mSBC +0.12 (-0.23 to +0.47), AAC-ELD -0.04 (-0.52 to +0.45), 8 kHz +0.11 (-0.52 to +0.74);
on Apple, 8 kHz -0.55 (-1.50 to +0.37). **No codec effect is distinguishable from zero for any engine.**

What it says:

- **Bandwidth and codec loss do not hurt these models** on close-talk speech, even at 8 kHz (S, [M]: simulation only).
  So any accuracy gap between AirPods and the built-in mic will come from the capture itself (start-up clipping, the
  AirPods' own beamforming and noise suppression, distance, wind), not from the HFP codec. That narrows what the
  real-device test in G has to look for.
- **Ultra again never truncated**; v2 and v3 lost most of an utterance 3 to 7 times in 356, on clean wideband speech too.
- **Over-firing on ordinary speech is frequent with default settings.** With a dictionary that a developer would
  plausibly keep, 7 % of ordinary utterances were changed, every time wrongly: "code" to "Xcode" (10 times), "not
  going" / "not gonna" / "one option" to "Notion", "gotta" to "Okta", "shall" to "Halo", "parallel" to "Parakeet",
  "price" to "Priya", "black" to "Slack", "granny" to "Granola", "Intrepid" to "Anthropic". Brand names that sound like
  common words (Xcode, Notion, Okta, Slack, Halo) are the hazard, exactly as EnviousWispr reported (A1).

**The threshold trade-off (M, [H]).** Ultra, both sets, with `VocabularyBoostingSession.Thresholds` set as shown
(`cbw` is the boost weight, `minSimilarity` the string-similarity gate; the defaults pick them by vocabulary size).
Earnings uses the realistic per-call list on the 14.9 s clips; AMI uses the unrelated 50-term list.

| Boosting setting | Earnings WER % | Spoken-name recall % | Unspoken listed names written | Replacements right / wrong | Ordinary AMI utterances changed (all wrong) | AMI WER % |
|---|---|---|---|---|---|---|
| Off | 14.07 | 48.6 | 10 | n/a | 0 of 356 | 9.87 |
| Library defaults | **12.34** | **82.2** | 41 | 179 / 36 | 25 of 356 (7.0 %) | 10.32 |
| `cbw 1`, `minSimilarity 0.6` | 12.61 | 74.4 | 21 | 131 / 14 | **5 of 356 (1.4 %)** | 9.95 |
| `cbw 0`, `minSimilarity 0.7` (EnviousWispr's choice, #967) | 13.41 | 61.6 | 14 | 61 / 7 | 0 of 356 | 9.87 |

`cbw 1 / minSimilarity 0.6` keeps most of the recall gain (+26 points instead of +34) and cuts wrong changes to ordinary
speech five-fold. It is the better default for dictation, where a wrong swap costs the user more than a miss.

### A3. Bluetooth and the built-in mic: what is known without a human speaker

- **AirPods on a Mac are a hands-free (HFP) device while the mic is open.** A developer report on Apple's forums says
  AirPods present a 24,000 Hz input on macOS Sequoia (48 kHz appears only during a format-change race)
  ([thread 770232](https://developer.apple.com/forums/thread/770232)) (V, [M]). Apple does not publish the codec. The
  iOS 26 "studio-quality recording" mode for H2 AirPods
  ([Apple Newsroom, 2025-06-09](https://www.apple.com/newsroom/2025/06/airpods-now-more-versatile-with-studio-quality-audio-recording-and-camera-remote/))
  is exposed to apps as `AVAudioSessionCategoryOptionBluetoothHighQualityRecording`, which the macOS 26 SDK marks
  `API_AVAILABLE(ios(26.0)) API_UNAVAILABLE(... macos)`; `AVCaptureSession.configuresApplicationAudioSessionForBluetoothHighQualityRecording`
  is also `API_UNAVAILABLE(macos)` (M, SDK headers, [H]). Halo cannot opt in on the Mac.
- **The dominant practical problem is start-up, not codec.** Wispr's help centre: "Bluetooth devices are less reliable;
  AirPods may start slowly and produce more dictation errors", "Wait a moment after pressing the hotkey, especially on
  wireless mics", and "Flow recommends built-in or wired microphones"
  ([missing first words](https://docs.wisprflow.ai/articles/3566082841-fix-missing-first-words-in-transcriptions)).
  Wispr's CTO (2026-01-14): Bluetooth mics "can clip the beginning or end of speech, leading to missing or incorrect
  words" ([post](https://wisprflow.ai/post/transcription-quality)) (V, [M]). Opening the AirPods mic also switches
  playback to the hands-free profile, degrading any audio the user is listening to.
- The codec simulations (A2) bound the codec's share of the problem; they say nothing about clipped onsets, the
  AirPods' own noise suppression, or distance to the mouth. Those need the protocol in [G](#g-still-unmeasured).

## B. Long-form meeting accuracy

### B1. Four real meetings in one mixed track (AMI Mix-Headset, 93 min, 14,990 words) (M)

Every path is a way Halo could transcribe a meeting. "Batch" is FluidAudio's `AsrManager.transcribe` on the whole file
(its `ChunkProcessor`: 14.96 s visible windows, 2 s overlap, token-level merge, seam repair; v3 and Ultra default to the
no-mel path). "VAD-seg" cuts the file with FluidAudio's Silero VAD (`maxSpeechDuration` 14 s or 8 s) and transcribes each
segment as one window. "Slide" is FluidAudio's `SlidingWindowAsrManager` through the CLI (`--streaming`, 2 s left and right
context). "mlx" is the same Ultra weights in bf16 through parakeet-mlx 0.8.0 on the GPU, with 30 s or 120 s windows and
15 s overlap, as a non-FluidAudio reference. Streaming engines were fed 160 ms buffers. Apple was fed 1 s buffers (09
showed single-buffer input truncates). WER uses verbatim AMI references, which include backchannels and overlapped
speech; that is why every system's deletion rate is high, and why only the differences matter.

| Path | WER % (95 % CI) | Sub | Del | Ins | Paired vs batch Ultra (CI) | RTFx (loaded) |
|---|---|---|---|---|---|---|
| **Batch, Ultra** (library default) | **21.35** (19.79 to 22.86) | 4.98 | 15.15 | 1.22 | reference | 167 |
| Slide 11 s chunks, Ultra | 21.52 (19.85 to 23.08) | 4.65 | 15.73 | 1.14 | +0.18 (-0.25 to +0.65), tie | 125 |
| Batch, Ultra, mel-context on | 21.78 (20.19 to 23.32) | 4.70 | 15.94 | 1.13 | +0.44 (+0.09 to +0.81) | 168 |
| Slide 5 s chunks, Ultra | 21.97 (20.33 to 23.63) | 4.91 | 15.94 | 1.13 | +0.64 (+0.17 to +1.13) | 73 |
| parakeet-mlx Ultra bf16, 30 s windows | 22.26 (20.63 to 23.89) | 5.36 | 15.65 | 1.25 | +0.92 (+0.41 to +1.43) | 26 (GPU) |
| VAD-seg 14 s, Ultra | 22.68 (21.00 to 24.26) | 4.92 | 16.78 | 0.97 | +1.34 (+0.84 to +1.88) | 49 |
| Batch, v3 | 22.74 (21.05 to 24.47) | 4.64 | 17.05 | 1.05 | +1.41 (+0.78 to +2.08) | 143 |
| Batch, v3, mel-context on | 22.81 (21.10 to 24.51) | 4.61 | 17.13 | 1.07 | +1.48 (+0.82 to +2.17) | 124 |
| parakeet-mlx Ultra bf16, 120 s windows | 23.43 (21.68 to 25.23) | 5.16 | 17.38 | 0.88 | +2.10 (+1.40 to +2.83) | 38 (GPU) |
| Batch, v2 | 23.54 (21.84 to 25.25) | 4.63 | 18.01 | 0.89 | +2.19 (+1.59 to +2.79) | 160 |
| VAD-seg 8 s, Ultra | 23.92 (22.14 to 25.62) | 5.12 | 17.85 | 0.94 | +2.58 (+1.95 to +3.29) | 101 |
| Apple SpeechTranscriber, 1 s buffers | 26.10 (24.39 to 27.79) | 5.36 | 19.89 | 0.85 | +4.75 (+4.17 to +5.33) | n/a (out of process) |
| Nemotron Speech Streaming EN 0.6B, 560 ms | 26.15 (24.15 to 28.23) | 4.10 | 21.37 | 0.67 | +4.82 (+3.91 to +5.82) | 4 |
| Parakeet Unified EN, 2080 ms streaming | 26.60 (24.55 to 28.64) | 3.42 | 22.53 | 0.65 | +5.26 (+4.33 to +6.18) | 45 |
| VAD-seg 14 s, v3 / v2 | 27.05 / 27.05 | 4.4 | 21.7 | 1.0 | +5.7 | 60 / 116 |
| Parakeet Unified EN, 320 ms streaming | 28.50 (26.40 to 30.69) | 3.75 | 24.11 | 0.64 | +7.16 (+6.14 to +8.24) | 8 |

Per-meeting WER for batch Ultra: TS3003a 13.6 %, ES2004a 15.1 %, IS1009a 19.5 %, EN2002a 26.4 % (EN2002a is the
fast, overlapping, non-scenario meeting). Within single meetings the top four paths swap places by up to 0.7 points
(for example IS1009a: parakeet-mlx 30 s 18.8 %, batch Ultra 19.5 %), so only the pooled, paired differences above are
meaningful.

What it means:

- **FluidAudio's windowing is not where meeting accuracy is lost.** The bf16 reference with longer windows is worse,
  and its deletions grow with window length (15.65 % at 30 s, 17.38 % at 120 s), the same failure 09 saw with
  parakeet-mlx v3 at 120 s. A 15 s full-attention window plus FluidAudio's seam repair is the best context length
  tested for conversational audio. 09's verification measured FluidAudio's multi-window cost against whole-utterance
  decoding of 15 to 35 s *read* utterances; that comparison does not exist for a 30-minute meeting, and every
  long-context alternative tried here did worse.
- **Pre-segmenting with VAD hurts** (+1.3 points at 14 s, +2.6 at 8 s; v2 and v3 suffer far more, +5.7). The extra
  errors are deletions (16.8 % vs 15.2 % of words), consistent with the VAD dropping short or quiet turns and with
  isolated short windows giving the decoder less context (not analysed word by word).
- **True streaming models lose 5 to 7 points, almost all as deletions.** Nemotron 560 ms deleted 21.4 % of words and
  Unified 2080 ms 22.5 %, versus 15.2 % for batch. FluidAudio issue #1194 (open since 2026-11-25) reports exactly this
  for Unified: tokens stop for several chunks after a short pause. Streaming output must be treated as a preview and
  replaced by the batch pass.
- **Sliding-window Ultra is the only live path at batch accuracy** (11 s chunks), and it stays CC-BY-4.0 and
  multilingual. Shrinking chunks to 5 s cost 0.6 points and halved throughput.
- **Mel-context on is a small loss for Ultra here** (+0.44), the opposite of FluidAudio's advice for English
  conversations (based on v3 and Earnings-22). Keep the default.
- **Ultra beats v3 by 1.4 points and v2 by 2.2 on meetings**, so the dictation ranking carries over.

### B2. Two-track meetings: the Me track and the Them track (M on (S) track construction)

Protocol: the Me and Them tracks of ES2004a, IS1009a and EN2002a (67 min each, built as in [Data](#data)),
transcribed separately, as Halo will. Nemotron and the 320 ms Unified tier were not re-run here (B1 already rules them
out). Scored per track against the local speaker's words (5,156) and the three remote speakers' words in time order
(7,310). Paired differences against batch Ultra on the same track:

| Path | Me track WER % (Del) | Me: paired vs batch Ultra | Them track WER % (Del) | Them: paired vs batch Ultra |
|---|---|---|---|---|
| Slide 11 s chunks, Ultra | **7.21** (2.25) | **-0.56** (-1.08 to -0.08) | **25.32** (15.94) | -0.26 (-1.02 to +0.59) |
| parakeet-mlx Ultra, 30 s windows | 7.53 (2.39) | -0.25 (-0.87 to +0.37) | 25.99 (15.79) | +0.41 (-0.48 to +1.32) |
| Batch Ultra, mel-context on | 7.64 (2.60) | -0.14 (-0.61 to +0.29) | 25.77 (15.65) | +0.19 (-0.47 to +1.00) |
| **Batch Ultra** (default) | 7.78 (2.39) | reference | 25.58 (15.44) | reference |
| parakeet-mlx Ultra, 120 s windows | 7.80 (2.89) | +0.02 (-0.78 to +0.79) | 26.63 (17.77) | +1.05 (+0.11 to +1.98) |
| VAD-seg 14 s, Ultra | 8.30 (3.03) | +0.52 (-0.13 to +1.25) | 26.17 (17.09) | +0.59 (-0.30 to +1.52) |
| Batch v3 | 8.44 (3.18) | +0.66 (-0.12 to +1.40) | 27.21 (17.88) | +1.63 (+0.64 to +2.65) |
| Batch v2 | 9.79 (4.67) | +2.02 (+1.09 to +3.10) | 28.67 (19.12) | +3.09 (+2.14 to +4.17) |
| Parakeet Unified 2080 ms streaming | 10.16 (6.59) | +2.39 (+1.21 to +3.76) | 30.77 (24.65) | +5.18 (+3.99 to +6.41) |
| Apple SpeechTranscriber, 1 s buffers | 11.83 (6.05) | +4.05 (+3.03 to +5.12) | 30.75 (22.39) | +5.17 (+4.03 to +6.26) |
| VAD-seg 14 s, v3 / v2 | 9.89 / 9.43 | +2.11 / +1.65 | 29.79 / 31.08 | +4.21 / +5.50 |

What it says:

- **Splitting the meeting into tracks is itself the biggest accuracy win.** The Me track (one close voice) is
  transcribed at 7.8 % WER; the four-way mix of the same meetings was at 15 to 26 %. Two-track capture is worth more
  than any choice of window or model.
- **On single-speaker tracks the long-form paths converge.** Batch, sliding window, mel-context and parakeet-mlx 30 s
  are within about half a point; sliding-window Ultra at 11 s chunks was slightly better than batch on the Me track
  (-0.56, CI just excludes zero) and tied on Them. So the 09 verifier's concern does not translate into a measurable
  loss on either track; 120 s windows and VAD pre-segmentation are again the paths that lose words.
- **The Them track is hard** (25 % WER) because it still holds three overlapping talkers and quiet participants (and
  overlapping words are scored in start-time order, which penalises every system equally). Per-speaker accuracy there
  depends on diarization (C), not on the ASR path.
- **Ultra over v3 and v2 holds on both tracks**, and streaming Unified and Apple remain 2.4 to 5.2 points behind.

**When the track carries other voices (raw headsets, in-room crosstalk at natural bleed level, M):** batch Ultra
turned the bleed into text, 48 % insertions on the Me track (WER 53.6 %) and 45 % on Them (68.1 %). Silero-VAD
pre-segmentation cut that to 9 % and 16 % insertions (WER 14.4 % and 40.9 %), because the VAD rejects much of the
quieter bleed. With echo at +10 dB SER (D2) the same gate only reduced insertions from 77 % to 58 %, so it is a safety
net for faint residual bleed, not a substitute for echo cancellation. The tension with B1 is real: VAD gating costs
0.5 to 1.3 points on clean tracks and saves tens of points on leaky ones, so gate only when bleed is detected (for
example, when the Me track's transcript matches the Them track's).

## C. Diarization on the remote track

Protocol (M): FluidAudio 0.18.5 CLI, default settings for each system: `process --mode offline` (pyannote
community-1 segmentation, WeSpeaker embeddings, PLDA, VBx), `sortformer --config balanced` (`balancedV2_1`) and
`--config high` (`highContextV2_1`), and `lseend --variant ami` (500 ms steps). Inputs: the hard-gated "Them" track of
three AMI meetings (three remote speakers each, no local voice), the same track without gating (in-room crosstalk of the
local speaker included, a stand-in for a remote track that carries some echo of the user), and the four Mix-Headset files
as a cross-check against the vendor's tables. Reference: pyannote's AMI-diarization-setup `only_words` RTTMs (restricted
to the remote speakers for the Them track) and UEMs. Two scoring protocols, because the vendor uses one and pyannote
publishes the other: **strict** (no collar, overlapped speech scored) and **lenient** (0.25 s collar, overlap skipped).

**Remote ("Them") track, hard-gated, three remote speakers per meeting** (ES2004a, IS1009a, EN2002a; 67 min):

| System | Strict DER % (miss / FA / confusion) | Lenient DER % (miss / FA / confusion) | Speakers found (true 3) | RTFx (loaded) |
|---|---|---|---|---|
| **Offline, pyannote community-1 + VBx** | **33.2** (16.6 / 10.2 / 6.4) | **20.8** (8.5 / 8.9 / 3.4) | 3, 4, 3 | 54 |
| LS-EEND, AMI variant, 500 ms steps | 38.1 (16.9 / 7.7 / **13.4**) | 29.7 (10.2 / 6.1 / 13.3) | 4, 4, 3 | 234 |
| Sortformer `balancedV2_1` | 42.6 (**25.8** / 11.1 / 5.8) | 35.2 (22.1 / 8.1 / 5.0) | 4, 4, 4 | 6 |
| Sortformer `highContextV2_1` | 44.4 (**26.3** / 10.2 / 7.9) | 36.9 (22.7 / 7.6 / 6.6) | 4, 4, 4 | 131 |

Per meeting (lenient): offline 14.3 / 35.0 / 13.0 %, LS-EEND 16.9 / 36.7 / 35.4 %, Sortformer balanced 28.1 / 49.4 /
28.1 % (ES2004a / IS1009a / EN2002a). IS1009a's remote speakers say little (180 to 428 words each), which every system
finds hard.

**Cross-check, AMI Mix-Headset (four speakers in one track, the files FluidAudio's `ami-sdm` benchmark reads; 4 meetings):**

| System | Strict DER % (miss / FA / confusion) | Lenient DER % | Vendor's published number for the same files (V) |
|---|---|---|---|
| Offline community-1 | 23.7 (15.7 / 3.1 / 5.0) | 11.9 | 12.0 % average over these 4 meetings, M4 Pro, lenient ([BenchmarkAMISubset.md](https://github.com/FluidInference/FluidAudio/blob/v0.18.5/Documentation/Diarization/BenchmarkAMISubset.md)); per meeting 10.4 / 9.9 / 10.6 / 17.2 vs 9.8 / 11.1 / 10.8 / 16.1 here: **reproduced** |
| LS-EEND AMI | **21.8** (11.7 / 4.0 / 6.1) | 12.5 | 25.7 % on the same subset (M4 Pro) and 20.7 % on all 16 meetings (M4 Max, CPU): **here much better**, cause unknown (same 500 ms step; the vendor tables are undated) |
| Sortformer `highContextV2_1` | 30.9 (27.3 / 1.7 / 1.9) | 24.5 | 34.3 % on the subset (M4 Pro, older config), 26.4 % for streaming `highContextV2_1` on all 16 (Benchmarks.md) |
| Sortformer `balancedV2_1` (ES2004a only) | 29.6 | 23.3 | "20.6 % DER on AMI SDM" in Sortformer.md (no table) |

Raw (ungated) Them tracks, where in-room crosstalk of the local speaker is still present, scored 75 to 85 % DER for every
system, mostly false alarm (IS1009a alone exceeded 150 %): every diarizer treats the leaked voice as speech and usually
as an extra speaker. A real call's process tap does not carry the user's own voice unless a remote participant's echo
cancellation fails, so this is an AMI artefact, but it shows how sensitive the Them track is to any leaked speech.

What it says (M, [M]: three meetings):

- **Use the offline community-1 pipeline for the Them track after the meeting.** It had the lowest DER on the remote
  track under both protocols and found the right speaker count in 2 of 3 meetings.
- **Sortformer misses about a quarter of the speech** (miss 22 to 27 % on every input, with tiny false alarm), so its
  timelines are too sparse to label every transcript segment; the `balancedV2_1` config also ran at only 4 to 6x real
  time under load. The four-speaker cap makes it a poor fit for larger calls.
- **LS-EEND is the best streaming option** (strict 21.8 % on the 4-speaker mix, lower than offline) **but confuses
  speakers on the sparse remote track** (13 % confusion). Good for live labels, to be replaced by the offline result.
- Every system over-counts by one speaker on most remote tracks; Halo should let users merge speakers and should
  seed the expected count from the calendar invite or the call roster when available.

**Licensing (H):**

| System | Code | Weights | Note for Halo |
|---|---|---|---|
| pyannote community-1 (FluidAudio offline) | FluidAudio Apache-2.0 | [pyannote/speaker-diarization-community-1](https://huggingface.co/pyannote/speaker-diarization-community-1) CC-BY-4.0 (2025-04-15); FluidAudio's conversion is tagged "scoped-cc-by-4.0" | Attribution only |
| Sortformer `balancedV2_1` / `highContextV2_1` | Apache-2.0 | [diar_streaming_sortformer_4spk-v2.1](https://huggingface.co/nvidia/diar_streaming_sortformer_4spk-v2.1) is **NVIDIA Open Model License** (2025-10-22); the older [v2](https://huggingface.co/nvidia/diar_streaming_sortformer_4spk-v2) is **CC-BY-4.0** | FluidAudio's Core ML repo is tagged CC-BY-4.0 but ships the v2.1 conversions; a conversion cannot relicense weights, so v2.1 is NVIDIA OML. If Halo's policy is CC-BY only, use the `fastV2`/`balancedV2`/`highContextV2` configs. Max 4 speakers. |
| LS-EEND | [Audio-WestlakeU/FS-EEND](https://github.com/Audio-WestlakeU/FS-EEND): the `LS-EEND/` folder had **no licence** until the author added MIT on **2025-12-12** (commit c330a98c) in answer to issue #28 | Checkpoints are on Google Drive, outside the repository; a 2026-09-22 question on issue #28 asking whether MIT covers them is **unanswered**. FluidAudio's Core ML conversion is tagged MIT. The `.ami` variant was fine-tuned on AMI (CC-BY-4.0); the CALLHOME and DIHARD variants were fine-tuned on LDC-licensed corpora | Code is fine; treat the weights' licence as unconfirmed and get written confirmation before shipping, prefer the `.ami` variant. The `.ami` variant is configured for at most 4 speakers. |

## D. Echo bleed and echo cancellation

On built-in speakers the microphone hears the call. Without echo cancellation the "Me" track then contains the remote
participants' words, which breaks the free Me/Them attribution that two-track capture promises (03), duplicates text in
the transcript, and feeds the summarizer phantom statements attributed to the user.

### D1. AEC-Challenge synthetic clips, scored with ASR (M on (S) data)

Protocol: 200 clips from the Microsoft AEC-Challenge synthetic set (near-end speech plus a simulated, partly nonlinear
echo of the far end at signal-to-echo ratios from -10 to +10 dB, often with noise). Each mic signal was processed four
ways, then transcribed with FluidAudio Ultra. Reference words = Ultra's transcript of the clean near-end; far-end words =
Ultra's transcript of the loopback. Recall = 1 - (S + D) / N on near-end words; leakage = far-end-only words that appear
in the output, divided by far-end words (the same definitions as FluidAudio's `enhance-benchmark`).

| Processing | Near-end recall % | WER % | Far-end leakage % | Recall, SER <= -5 dB (53 clips) | Leakage, SER <= -5 dB | Speed on this Mac (loaded) |
|---|---|---|---|---|---|---|
| None (raw mic) | 60.6 | 108.1 | **45.2** | 23.6 | 70.9 | n/a |
| WebRTC AEC3 (LiveKit `AudioProcessingModule`, livekit 1.3.0), AEC + high-pass | 70.7 | 32.4 | **0.9** | 46.9 | 1.0 | about 150x real time per run, CPU, from Python |
| WebRTC AEC3 + noise suppression | 70.6 | 32.7 | 1.0 | 48.5 | 1.7 | same |
| LocalVQE v1.3 (FluidAudio 0.18.5 `enhance`, 256 ms chunks, CPU) | **89.9** | **11.3** | **0.5** | **80.4** | 0.7 | 200 clips in 102 s including 200 process launches; 15 to 24x real time on 14 to 17 min tracks |

Reading it: both cancellers remove nearly all leaked far-end words. The difference is double-talk: AEC3 (with its
residual echo suppressor) also removes a large part of the user's own speech when both talk, and LocalVQE keeps most of
it. This reproduces the direction of FluidAudio's own measurement (V: LocalVQE recall 77.6 %, leakage 1.1 %, on 167 of
the same 200 clips with Parakeet v3, [LocalVQE.md](https://github.com/FluidInference/FluidAudio/blob/v0.18.5/Documentation/Enhancement/LocalVQE.md)).

**Caveat that matters ([H]):** LocalVQE's README says its weights were "trained on the ICASSP 2023 DNS Challenge ...
and fine-tuned on the ICASSP 2022/2023 AEC Challenge" ([LocalVQE](https://github.com/localai-org/LocalVQE)). These
200 clips come from the AEC Challenge *training* set, so LocalVQE may have seen them. AEC3 is a classical adaptive
filter with no training data. D2 is the out-of-domain check.

### D2. Simulated laptop echo on the AMI meetings (S)

Protocol: for each of the three two-track meetings, the "Them" track was passed through a simulated loudspeaker
(tanh soft clipping), a 60 ms playback-to-capture delay and a synthetic room response (RT60 0.3 s, direct path plus
exponential diffuse tail), then added to the "Me" track at a signal-to-echo ratio of +10 dB (the user's voice 10 dB
louder than the echo, quiet speakers) or 0 dB (loud speakers). The result was processed with WebRTC AEC3 or LocalVQE
using the clean Them track as reference (what a process tap provides), and transcribed with FluidAudio batch Ultra.
Scored against the local speaker's words only (5,156 normalized reference words over 67 min). This is out of domain for LocalVQE
(neither AMI nor this echo path is in the AEC Challenge), but the echo path is simpler and more linear than a real
MacBook speaker, which favours a linear adaptive filter like AEC3.

| Me track | WER % | Sub % | Del % | Ins % | Output words per reference word |
|---|---|---|---|---|---|
| Headphones (no echo) | **7.8** | 4.0 | 2.4 | 1.4 | 0.99 |
| Speakers, SER +10 dB, no AEC | 84.0 | 5.5 | 1.9 | **76.6** | 1.75 |
| Speakers, SER +10 dB, WebRTC AEC3 | **9.5** | 4.9 | 3.7 | 1.0 | 0.97 |
| Speakers, SER +10 dB, LocalVQE | 13.4 | 5.5 | 6.9 | 0.9 | 0.94 |
| Speakers, SER 0 dB, no AEC | 106.1 | 10.2 | 1.9 | **94.0** | 1.92 |
| Speakers, SER 0 dB, WebRTC AEC3 | **12.0** | 5.4 | 5.5 | 1.1 | 0.96 |
| Speakers, SER 0 dB, LocalVQE | 15.5 | 5.8 | 8.3 | 1.4 | 0.93 |

What it says:

- **Without AEC the Me track is unusable on speakers, even when the echo is 10 dB quieter than the user.** ASR is
  close to gain-invariant: whenever the user is silent, the echo is the only speech in the track and gets transcribed.
  The Me transcript grew to 1.75 to 1.92 times its true length, all of it remote speech attributed to the user.
  The same gain-invariance showed up in a first version of the two-track construction, which attenuated other
  talkers by 30 dB instead of removing them: the diarizers labelled the attenuated speech as speech (false alarm 32 %
  for the offline pipeline and 82 % for LS-EEND on IS1009a). Attenuation is not cancellation.
- **Both cancellers remove the leak** (insertions back to about 1 %).
- **Here AEC3 preserved the user's words better than LocalVQE** (deletions 3.7 to 5.5 % vs 6.9 to 8.3 %), the opposite
  of D1. LocalVQE also denoises and dereverberates, and on out-of-domain audio it removes some of the near-end speech.
- **Neither result is a MacBook measurement.** D1 favours LocalVQE on data it was tuned on; D2 favours AEC3 on an echo
  path that suits a linear filter. Real laptop speakers are small and nonlinear, which hurts AEC3 more. The decision
  between them has to be made on real recordings (G). Both are cheap enough to run in real time on the CPU.

### D3. Apple voice processing (VPIO) and the 8 dB ducking

Not measured here, on purpose: the Mac's output was muted with volume 0 at the time of the run
(`get volume settings` returned `output volume:0, output muted:true`), and the test needs audible playback through the
built-in speakers for about three minutes. Changing the user's audio settings at midnight was out of scope for an
unattended research run. What is established without the measurement:

- **API facts (H, SDK headers in macOS 26 SDK):** `AVAudioInputNode.voiceProcessingOtherAudioDuckingConfiguration`
  and `kAUVoiceIOProperty_OtherAudioDuckingConfiguration` (macOS 14+) take `enableAdvancedDucking` and a level of
  Default (0), Min (10), Mid (20) or Max (30). There is **no "off" level**. Default when unset: advanced ducking off,
  level Default. Apple's WWDC23 session 10235 describes Min as "the setting to use if you want other audio volume to be
  as loud as possible" and says every audio stream other than the app's own voice stream is "other audio"
  ([session](https://developer.apple.com/videos/play/wwdc2023/10235/)).
- **anarlog's measurement (V, [M], single vendor):** "on built-in speakers the call measured 8 dB quieter with
  `automatic` and `voice-advanced-ducking`, both at Apple's lowest level (Minimum), and macOS has no public setting that
  turns ducking off" ([tools/meeting-capture/README.md](https://github.com/fastrepl/anarlog/tree/main/tools/meeting-capture), last changed
  2026-11-29). anarlog's `plain` mode instead records the raw mic and cancels echo against the call track with its own
  canceller; that canceller (`crates/aec`) loads ONNX models named `model_{128,256,512}_{1,2}.onnx`, the naming of
  [DTLN-aec](https://github.com/breizhn/DTLN-aec) (MIT) (inference from file names, [M]).
- **The decisive unknown:** whether VPIO running in Halo's process cancels audio that **another** process (Zoom, Meet in
  Chrome) plays. Apple's documentation and WWDC23 session describe the AEC reference only as the voice-processing
  output path; anarlog's helper behaves as if VPIO does cancel the call (it reports the mode "so Anarlog never cancels
  echo a second time"), but publishes no echo measurement. No Apple statement was found either way. Treat it as
  unverified until the [G](#g-still-unmeasured) protocol is run.

### D4. Which canceller is usable and licensable

| Option | Licence | Reference signal | Ducks the call | Status for Halo |
|---|---|---|---|---|
| Apple VPIO (`setVoiceProcessingEnabled`) | System API | Own output path; other processes unverified | Yes, at least about 8 dB at Min (anarlog) and cannot be turned off | Zero-cost if it cancels Zoom's audio; costs call loudness; also changes AGC and noise suppression on the mic |
| LocalVQE v1.3 via FluidAudio `LocalVqeManager` | Apache-2.0 code and weights ([HF card](https://huggingface.co/LocalAI-io/LocalVQE), FluidAudio port [localvqe-coreml](https://huggingface.co/FluidInference/localvqe-coreml)) | Process-tap track | No | Best double-talk on AEC-Challenge clips (D1), behind AEC3 on the AMI simulation (D2); FluidAudio marks it **Beta** and "not yet exercised inside production call pipelines"; 16 kHz only; fp32 on CPU |
| WebRTC AEC3 | BSD-3-Clause (WebRTC); reachable through LiveKit's Rust and Python SDKs (Apache-2.0; the Python `AudioProcessingModule` was used here) or the freedesktop `webrtc-audio-processing` C++ packaging, which a Swift app would wrap | Process-tap track | No | Mature, tiny CPU cost, removes leakage well; lost more near-end words than LocalVQE in D1 and fewer in D2; needs a correct reference delay |
| DTLN-aec | MIT | Process-tap track | No | What anarlog ships (by file names); not measured here |
| Transcript-level dedup (meeting-transcriber) | n/a | Remote transcript | No | Fallback only; its author keeps it off by default because it "can mistake a quiet remark made over the far end for echo" (03) |

## E. What this changes in earlier reports

| Earlier claim or conflict | Resolution from this report |
|---|---|
| 09: "keep v3 as the conservative fallback (FluidAudio's library default)" | **Reversed.** v3 (6-bit Core ML) truncated 4.5 % of real spontaneous clips and was 5.6 points worse than Ultra on them, 1.4 points worse on meetings. Fallback should be v2 (English, CC-BY-4.0); for multilingual users there is no tested fallback that is safe, so Ultra should not have one silently. |
| 09 verification: "FluidAudio loses accuracy on audio over 15 s, from its multi-window ChunkProcessor; that is exactly the meeting path" | **True on LibriSpeech, not actionable on meetings.** On 93 min of AMI meetings, FluidAudio's batch multi-window Ultra beat the same weights decoded by parakeet-mlx with 30 s windows (+0.92 points, CI 0.41 to 1.43) and 120 s windows (+2.10), beat VAD segmentation into single windows (+1.34), and tied sliding-window streaming at 11 s chunks. Longer attention context lost words (deletions rise with window length). Keep the default batch path for the post-meeting pass. |
| 09 recommends 15 to 30 s windows; 04 recommends post-meeting batch Ultra | Use FluidAudio's fixed 15 s window with its 2 s overlap and default merge. 30 s windows were worse (parakeet-mlx). Do not enable `melChunkContext` for Ultra on English meetings: FluidAudio's docs suggest it for "English conversational or interview recordings" based on Earnings-22 with v3 (13.09 to 12.72 %, V), but on AMI it cost Ultra 0.44 points (CI 0.09 to 0.81) and did nothing for v3. |
| Streaming model for live captions: 04 (Nemotron), 09 (Parakeet Unified) | **Parakeet Unified streaming is not fit for meeting captions in FluidAudio 0.18.5**: +5.3 points at the 2080 ms tier and +7.2 at 320 ms, almost all deletions (22.5 to 24.1 % of words deleted vs 15.2 % batch), matching open issue #1194 (drops 3 to 5 s after a pause). Nemotron 560 ms was no better: +4.8 points, 21.4 % of words deleted, and NVIDIA Open Model License. Sliding-window Ultra (CC-BY-4.0) at 11 s chunks matched batch accuracy. 09 verification already found Unified no better than Ultra on dictation clips. |
| 04 and 09: Apple SpeechTranscriber is a credible zero-download fallback (tied with Ultra on LibriSpeech) | On spontaneous telephone speech it was 3.7 points worse than Ultra, and it ignores contextual strings, so it cannot take a personal dictionary. It stays a fallback, not a peer. |
| 04: custom vocabulary "Earnings22 KWS vocab precision 99.3 %, recall 85.2 %" (vendor) | Those numbers come from an oracle per-clip vocabulary and count acoustic detections as recall (source-verified). Realistic measurement: 82 % transcript recall of spoken names, 17 % of replacements wrong, and on ordinary speech an unrelated 50-term dictionary changed 7 % of utterances, all wrongly (A2). |
| 03: echo on speakers is "the hard unsolved problem"; LocalVQE beta is a "spike candidate" | Partly resolved: both LocalVQE and WebRTC AEC3 remove about 99 % of leaked far-end words offline. LocalVQE kept more near-end speech on AEC-Challenge clips it was tuned on (D1); AEC3 kept more on the AMI echo simulation (D2). The choice needs real MacBook recordings. VPIO remains unmeasured (D3). |
| Diarization DERs vendor-measured on different chips and scoring rules | Re-measured on the M4 Max with both scoring rules (C). The vendor's lenient offline numbers reproduce (11.9 % here vs 12.0 % vendor, same four meetings). On the remote track the offline pipeline is best; Sortformer misses a quarter of the speech. |
| License policy (04 open question 5: CC-BY only vs NVIDIA OML vs OpenMDW) | Not decided here, but the dictation and meeting recommendations above need **only CC-BY-4.0 and Apache-2.0 weights** (Ultra, v2, parakeet-ctc-110m, community-1, Sortformer v2 if needed, LocalVQE). NVIDIA OML enters only if Halo picks Nemotron, Unified, or Sortformer v2.1. |
| Fluid Speech Pro as an A/B candidate (02, 04) | Not tested: it needs a FluidAudio fork (02 and 04 verifications). |

## F. Recommendations for Halo

Dictation:

1. **Ship FluidAudio Parakeet Ultra (int8) as the only multilingual dictation model; drop v3 from the defaults and from
   any silent fallback.** If Ultra fails to load, fall back to v2 for English or to Apple SpeechTranscriber, and say so
   in the UI. Track FluidAudio's int8 `Encoder_v2` for v3 (`--encoder-precision int8-v2`, untested here) before
   reconsidering v3. [H]
2. **Turn keyword boosting on only when the user has a dictionary, and make every replacement visible and one-click
   undoable** (an underline in the inserted text or in the floating bar's last-utterance view). Library-default
   thresholds wrongly changed 7 % of ordinary utterances (A2); start from `cbw 1, minSimilarity 0.6` (name recall 74 %
   vs 49 % without boosting, 1.4 % of ordinary utterances wrongly changed) and expose a per-term "always / ask / never"
   switch. Feed the dictionary to the cleanup LLM as well, which is the only path for
   non-ASCII terms (the CTC spotter cannot spell them). Re-measure on Halo's own dictation logs, with consent, before
   changing defaults. [H for the problem, M for the remedy]
3. **Prefer the built-in mic.** When the default input is Bluetooth, show a one-line hint and offer "use built-in
   mic for dictation" (Wispr's default). Keep the prepared-but-not-started input path from 02 and record the first
   300 ms after key-down so clipped onsets can be diagnosed. [M]
4. Budget about 20 ms of extra compute (CTC encoder plus rescoring) per dictation on top of ASR (A1), measured under
   load. [M]

Meetings:

5. **Post-meeting pass: FluidAudio batch Ultra with library defaults** (15 s windows, 2 s overlap, no mel-context,
   seam repair on), run separately on the Me track and the Them track. Do not lengthen windows, and do not VAD-chop
   clean tracks; switch the Me track to VAD-gated segments only when bleed is detected (it cut crosstalk insertions
   from 48 % to 9 %, B2). [H]
6. **Live captions:** sliding-window Ultra (`SlidingWindowAsrManager`, 11 s chunks with 2 s left and right context) is the
   only live path that matched batch accuracy and is CC-BY-4.0; its confirmed text lags by roughly the chunk plus right
   context (not measured), with volatile text in between. Avoid Parakeet Unified streaming for meetings until FluidAudio
   #1194 is fixed; Nemotron 560 ms was no better (+4.8 points) and adds an NVIDIA licence. Always replace live text with
   the post-meeting batch transcript. [M]
7. **Diarization:** run the offline community-1 pipeline on the Them track after the meeting, with overlap kept (the
   default since #1049). Use a streaming diarizer only for live labels and replace them afterwards. [M, see C]
8. **Echo:** detect the output route. On headphones, no AEC. On built-in or external speakers, record the raw mic plus
   the process-tap track, and run an AEC with the tap as reference before ASR of the Me track: LocalVQE if it holds up on
   real MacBook recordings (protocol in G), otherwise WebRTC AEC3. Do not rely on VPIO until the G protocol shows it
   cancels another process's audio, because it also ducks the call by at least 8 dB (anarlog) with no off switch. Keep
   the raw mic audio so a better canceller can re-process old meetings. [M]
9. Keep a regression benchmark in the repo built from this report: Earnings-22 contextual (dictation and names), AMI
   utterances with a fixed dictionary (over-firing), AMI Mix-Headset and two-track (long-form), and AEC-Challenge mini
   (echo). Gate model or setting changes on paired differences. [H]

## G. Still unmeasured

| Not measured | Why | What it would take |
|---|---|---|
| Real dictation through the built-in mic and through AirPods (HFP) | No human speaker; AirPods not connected (`system_profiler`: all AirPods "Not Connected"); the Mac was muted | The 30-minute protocol below |
| Apple VPIO echo suppression of another process's audio, and its ducking in dB | Needs audible playback; output was muted at volume 0 and was left alone | Same protocol, part 2 |
| Real double-talk on a MacBook (user talking over the call) | Needs a person | Same protocol, part 2 |
| A recorded Zoom or Meet call | No call available; AMI two-track is the stand-in | Record one internal call with consent, both tracks |
| Fluid Speech Pro, Parakeet Redux, Phonon-2, v3 `int8-v2` encoder | Out of time; Fluid Speech Pro needs a FluidAudio fork (02 and 04 verifications) | Re-run `gapbench --mode kws` with each |
| Energy per hour of meeting for each path | No root for `powermetrics` | `sudo powermetrics --samplers ane_power,gpu_power` during the long-form jobs |

**30-minute protocol for the user** (closes the first three rows; everything else is already scripted):

1. Dictation prompts: write 40 sentences the way you really dictate (Slack replies, code review comments, emails),
   using 20 terms from your own work: product names, colleagues' names, code identifiers (`useEffect`, `kubectl`,
   `pgvector`). Save the term list as a dictionary file.
2. Record each prompt once on the built-in mic and once on AirPods (press record, wait about 1 s, speak), 16 kHz mono WAV.
   Keep the first 300 ms after pressing record to see onset clipping. QuickTime or
   `ffmpeg -f avfoundation -i ":0" -ar 16000 -ac 1 out.wav` (device index from `-list_devices true`).
3. Score with the same harness: `gapbench --mode kws` (Ultra, v2) with your dictionary as the file vocabulary, and
   `applesa2` for Apple. Compare: WER, term recall, clips changed by boosting, and words lost at the start of the clip.
4. Echo (part 2, built-in speakers at your normal call volume): play 60 s of `ES2004a.remote_gated.wav` with `afplay`
   (another process, like Zoom) while recording (a) the raw mic with ffmpeg and (b) the mic through a 30-line
   `AVAudioEngine` program with `inputNode.setVoiceProcessingEnabled(true)` and ducking set to Min, advanced off.
   Run once silent and once reading a paragraph aloud. Echo suppression = level of the far-end-only regions in (b)
   versus (a); ducking = level of the playback in the raw recording while (b) runs versus while it does not; double-talk
   = Ultra WER of your paragraph in (b), in LocalVQE(a, reference), and in AEC3(a, reference).

## H. Proposed CLAUDE.md and README lines

The relayed user request asks for a CLAUDE.md and a README.md that are always up to date. This research step only writes
this report, so it does not create them; these are the lines this report contributes for whoever owns those files.

For **CLAUDE.md** (rules for agents working on Halo):

- Dictation ASR default is FluidAudio Parakeet **Ultra** (int8 encoder). Do not make Parakeet v3 (6-bit Core ML) the
  default or the silent fallback: it truncated 4.5 % of real spontaneous clips in
  `docs/research/gap-real-audio-meeting-quality.md`. English-only fallback is v2.
- Keyword boosting: build the vocabulary from the user's dictionary only; default to `cbw 1, minSimilarity 0.6`, not
  the library defaults; never auto-apply replacements without a visible, undoable highlight. The CTC spotter
  vocabulary is ASCII-only; route non-ASCII dictionary terms to the text cleanup step instead.
- Long-form meeting transcription uses FluidAudio's batch path with its default 15 s windows, per track (Me and Them
  separately). Do not raise the window, do not pre-segment clean tracks with VAD (only a Me track with detected bleed),
  and do not turn mel-context on for Ultra without re-running the AMI benchmark.
- On speakers, the Me track must go through an echo canceller with the process-tap track as reference before ASR;
  without it, remote speech is transcribed as the user's.
- Any change to ASR, diarization or AEC settings must re-run the gap benchmark (`gapbench`, `score_long.py`,
  `score_diar.py`) and report the paired difference, not a single WER.
- Every latency number must state machine load; accuracy and latency come from separate runs.

For **README.md** (user-facing facts):

- Halo works best with the built-in microphone or a wired mic. Bluetooth headsets such as AirPods switch to a
  hands-free mode while the mic is open, can clip the first words, and lower music quality.
- On laptop speakers, Halo cancels the call's echo from your microphone track itself; on headphones no echo
  cancellation is needed.
- Custom words (names, jargon) improve recognition of English spellings; names with accented or non-Latin characters
  are handled by the text cleanup step instead.

## Reproduce

Everything lives in one scratch directory (`$G` below,
`/private/tmp/claude-501/-Users-cameronkeith--paradev-projects-notwsprflow/a7855bd6-8353-4468-90d0-3370ca59e796/scratchpad/bench/gap-real-audio-meeting-quality`),
next to report 09's `bench` folder (`$B`). Scratch is wiped on reboot; the scripts are small and listed here so they can
be recreated. Downloaded data sits in `$G/data` and is only read by scripts kept in `$G/scripts`; Python runs with `-I`.

```bash
# Environment
export CFFIXED_USER_HOME=$G/home          # FluidAudio model caches go to $G/home/Library/Application Support/FluidAudio
uv venv --python 3.12 $G/venv && VIRTUAL_ENV=$G/venv uv pip install --python $G/venv/bin/python \
  pyannote.metrics==3.2.1 jiwer whisper-normalizer soundfile numpy scipy pyarrow pandas livekit==1.3.0
# Harness: Swift package depending on FluidAudio v0.18.5 (path dependency, traits: [])
(cd $G/scripts/gapbench && swift build -c release)      # modes: kws, long (batch | vadseg), stream (variant)

# Data
curl -L -o $G/data/earn/test.parquet https://huggingface.co/datasets/argmaxinc/contextual-earnings22/resolve/main/data/test-00000-of-00001.parquet
python -I scripts/prep_earn.py data/earn/test.parquet data/earnsub          # 6 clips per call, seed 0 -> 266 clips
for m in ES2004a IS1009a TS3003a EN2002a; do curl -L -O https://huggingface.co/datasets/FluidInference/ami-corpus-mirror/resolve/main/sdm/$m.Mix-Headset.wav; done
# headsets: https://groups.inf.ed.ac.uk/ami/AMICorpusMirror//amicorpus/<M>/audio/<M>.Headset-<0..3>.wav (one connection at a time; the mirror 503s on parallel requests)
# words: ami_public_manual_1.6.2.zip ; RTTM and UEM: github.com/pyannote/AMI-diarization-setup only_words/rttms/test, uems/test
python -I scripts/ami_refs.py data/amiann data/ami_words.json
python -I scripts/ami_tracks.py $G ES2004a IS1009a EN2002a                 # Me / Them tracks, gated and raw, refs, remote RTTM
python -I scripts/ami_utts.py $G ES2004a IS1009a EN2002a                   # 356 dictation-length utterances
scripts/codec.sh in.wav DIR   # afconvert aace@24000 32 kb/s; ffmpeg sbc -msbc 1; ffmpeg 300-3400 Hz, 8 kHz mu-law (simulations)
python -I scripts/echo_sim.py $G ES2004a,IS1009a,EN2002a 0,10             # simulated speaker echo at SER 0 and +10 dB

# Dictation (A1, A2)
gapbench --mode kws --version ultra|v3|v2 --models $B/models/fluidaudio --ctc $CTC --list list.tsv --out out.json
applesa2 --list apple.tsv [--context 1] [--module dictation] --out out.json
python -I $B/scripts/bench_py.py --engine parakeet --model mlx-community/parakeet-tdt-0.6b-v3 --list l.txt --repeats 1 --out o.json
python -I scripts/score_kws.py $G ; python -I scripts/score_amiutt.py $G

# Long-form (B)
gapbench --mode long --sub batch --version ultra [--mel 1] --list l.txt --out o.json
gapbench --mode long --sub vadseg [--maxseg 8] --version ultra --list l.txt --out o.json
fluidaudiocli transcribe f.wav --streaming --model-version ultra --chunk-seconds 11|5 --output-json o.json
gapbench --mode stream --variant parakeet-unified-2080ms|parakeet-unified-320ms|nemotron-560ms --feed 0.16 --list l.txt --out o.json
applesa2 --list l.tsv --chunk-sec 1 --out o.json
python -I $B/scripts/bench_py.py --engine parakeet --model selcukkubur/parakeet-ultra-mlx --chunk 30|120 ...
python -I scripts/score_long.py $G mix ; python -I scripts/score_tracks.py $G tracks|tracksraw ; python -I scripts/score_echo.py $G batch-ultra

# Diarization (C)
fluidaudiocli process f.wav --mode offline --output o.json
fluidaudiocli sortformer f.wav --config balanced|high --output o.json
fluidaudiocli lseend f.wav --variant ami --output o.json
python -I scripts/score_diar.py $G

# Echo (D)
python -I scripts/aec3_all.py data/aec/aec-synthetic-mini data/aecout       # LiveKit APM: echo_cancellation, high_pass, [noise_suppression]
fluidaudiocli enhance mic.wav --reference lpb.wav --output out.wav         # LocalVQE v1.3, 256 ms chunks
python -I scripts/score_aec.py $G
```

Core of the boosting harness (Swift, abridged), which is the same public path a Halo dictation pipeline would call:

```swift
let models = try await AsrModels.load(from: modelDir, version: .ultra)
let asr = AsrManager(config: ASRConfig(tdtConfig: TdtConfig(blankId: AsrModelVersion.ultra.blankId),
                                       encoderHiddenSize: AsrModelVersion.ultra.encoderHiddenSize, melChunkContext: mel))
try await asr.loadModels(models)
let ctc = try await CtcModels.downloadAndLoad(to: ctcDir, variant: .ctc110m)
var state = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
let result = try await asr.transcribe(samples, decoderState: &state)            // timed: ASR
let session = try await VocabularyBoostingSession(
    vocabulary: CustomVocabularyContext(terms: terms.map { CustomVocabularyTerm(text: $0) }), ctcModels: ctc)
let out = await session.rescore(text: result.text, tokenTimings: result.tokenTimings ?? [], audioSamples: samples) // timed
let text = out?.text ?? result.text
```

## Sources

Versions and dates were read on 2026-11-30 from GitHub (`gh api`), Hugging Face (`/api/models`, `/api/datasets`) and PyPI.

- FluidAudio v0.18.5 (tag 2026-11-29, commit 84f3724), Apache-2.0: https://github.com/FluidInference/FluidAudio ;
  `Documentation/ASR/LongTranscription.md`, `Documentation/ASR/CustomVocabulary.md`, `Documentation/Benchmarks.md`,
  `Documentation/Diarization/BenchmarkAMISubset.md`, `Documentation/Diarization/LS-EEND.md`, `Documentation/Diarization/Sortformer.md`,
  `Documentation/Enhancement/LocalVQE.md`, `Sources/FluidAudioCLI/Commands/ASR/Parakeet/SlidingWindow/CtcEarningsBenchmark.swift`,
  `Sources/FluidAudio/ASR/Parakeet/AsrTypes.swift` (mel-context default) at that tag.
- FluidAudio issues: #760 (closed 2026-08-19), #909 (closed 2026-09-11), #967 (2026-09-26), #1074 (closed 2026-10-30),
  #1151 (open, 2026-11-11), #1180 (open, 2026-11-20), #1194 (open, 2026-11-25): https://github.com/FluidInference/FluidAudio/issues
- Models: https://huggingface.co/FluidInference/parakeet-ultra-coreml ; https://huggingface.co/moondream/parakeet-ultra (CC-BY-4.0, 2026-09-22);
  https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3 ; https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2 ;
  https://huggingface.co/FluidInference/parakeet-unified-en-0.6b-coreml ; https://huggingface.co/nvidia/nemotron-speech-streaming-en-0.6b
  (NVIDIA Open Model License, 2025-12-17) and https://huggingface.co/FluidInference/nemotron-speech-streaming-en-0.6b-coreml ;
  https://huggingface.co/FluidInference/parakeet-ctc-110m-coreml (CC-BY-4.0) ; https://huggingface.co/selcukkubur/parakeet-ultra-mlx
- Diarization: https://huggingface.co/pyannote/speaker-diarization-community-1 (CC-BY-4.0, 2025-04-15);
  https://huggingface.co/FluidInference/speaker-diarization-coreml ("scoped-cc-by-4.0");
  https://huggingface.co/nvidia/diar_streaming_sortformer_4spk-v2.1 (NVIDIA Open Model License, 2025-10-22);
  https://huggingface.co/nvidia/diar_streaming_sortformer_4spk-v2 (CC-BY-4.0, 2025-06-04);
  https://huggingface.co/FluidInference/diar-streaming-sortformer-coreml (tagged CC-BY-4.0, ships v2 and v2.1 conversions);
  https://github.com/Audio-WestlakeU/FS-EEND (LS-EEND code; `LS-EEND/LICENSE` MIT added 2025-12-12, commit c330a98c; issue #28);
  https://huggingface.co/FluidInference/ls-eend-coreml (tagged MIT, 2026-03-15)
- Echo: https://github.com/localai-org/LocalVQE (Apache-2.0, created 2026-04-18) ; https://huggingface.co/LocalAI-io/LocalVQE ;
  https://huggingface.co/FluidInference/localvqe-coreml ; https://huggingface.co/datasets/FluidInference/aec-challenge-synthetic-mini ;
  https://github.com/microsoft/AEC-Challenge ; livekit 1.3.0 (PyPI, 2026-11-16) https://github.com/livekit/python-sdks (Apache-2.0) ;
  https://github.com/breizhn/DTLN-aec (MIT) ; https://github.com/fastrepl/anarlog/tree/main/tools/meeting-capture ;
  Apple WWDC23 session 10235 https://developer.apple.com/videos/play/wwdc2023/10235/ ; macOS 26 SDK headers
  `AVFAudio/AVAudioIONode.h`, `AudioToolbox/AudioUnitProperties.h`, `AVFAudio/AVAudioSessionTypes.h`, `AVFoundation/AVCaptureSession.h`.
- Bluetooth: https://developer.apple.com/forums/thread/770232 ; https://www.apple.com/newsroom/2025/06/airpods-now-more-versatile-with-studio-quality-audio-recording-and-camera-remote/ ;
  https://docs.wisprflow.ai/articles/3566082841-fix-missing-first-words-in-transcriptions ; https://wisprflow.ai/post/transcription-quality (2026-01-14)
- Data: AMI corpus (CC-BY-4.0) https://groups.inf.ed.ac.uk/ami/corpus/ and https://huggingface.co/datasets/FluidInference/ami-corpus-mirror ;
  https://github.com/pyannote/AMI-diarization-setup ; Earnings-22 https://arxiv.org/abs/2203.15591 ;
  https://huggingface.co/datasets/argmaxinc/contextual-earnings22
- Tools: jiwer 4.0.0, whisper-normalizer 1.0.1, pyannote.metrics 3.2.1, parakeet-mlx 0.8.0 (PyPI 2026-11-28), ffmpeg 7.1.1, macOS `afconvert`.
