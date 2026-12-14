# Spec Delta: secure-field-privacy

## Purpose

Defines what Halo does with a dictation whose target is a password field (`AXSecureTextField`): it is never typed, and its words and audio are never kept anywhere: not in the encrypted library, not as the last transcript, not in a log, and not in anything that learns. It also defines the notice the user sees and hears.

## ADDED Requirements

### Requirement: A dictation refused at a password field leaves no history
Halo SHALL discard, through the library's existing discard path, every dictation whose outcome is `notInserted(.secureField)`, whether the password field was detected at key-down or at release. No `dictation` row, `recording` row, search index entry, `Staging/` journal file or `Audio/` file for that session SHALL remain after the discard commits.

#### Scenario: Secure at key-down
- **WHEN** the user holds Fn while a password field has focus
- **THEN** the session is cancelled, the settled outcome is `failed(notInserted(.secureField))`, and the library holds no row and no audio file for that session

#### Scenario: Secure at release
- **WHEN** the user holds Fn in an ordinary text field, says "my secret phrase", clicks into a password field and releases Fn
- **THEN** nothing is typed, the settled outcome is `failed(notInserted(.secureField))` with the app's name, history receives `discarded` and never `transcribed` for that session, and the library holds no row, no audio frame and no staging file for it

#### Scenario: Discarded at key release
- **WHEN** the user releases Fn while a password field has focus and the words are still being transcribed
- **THEN** history receives `discarded` for that session before the transcription ends, so a quit or crash during the transcription leaves nothing for recovery

#### Scenario: Hands-free session that ends in a password field
- **WHEN** a hands-free dictation started in an ordinary field ends while a password field has focus
- **THEN** it is refused as `notInserted(.secureField)`, not held as `focusChanged`, and it is discarded like the push-to-talk case

#### Scenario: The field turns secure while cleanup runs
- **WHEN** the cleanup model was asked and the insertion target read again after it is a password field, whether another element took focus or the same field turned secure in place
- **THEN** the session is refused and discarded, and history never receives its text

#### Scenario: A password field during the second cleanup
- **WHEN** a push-to-talk dictation's focus moved to an ordinary field of another app during the model request, so its words are cleaned again with a second model request, and a password field has focus after that request
- **THEN** the session is refused as `notInserted(.secureField)` and discarded, nothing is typed, history never receives its text and the last transcript is unchanged

#### Scenario: A password field focused in Halo's own window after the release read
- **WHEN** a dictation is released toward an ordinary field in Halo's own window and a password field there has focus when the words are about to be written
- **THEN** the session is refused as `notInserted(.secureField)` and discarded, history never receives its text, and the last transcript is unchanged

#### Scenario: Esc before the release read
- **WHEN** a dictation was inserted with the words "first note", the next dictation starts in an ordinary field, the focus moves to a password field, the user releases Fn and presses Esc while the words are still being transcribed
- **THEN** the release target is still read, the session is refused as `notInserted(.secureField)` and discarded, no cleanup request is sent, the last outcome, the published settle and the notice say `notInserted(.secureField)` after the cancelled settle the Esc published, and the last transcript is still "first note" and is not marked cancelled

#### Scenario: Esc while still listening
- **WHEN** a dictation was inserted with the words "first note", a hands-free dictation starts in an ordinary field, the focus moves to a password field, and the user presses Esc before stopping it
- **THEN** the focus is read at the Esc, history receives `discarded` for that session before the transcription ends and never `transcribed` or `untranscribed`, no cleanup request is sent, the last outcome and the notice say `notInserted(.secureField)` after the cancelled settle the Esc published, and the last transcript is still "first note" and is not marked cancelled

#### Scenario: Transcription fails for a password field
- **WHEN** a dictation starts in a password field, the key-down field read returns only after release (or after Esc), and transcription then fails
- **THEN** history receives `discarded` and never `untranscribed`, so no audio is kept to transcribe later

#### Scenario: The key-down read returns after release
- **WHEN** a dictation starts in a password field, the key-down field read returns only after the user released Fn, and the focus is in an ordinary field at release
- **THEN** the session is refused as `notInserted(.secureField)` and discarded, nothing is typed into the ordinary field, and no cleanup request is sent

