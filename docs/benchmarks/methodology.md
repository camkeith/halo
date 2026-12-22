---
title: How Halo is measured
updated: 2026-12-22
---

## What is measured

Halo turns speech into text on your Mac. The benchmark measures how many words that step gets wrong, as the word error rate: the words a transcript adds, drops or changes, divided by the words in the reference, after both sides are normalized the same way. Lower is better.

Every figure on this page comes from one run of Halo's own pipeline on one Mac, read from the results file at the end of this page. The page shows each figure with the date, the Mac and the commands that produced it, so anyone with a Mac and the same files can run it again.

The fair comparison is per set. A published score and a Halo score can stand side by side only when both use the same public recordings, the same reference text, the same normalizer and the same way of counting errors. That holds for the four public English sets below, each scored the way the Open ASR Leaderboard scores it, so each set gets its own row. The local score report also gives Halo's own "mean of four public sets," weighting each set equally. That figure is never compared with the leaderboard's nine-set average.

## Dictation-length speech comes first

Dictation is Halo's core job, and none of the four public sets is dictation as such: they are meetings, earnings calls, conversation and speeches. The first figure therefore pools every clip of 15 seconds or less from the meeting, Indian English and parliament sets, which is the length a dictation takes and the length Halo transcribes in one pass. It is Halo's own figure and is not compared with any published score. The earnings calls are left out of it, because that set is scored per call, not per clip.

## The sets

Each set is named by its Hugging Face dataset repository and the revision Halo pins. No audio or transcript is copied into Halo or onto this site; only the counts and rates are published.

- **Meetings (AMI).** Far-field meeting microphones. Repository `hf-audio/open-asr-leaderboard`, folder `ami_cleaned`, revision `de79e57adf9983993bcc72586d7313460825f5eb`. License CC BY 4.0. Attribution: the AMI Meeting Corpus, University of Edinburgh and partners; the cleaned test split from the Open ASR Leaderboard on Hugging Face.
- **Earnings calls (Earnings-22).** Phone-quality company earnings calls, cut into chunks. Repository `ArtificialAnalysis/Earnings22-Cleaned-AA-chunked`, revision `27f7d0056d593231974a752ce03c1e965da69b3f`, with the call references from `ArtificialAnalysis/Earnings22-Cleaned-AA`, revision `5999936ee3d8d3cde160e3c65a8cc6ff5b7c5276`. License Apache License 2.0 on both dataset cards, derived from Rev's Earnings-22 (CC BY-SA 4.0). Attribution: Earnings-22, Rev.com; cleaned references and chunks by Artificial Analysis.
- **Indian English (Voice Arena Monsoon).** Indian-English conversation. Repository `VoiceArena/MonsoonASR-Open-ASR-leaderboard-en-IN`, revision `bc1da7b42ef6e2853123c97bf6d22067e4802d11`. License CC BY 4.0. Attribution: the MonsoonASR Indian-English test set, Voice Arena.
- **European Parliament (VoxPopuli).** Parliament speeches. Repository `hf-audio/open-asr-leaderboard`, folder `voxpopuli_cleaned_aa`, revision `de79e57adf9983993bcc72586d7313460825f5eb`. License CC0 for the VoxPopuli transcribed data. Attribution: VoxPopuli, Meta AI; cleaned references by Artificial Analysis, from the Open ASR Leaderboard on Hugging Face.

Every file is listed with its size and SHA-256 in `Evals/asr-bench/pins.json` in Halo's repository (Source on GitHub, at the foot of this page), which also holds each source's full address. The download step checks every file against that list and stops on any difference. Only sets whose license allows a commercial product to publish its score are used, and the publish step refuses any other.

## The pipeline

The benchmark drives the same code the speech service runs inside Halo, in one process on the Mac, with no network use:

