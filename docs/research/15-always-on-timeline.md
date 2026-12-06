# 15. Always-on capture and the timeline

**Research proposal, December 2026.** A person who opts into background recording should be able to answer two questions about any part of their day. What did Halo hear, and what did it keep? The proposed source has three visible states, Recording, Paused with a reason, and Off. Dictation continues to use its own gestures and writes to the selected destination. Background speech belongs to the local library.

## Capture and forgetting

One microphone input would feed separate readers for dictation, background transcription and the microphone track of a meeting. Dictation has priority. While a meeting records, that session replaces the standing capture for the interval. A lock, display sleep, or an away pause leaves a classed gap, and a crash leaves an Off span. Every covered span has a reason, including Not kept.

The owner can pause immediately or select a time range to forget. The confirmation shows the exact interval. Recent material settles in `Staging/alwayson.db`, a SQLCipher file under the same key hierarchy as `halo.db`, excluded from Time Machine until it settles. Settled heard text is backed up unless the owner turns that off. Audio frames and their minute keys stay excluded from Time Machine. Forget must remove the recording keys, transcript, search entries, derived titles, summaries and cached answers that cite the interval. Existing exports and backups need an explicit explanation of what Halo can still erase. A speaker label expresses uncertainty. Even a confident label cannot authorize an action. Heard chunks supply cited evidence in search and Ask auto-context only after G1-heard.

## Reading a day

Home's Timeline presents cue rows and folds the rest of the day. Calendar opens at Year, Month, Week or Day, and shows everything recorded or done, with one label per kind. Selecting a day opens the day ledger, including a coverage lane on days always-on was on. Selecting an item opens its Moment. Recording time measures coverage, speech heard measures detected speech, and "You spoke" depends on the optional owner voice profile and stays hidden until the speaker-label acceptance passes. A classed gap, including Not kept, Asleep or Off, does not count as silence. Calendar, Timeline, Graph and Ask share the Lens range, mode, people, tags and query. Kinds and sources stay per surface, so a person can follow the same question between views.

## Delivery and verification

| Proposed change | Acceptance evidence |
|---|---|
| Shared capture hub | Compare dictation latency and first-phoneme recall with background capture on and off. Exercise input changes and sleep/wake. |
| Time views | Backfill existing items without duplicates. Verify rollups against source rows after edits, deletion and daylight-saving transitions. |
| Always-on source | Verify visible recording state, actual microphone release on pause when no other reader is active, explicit gaps and crash-safe forgetting across derived stores. Measure sustained power on base hardware. |
| Optional speaker labels | Measure attribution on mixed voices and media. Preserve uncertain labels and test that attributed speech cannot initiate tool actions. |

Production deletion guarantees, microphone power consumption and diarization accuracy remain unmeasured. D32, D33 and proposed changes 7a and 16a to 16c record the product shape. The acceptance rows above are required before those changes become implementation requirements.

## Future connected devices and local learning

A later proposal could let the owner pair a device and explicitly select which sources it contributes. The laptop would hold the authoritative history. Each item would retain its originating device, source, event time and stable identifier. An offline device would show an unknown interval until synchronization. Repeated delivery would update the same item. Revocation would stop future imports, with a separate choice about existing material.

Begin evaluation with local retrieval of owner-approved corrections and preferences. Keep their provenance, provide a way to inspect and remove them, and test that deletion survives an offline device reconnecting. Training model weights is a separate research question because removing a source from an index and removing its influence from trained weights require different evidence. Pairing, synchronization and learning remain future proposals.

Related research covers the [local graph and writing agent](14-second-brain.md) and [local data protection](gap-local-data-protection.md).