### Requirement: History never stores a secure-field outcome
The dictation history sink SHALL discard a session whose settled outcome is `notInserted(.secureField)` instead of storing an outcome, even when it already received that session's text.

#### Scenario: A caller that sent text first
- **WHEN** history receives `began`, audio, `transcribed` and then `settled` with outcome `failed(notInserted(.secureField))` for one session
- **THEN** the library holds no row and no audio file for that session, and the log has `history discard reason=secureField`

#### Scenario: Other held reasons are unchanged
- **WHEN** a transcribed session settles with outcome `failed(notInserted(.focusChanged))`
- **THEN** the library keeps the row with outcome `held`

### Requirement: Refused words never reach the last transcript or cleanup
When the insertion target at release is a password field, Halo SHALL NOT read its caret context, SHALL NOT send its words to the cleanup model, and SHALL NOT store them as the last transcript. The previous last transcript SHALL stay as it was.

#### Scenario: Paste Last and Copy Last after a refusal
- **WHEN** a dictation was inserted with the words "first note", and the next dictation is refused at a password field at release
- **THEN** the last transcript is still "first note", Copy Last Transcript copies "first note", and no command can paste or copy the refused words

#### Scenario: Nothing before the refusal
- **WHEN** no earlier dictation exists and a dictation is refused at a password field at release
- **THEN** the last transcript is empty, and Paste Last Transcript and Copy Last Transcript do nothing

#### Scenario: No cleanup request
- **WHEN** a dictation is refused at a password field at release with cleanup on
- **THEN** the cleaner receives no request for that session

#### Scenario: A late Esc during the refusal
- **WHEN** a dictation was inserted with the words "first note", the next dictation is refused at a password field at release, and the user presses Esc while the release field read is in flight
- **THEN** the outcome stays `notInserted(.secureField)` (the last outcome, the settle published after the Esc's cancelled settle, and the notice), the dictation is discarded once, and the last transcript is still "first note" and is not marked cancelled

### Requirement: Crash recovery never resurrects a refused dictation
Launch recovery SHALL NOT recover a dictation whose discard committed before the crash.

#### Scenario: Crash after the discard
- **WHEN** a journal with several seconds of audio is discarded for a password field and Halo then quits without closing the library
- **THEN** the next launch recovers nothing for that session, its recovery counts are zero, and no file for it remains in `Staging/` or `Audio/`

#### Scenario: Crash before the first frame at key-down
- **WHEN** a dictation that started in a password field is interrupted by a crash before its discard commits, with less than one second of audio journaled
- **THEN** recovery deletes the journal and keeps nothing

### Requirement: Refused words never reach a log
Halo SHALL NOT write the words of a refused dictation, their length, or the app name to the unified log. The `dictation done` line SHALL carry codes only.

#### Scenario: Marker word
- **WHEN** a dictation of a random marker word is refused at a password field at release
- **THEN** no log entry in Halo's subsystem contains the marker or the app name, and the `dictation done` line has `outcome=notInserted reason=secureField route=none`

### Requirement: Refused words never feed learning
Halo SHALL NOT use a dictation refused at a password field for any learned words, dictionary entry, style memory or personalization record.

#### Scenario: Nothing to learn from
- **WHEN** a dictation is refused at a password field
- **THEN** no history row, last transcript or landed insertion exists for it that a learner could read

### Requirement: The refusal says plainly that nothing was kept
The floating bar, the status item notice and the notch island SHALL say "Not typed into a password field, and not kept." for a `notInserted(.secureField)` outcome. VoiceOver SHALL hear the same sentence. The notice SHALL offer no action, never Paste. Onboarding's Any app step SHALL say "That's a password field, so Halo didn't type your words there or keep them."

#### Scenario: The bar
- **WHEN** a dictation is refused at a password field and Halo shows the floating bar
- **THEN** the bar's notice reads "Not typed into a password field, and not kept." and its accessibility label is the same sentence

#### Scenario: The island
- **WHEN** a dictation is refused at a password field and Halo shows the notch island
- **THEN** the island shows the notice with that sentence on one line, untruncated, with no Paste and no gold, and VoiceOver announces the sentence once

#### Scenario: The status item
- **WHEN** the status item reports the last outcome `failed(notInserted(.secureField))`
- **THEN** its notice reads "Not typed into a password field, and not kept."

### Requirement: The Privacy Policy states the rule
The Privacy Policy SHALL say that words dictated toward a password field Halo can see are not typed and not kept, SHALL say that Halo can see a password field only in an app it may type into and otherwise copies and keeps the dictation like any other it could not type, SHALL state that a dictation cut off by an unexpected quit before Halo finishes it may be recovered like any other cut-off dictation, and the app's bundled copy SHALL match `docs/legal/privacy.md` byte for byte.

#### Scenario: Policy text
- **WHEN** a reader opens the Privacy Policy in Halo or on the website
- **THEN** the Context read paragraph says that Halo deletes a dictation dictated toward a password field it can see and its audio, and does not keep it as the last transcript, that without typing allowed for that app Halo cannot tell a password field apart and copies and keeps the dictation, and that a dictation cut off by an unexpected quit before Halo finishes it may be recovered and can be deleted in Dictations

#### Scenario: A field Halo cannot read
- **WHEN** typing is not allowed for the app (not granted, or Chosen apps only and the app is not chosen), so Halo cannot read the focused field
- **THEN** Halo cannot detect a password field there, the dictation is copied and kept like any other it could not type, and the Privacy Policy, README.md and the synthesis say so instead of promising more

### Requirement: Earlier requirements yield to a password field
Where an earlier change's requirement keeps or hands on the words of a dictation that was not typed (add-dictation's focus-change rule, add-dictation-history's held outcome and its hand-off of text before insertion, add-dictation-cleanup's focus change during cleanup), Halo SHALL NOT apply it to a dictation whose insertion target is a password field; this change's requirements apply instead.