- **Speech recognition.** Parakeet Ultra (`FluidInference/parakeet-ultra-coreml`, revision `95eaa59a39d4394f047a4dc5cce480388a60d1b6`), 8-bit weights in Core ML, run through FluidAudio 0.18.5 on the CPU and the Neural Engine. The audio is fed in tenth-of-a-second pieces at 16 kHz, as a dictation is. A clip of 15 seconds or less is transcribed in one pass; a longer clip goes through the sliding window Halo uses for long dictations, in 11 second chunks with 2 seconds of context.
- **Cleanup.** s1-mini, a small language model quantized to Q4_K_M (revision `34add00a48a2e5d24e5a4ee5405a99620a3a240c`), running on the CPU, with Halo's shipped cleanup defaults. As in a dictation, a transcript of more than 40 words takes Halo's cleanup rules instead of the model, and a model answer that fails Halo's output guard is replaced by the rules. The casing and spacing pass runs last.

## Before and after cleanup

Each recording is scored twice, by clip for most sets and by whole call for Earnings-22.

- **Before cleanup** is Parakeet's words as the speech model wrote them. It is the like-for-like figure: the published leaderboard scores the speech model alone, so this is the one placed next to it, and the one on the features page.
- **After cleanup** is close to what Halo would type, with one difference. In a dictation the cleanup model has 250 milliseconds to answer, and a later answer is replaced by the rules. The benchmark lifts that deadline to 10,000 milliseconds, so it measures what the model writes rather than how busy the Mac was. When the run was timed, the tables give the number of model answers that took longer than 250 milliseconds, which in a dictation would have been answered by the rules.

The figure after cleanup can be higher than the one before it without any change in meaning. The references keep repeated words, false starts and self-corrections, and the normalizer removes only a short list of fillers such as "um". Cleanup removes the rest, and each removed word counts as an error. The detailed report that `make bench` writes splits the difference by route: the model, the rules, or no cleanup.

The detailed report lists clip IDs where model cleanup raises the word error rate by more than 20 points. Earnings-22 is not in that list because its reference transcripts cover whole calls, not individual clips. The report still shows how each cleanup route changes word error rate when scored against those whole-call transcripts.

## Normalizer and scoring

Both the reference and Halo's transcript go through the Open ASR Leaderboard's English text normalizer, which comes from Whisper's English normalizer: lower case, punctuation removed, numbers and currency written in digits, British spellings made American, and fillers dropped. Halo keeps an unmodified copy of `normalizer.py` and `english_abbreviations.py` from the repository `huggingface/open_asr_leaderboard`, folder `normalizer`, commit `4ac5ee1cc95ebfd61a942596578dab3b3b7e0a4f`, under the Apache License 2.0, with a check that fails if either file changes.

Errors are counted the way the leaderboard counts them: a word alignment with equal costs for an added, dropped or changed word, where two words that join into one ("white paper" and "whitepaper") count as a match. Halo's scorer is a port of the compound-aware edit distance in kaldialign 0.12.0, and a parity test proves that it and the copied normalizer give exactly the upstream results on several hundred test strings and word pairs. A set's rate is its total errors divided by its total reference words, not a mean of per-clip rates. For the earnings calls, each call's chunk transcripts are joined in order and scored against the whole call's reference, as the leaderboard does. A clip whose normalized reference is empty is not scored, also as the leaderboard does.

The scorer runs on the Python that ships with macOS, 3.9.6, whose Unicode tables are version 13.0.0; the leaderboard scores on a newer Python. Lower casing and symbol handling depend on those tables, so the scorer counts every character in a reference or transcript that its tables do not know and prints that count in its report, and the results file records both versions.

## Hardware, power and load

The results file records the Mac's model, chip, memory, macOS version and build, the power source, and the load average at the start and end of every set. The sets run one at a time with lowered priority.

The word error rate does not depend on how busy the Mac is: the same audio gives the same words. Speed does. A speed figure, the seconds of audio transcribed per second of work, is published only from a run on a Mac that was not under heavy load. When a run was made under load, the tables show the error rates and no speed figure.

## Words from your own dictionary

Halo lets you save the words it keeps getting wrong: names, products, the words of your work. The dictionary
benchmark asks what a thousand saved words are worth. It uses the 100 contextual clips of the same earnings calls,
each with the names its call uses, from the repository `argmaxinc/contextual-earnings22` at revision
`59d7f94771cc197984d8038e494c83abeff87282` (CC BY-SA 4.0; Earnings-22 by Rev.com, with the contextual keyword lists
by Argmax).

