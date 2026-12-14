# Proposal: fix-secure-field-history

## Why

Lead security fix, 2026-12-07: words dictated toward a password field must never be kept anywhere.

Halo already refuses to type into a password field (`AXSecureTextField`, synthesis section 2.8 item 2 and section 4.7, "Exclusions: password fields ... must"). When the field is secure at key-down, `DictationMachine` cancels on `secureFieldDetected`, and `DictationController.cancel` calls `historyEnded(keepingAudio: false)`, so the history journal is discarded. That path is correct.

The other path is not. When the field is secure only at release (the user clicked into a password field while holding Fn, or a hands-free session ends with the focus in a password field), `DictationController.deliver` on `develop` (f5c4f01):

1. captures the insertion target (`now`), which already says `isSecure`;
2. runs cleanup on the words (the s1-mini request in `HaloSpeech.xpc` sees them);
3. hands the raw and cleaned text to history (`historyTranscribed`, before insertion, not awaited), so the library writes the text into the `dictation` row next to its sealed audio;
4. stores the words as `LastTranscript` (`keep`), so Paste Last Transcript, Copy Last Transcript, the "as Spoken" alternates and the island's last-dictation row can show or reveal them;
5. only then calls `TextInserter.insert`, which refuses (`Route.refused`, `notInserted(.secureField)`), and history stores the row with outcome `held`.

So the one case where the user was most likely speaking a secret is the case Halo keeps in full. The notch island makes it worse: it maps every `notInserted` reason to "Couldn't type into <app>." with a Paste button and announces "copied instead", which is false for a password field and offers to paste the words again.

## What Changes

- **Refuse before anything sees the words.** `deliver` checks the target it just captured (and the key-down read, in case that read returned after release and the machine ignored it). When it is a secure field, the session settles `failed(notInserted(.secureField))` at once: no caret context, no cleanup request, no `historyTranscribed`, no `LastTranscript`, no insertion attempt, and `historyEnded(keepingAudio: false)` sends `discarded`, so the library's existing discard path (`LocalStore.discardDictation`, crypto-shredding the recording key, the row and the audio file) removes the journal. The same check runs again on the target re-read after a model request. It runs before the hands-free focus-change rule, so a hands-free session that ends in a password field is refused and discarded too.
- **Esc while listening is checked too.** Esc reads the focus at once, like a release, so a dictation cancelled in a password field is discarded instead of kept for Paste Last (design D15).
- **The context read's limits hold over a selection** (issue #196, design D16).
- **A backstop at the history boundary.** `DictationHistory` discards any session whose settled outcome is `notInserted(.secureField)` instead of storing it as `held`. No row with that outcome can be written by any caller of the sink.
- **Plain notice everywhere.** The floating bar, the status item notice and the notch island say "Not typed into a password field, and not kept." The refusal has its own catalog notice (`NoticeCatalog.d9()`, no Paste), announced once by `NoticeCenter` with the same words on whichever surface shows it. Onboarding's Any app step says "That's a password field, so Halo didn't type your words there or keep them."
- **Tests** for the key-down path through a real store, the release path (no row, no audio frames, no staging file, no `LastTranscript`, Paste Last and Copy Last do nothing for it, no cleanup request), the hands-free path, the post-model re-read, crash recovery around a secure-field discard, and logs that never contain the words.
- **Privacy Policy** (`docs/legal/privacy.md` and its app copy): sentences saying that words dictated toward a password field Halo can see are not typed and not kept, that Halo can see one only in an app it may type into, with the honest bound that a dictation cut off by a crash before Halo finishes it may be recovered like any other.
- **Synthesis:** a section 10 row (22b) and a clause on section 2.8 item 9, which this change overrides for password fields.
- **Docs:** README.md, CLAUDE.md, `Packages/HaloPlatform/CLAUDE.md`, `Packages/HaloData/CLAUDE.md`, `Packages/HaloUI/CLAUDE.md`.

## Out of scope

- **Rows already stored.** `DictationOutcomeCode` has one `held` code for every `notInserted` reason (focus changed, paused too long, interrupted, secure field); the reason was never stored. Older `held` rows cannot be told apart, so this change does not guess, migrate or delete them. Design D8 records this; the owner can delete any of them in Dictations.
- **Secure Event Input as a refusal signal** (gap-text-insertion-app-conformance section 7.3's second clause: Secure Input on, held by the frontmost app, focused element unreadable). The planner refuses on the subrole only today; that rule belongs to the insertion layer, not to this privacy fix.
- **The island's wording for the other `notInserted` reasons** ("copied instead" for a focus change is also inaccurate). Recorded for `improve-notch-island`.
- **Learning.** No learning, dictionary or style memory exists on `develop`. `add-personalization` (in flight) learns only from landed insertions; design D10 records the seam it must keep.
- A per-app exclusion list (banking apps, synthesis 4.7) and a custom web password field detector.
- **Password fields Halo cannot read.** With typing not granted, or Chosen apps only and an app that is not chosen, Halo reads no focused element, so it cannot detect a password field there; such a dictation is copied and kept like any other it could not type. The Privacy Policy, README.md and the synthesis promise the refusal only where Halo can see the field and say so (design R6).

## Impact

- Code: `Packages/HaloPlatform/Sources/HaloPlatform/Dictation/DictationController.swift` (`deliver`), `App/Dictations/DictationHistory.swift` (`settle`), `Packages/HaloUI/Sources/HaloUI/Island/{NoticeCatalog,DialCatalog}.swift`, `App/Island/IslandHost.swift` (the dial's last dictation), `App/Island/NotchFixtures.swift` (Debug only), `Packages/HaloUI/Sources/HaloUI/Onboarding/OnboardingViewState.swift`, `App/FloatingBar/FloatingBarFixtures.swift`, `App/WindowSnapshot.swift`.
- Tests: `DictationControllerTests` (HaloPlatform), `DictationHistoryTests` (AppTests), `DictationRecoveryStoreTests` (HaloData), `NoticeCatalogTests`, `NoticeCopyFitTests`, `DialCatalogTests`, `OnboardingViewStateTests` (HaloUI), `NoticeCenterTests`, `NotchPresentingTests`, `NotchInteractionTests`, `UndoAIEditFromNotchTests`, `AnywhereStepTests` (AppTests).
- Data: no schema change, no migration. `HaloData` code is unchanged; only tests and its guide.
- Legal: `docs/legal/privacy.md` and the byte copy `App/Resources/Legal/privacy.md` (lint guard 12, smoke check 16); the website renders the same file.
- Behaviour change: a hands-free dictation that ends with the focus in a password field was held (`focusChanged`, kept, Paste Last available); it is now refused and discarded (design D2, confirmed by the integration lead on 2026-12-08). This overrides synthesis 2.8 item 9 and four requirements of earlier unarchived changes for password fields only (design "Supersedes").
- Docs: `docs/research/00-synthesis.md` (row 22b, item 9 clause).
- Snapshots: two new registry entries (`floating-bar-secure-field`, `notch-notice-d9`), 4 more PNGs.
- Dependencies: none added or changed.
