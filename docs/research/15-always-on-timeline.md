# 15. Always-on capture and the timeline

**Research proposal, December 2026.** A person who opts into background recording should be able to answer two questions about any part of their day. What did Halo hear, and what did it keep? The proposed source has three visible states, Recording, Paused with a reason, and Off. Dictation continues to use its own gestures and writes to the selected destination. Background speech belongs to the local library.

## Capture and forgetting

One microphone input would feed separate readers for dictation, background transcription and the microphone track of a meeting. Dictation has priority. A recorded meeting takes ownership of its interval so the library can link the meeting once. Sleep, device loss and permission loss create visible gaps. Quiet audio and a disconnected microphone have different meanings in the coverage record.

The owner can pause immediately or select a time range to forget. The confirmation shows the exact interval. Recent material settles in `Staging/alwayson.db`, a SQLCipher file under the same key hierarchy as `halo.db`, excluded from Time Machine until it settles. Settled heard text is backed up unless the owner turns that off. Audio frames and their minute keys stay excluded from Time Machine. Forget must remove the recording keys, transcript, search entries, derived titles, summaries and cached answers that cite the interval. Existing exports and backups need an explicit explanation of what Halo can still erase. A speaker label expresses uncertainty. Even a confident label cannot authorize an action. Background speech may supply cited evidence when the owner asks a question.

## Reading a day

Home's Timeline presents a chronological ledger. Calendar opens at Year, Month, Week or Day. Higher levels use aggregates. Selecting a day opens its coverage, episodes, meetings and dictations. Selecting a moment shows its source and timestamp. Recording time measures coverage, speech heard measures detected speech, and "You spoke" depends on an optional speaker profile. A gap cannot count as silence. Calendar, Timeline, Graph and Ask share the Lens range, mode, people, tags and query. Kinds and sources stay per surface, so a person can follow the same question between views.

## Delivery and verification

| Proposed change | Acceptance evidence |
|---|---|
| Shared capture hub | Compare dictation latency and first-phoneme recall with background capture on and off. Exercise input changes and sleep/wake. |
| Time views | Backfill existing items without duplicates. Verify rollups against source rows after edits, deletion and daylight-saving transitions. |
| Always-on source | Verify visible recording state, actual microphone release on pause when no other reader is active, explicit gaps and crash-safe forgetting across derived stores. Measure sustained power on base hardware. |
| Optional speaker labels | Measure attribution on mixed voices and media. Preserve uncertain labels and test that attributed speech cannot initiate tool actions. |

The research used synthetic deletion and calendar workloads and a sleep-assertion probe. These exercises do not establish production deletion guarantees, microphone power consumption or diarization accuracy. The original audit ledger records rounds one and two. Its stated third round lacks a complete reconciliation record. Verify unresolved claims before promoting this design into implementation requirements.

## Future connected devices and local learning

A later proposal could let the owner pair a device and explicitly select which sources it contributes. The laptop would hold the authoritative history. Each item would retain its originating device, source, event time and stable identifier. An offline device would show an unknown interval until synchronization. Repeated delivery would update the same item. Revocation would stop future imports, with a separate choice about existing material.

Begin evaluation with local retrieval of owner-approved corrections and preferences. Keep their provenance, provide a way to inspect and remove them, and test that deletion survives an offline device reconnecting. Training model weights is a separate research question because removing a source from an index and removing its influence from trained weights require different evidence. Pairing, synchronization and learning remain future proposals.

Related research covers the [local graph and writing agent](14-second-brain.md) and [local data protection](gap-local-data-protection.md).