One dictionary of exactly 1,000 saved terms is built once from that split and its drawing is fixed, so the test can
be run again: the 100 real names these nine calls use, and then terms drawn from the words of those names, two words
each from two different names. A drawn term is never one of the listed names and never appears in what anyone said,
though a pair of words can still happen to be somebody's name. The drawn terms are there to make the
dictionary a thousand terms long, because length is what matters to the parts being measured: Halo sends at most 50
saved terms to the speech model per dictation, and the rest of the dictionary is matched afterwards. When the table
is published, the page names both counts beside it. The drawn terms are never counted as a name anyone said.

Each spoken name is called hard when the speech model alone did not write it and easy when it did, so the table
reads: names the model missed that the dictionary recovers, and names it already wrote that survive. A wrong name is
one of the calls' real names appearing where nobody said it, counted per 1,000 words of reference text. Two
dictionaries are scored, the same terms with two histories: one just saved, with no word used yet, and one whose
names have been used recently, because Halo chooses which 50 terms to send by what you use.

The clips are spontaneous earnings calls, not one person's dictation, and the saved names are theirs. The figure
shows what a large dictionary does to a transcript, not how much it helps one person.

## End of speech to text

When it is published, the latency figure is the time from the end of speech to the text being typed and checked in TextEdit, which takes Halo's direct write route, through the speech service, cleanup and insertion, on an idle Mac that is plugged in. Each of three spoken sentences, of about 3, 6 and 10 seconds, is run 30 times; the page gives the typical time (the median) and the time the slowest 1 in 20 trials exceed. The audio comes from a file, so the microphone's own buffering and Halo's capture path are not in the figure.

## Repeat it

On a Mac with the Xcode version the repository names, `uv` installed, and Parakeet Ultra and s1-mini installed by Halo:

- Run `make build` once to prepare the guarded package cache. Use the same Xcode and `DERIVED` setting for the benchmark.
- `make bench-data` downloads the four sets from huggingface.co, about 4 GB into the shared Hugging Face cache, checks each file, and prepares about 2 GB of clips under `build/bench/`. It announces the download before starting.
- `make bench BENCH_SETS=voxpopuli-cleaned BENCH_RUN=base` transcribes and cleans one set and scores the run so far; run it once for each of `ami-cleaned`, `earnings22-chunked`, `monsoon-en-in` and `voxpopuli-cleaned` with the same run name.
- `make bench-publish RUN=base` writes the results file this page is built from. It refuses a run that is missing a set, was capped, mixes versions, or uses a set whose license does not allow publishing. `TERMS=<report>` adds the dictionary figures from the term-recall harness in `Evals/personalization`, and refuses anything but a whole run of 100 clips against the committed 1,000-term drawing.
- `make bench-check` runs the scorer's own tests offline.

The full guide is `Evals/asr-bench/README.md` in the repository.

## The published score for the same model

The leaderboard publishes a row for Parakeet Ultra, the model Halo runs, and the tables place it next to Halo's figure before cleanup, with its version and the date it was read. It is the same model weights in a different implementation on other hardware: the reference software on a data-center graphics card, in 16 or 32 bit floating point, transcribing each clip of up to 30 seconds in one pass. Halo runs 8-bit weights on the Neural Engine of a Mac and switches to the sliding window after 15 seconds, as a long dictation does. A difference between the two is a difference of implementation, and the tables write it in words. The leaderboard's speed figure comes from a data-center graphics card transcribing many clips at once, so it is never compared with Halo's.

## What this does not measure

- The leaderboard's average over nine sets. Two of those sets are private, and three are licensed for non-commercial use only (GigaSpeech, SPGISpeech and the noisy URGENT set), so Halo runs the four public ones and reports each on its own.
- Scores on private recordings of real users' dictations, or figures drawn from usage data. They cannot be repeated by anyone else.
- Languages other than English.
- Long recordings such as whole meetings, and speaker labels.
- How much a personal dictionary helps one person over weeks of their own dictation. When it is published, the dictionary figure is measured on other people's earnings calls, with their names.
- In the latency figure, the microphone's buffering and Halo's capture path.

## Raw results

The tables above are generated from one file, served unchanged at [/benchmarks/results.json](/benchmarks/results.json). It holds only numbers, versions, revisions and dates, never a transcript.