#### Scenario: Hands-free focus change into a password field
- **WHEN** a toggle dictation started in Notes and the focus is in a password field when it ends
- **THEN** the outcome is `notInserted(.secureField)`, not `notInserted(.focusChanged)`, and Paste Last Transcript does not offer its words

#### Scenario: Hands-free focus change into an ordinary field
- **WHEN** a toggle dictation started in Notes and the focus is in an ordinary field of another app when it ends
- **THEN** the earlier focus-change rule applies unchanged: the outcome is `notInserted(.focusChanged)` and the words stay available to Paste Last Transcript

#### Scenario: No text before insertion for a password field
- **WHEN** a dictation's target at release is a password field
- **THEN** history receives no transcribed text for it, only the discard, and no row with outcome `held` is written

#### Scenario: Two settles for one session
- **WHEN** Esc settles a dictation as cancelled and Halo then refuses it at a password field
- **THEN** subscribers to `signals()` receive `settled` with `cancelled` and then `settled` with `notInserted(.secureField)` for the same session id; every other session gets exactly one `settled`

#### Scenario: The notch dial after a refusal
- **WHEN** a dictation was inserted with the words "first note", the next dictation is refused at a password field, and the user opens the notch dial
- **THEN** the dial shows "first note" with its own time, Paste and Copy, and nothing of the refused dictation; with no earlier dictation it shows no words, no Paste and no Copy, and its meta row says "Not typed into a password field, not kept" for 120 s

#### Scenario: Focus moves into a password field during cleanup
- **WHEN** a toggle dictation started in Notes and the focus is in a password field when the target is read again after the model request
- **THEN** the outcome is `notInserted(.secureField)`, not the focus-change outcome

### Requirement: The context read never takes a whole selection
The one context read at key-down SHALL read at most 1,500 UTF-16 units before and 500 after the caret for names and learning anchors, and at most 4,000 before and 4,000 after it for learning from the same field. When text is selected, both limits SHALL count from the start of the selection.

#### Scenario: A whole document is selected
- **WHEN** a dictation starts over a selection of 100,000 characters with Use names on screen and Learn from my corrections on
- **THEN** the read asks for at most 500 and 4,000 units from the selection's start, never for the whole selection
