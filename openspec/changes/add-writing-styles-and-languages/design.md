# Design: add-writing-styles-and-languages

`HC` = `Packages/HaloCore/Sources/HaloCore`, `HP` = `Packages/HaloPlatform/Sources/HaloPlatform`, `HD` = `Packages/HaloData/Sources/HaloData`, `HU` = `Packages/HaloUI/Sources/HaloUI`.

## What exists

- `CleanupSettings.style` (`cleanup.style`) is one global `CleanupStyle`. `DictationCleanup.run` already gets the target's bundle id and builds `CleanupControl(style:lists:email:)` from it; `email` is true for `CleanupRouting.emailBundleIDs`.
- On the rules route only Very casual has an effect (`CleanupRules.finishStyle`: lowercase sentence starts, strip one final period). Dictations over 40 words take the rules route, so most emails do.
- `CasingPass` runs last and fits the text to the caret context, which exists only when Match the text around the cursor is on and the app is trusted.
- The one context read at key-down already re-reads the last inserted text in the same field and compares it (`DictationController.learn`, `LearnRules.locate`), with consent from Learn from my corrections.
- `DictationSettings.language` is the one dictation language. Parakeet Ultra writes the same text whatever the hint for the seven full languages; the language decides cleanup, casing, boosting and the Apple fallback, and Japanese and Chinese need the Apple engine.

## Decisions

### D1 Four kinds of writing

`enum WritingKind { email, workChat, personal, other }`. Code and terminals are not a kind: Keep my wording in already covers them and wins over any kind. Default apps: email is `CleanupRouting.emailBundleIDs` as it is; work chat is Slack, Teams and Zoom; personal messages are Messages, WhatsApp, Telegram, Signal and Discord; everything else, Halo included, is Everywhere else.

### D2 A style is three values

```swift
public enum FinalPeriod: String, Codable, Sendable, CaseIterable { case keep, longer, never }
public struct WritingStyle: Sendable, Equatable {
    public var preset: CleanupStyle      // standard, casual, veryCasual
    public var finalPeriod: FinalPeriod  // longer: dropped when the text is one sentence on one line
    public var lowercase: Bool           // sentence starts in lowercase
}
```

Very casual means `finalPeriod = .never, lowercase = true`, as it does today; the sheet shows those two rows set and disabled. Defaults: email Standard, keep; workChat Standard, longer; personal Casual, never; other Standard, keep. Lowercase is off in all of them.

### D3 Owner choices live in preferences

Keys in `CleanupSettings`: `cleanup.kindStyles` (JSON, `[kind: StyleChoice]`, each field optional, nil meaning not chosen) and `cleanup.appKinds` (`[bundle id: kind]`). `cleanup.style` stays the preset of `other`. They sit beside `cleanup.rulesOnlyAdded`, so dictation reads them synchronously with the library locked, Reset Settings covers them, and there is no migration. Reset Settings leaves learned habits, which are library data, as it leaves the dictionary.

**Nothing the owner tuned changes.** On the first launch with no `cleanup.kindStyles`, if the stored `cleanup.style` is not Standard, all three named kinds get that preset as an owner choice. The key is written either way, so this runs once.

Resolution: owner choice, else learned habit (D8), else default, per field. Preset is never learned.

### D4 Where the style applies

`CleanupSettings.writingKind(bundleID:)` and `writingStyle(for:)`. `DictationCleanup.run` gets a new `kind: WritingKind? = nil` (nil: from the bundle id), and:

1. builds the control line from the resolved preset, with `email: kind == .email`. The request's shape does not change, so no new data crosses XPC;
2. in an English email, applies `EmailLayout` (D5) on the model route and the rules route;
3. runs `CasingPass` with `.veryCasual` when `lowercase` is set, otherwise the preset;
4. runs `StyleFinisher` on `cleaned` and `ruleText`: lowercase sentence starts (the loop taken out of `CleanupRules.finishStyle`, so "I", acronyms and inner capitals keep their case; glossary words also keep theirs) and the final period.

Cleanup off and Keep my wording in apps skip steps 2 to 4, as `CasingPass` is skipped today. Retry and recovery pass the dictation's bundle id, so they use the same kind. In Japanese and Chinese (`StyleReach` is `none`) the style is Standard, keep, whatever the kind has, so not even a Latin word at a sentence start changes.

`StyleFinisher` is the one place that finishes a style. `CleanupPipeline.run` used to end a Very casual text itself (`CleanupRules.finishStyle`), before it was known what follows the caret, so it took periods the rules below keep. That step is gone, and Very casual goes through step 4 like every other style.

Final period rules: only a single "." at the very end; never "?", "!", "...", the period of a message with no letter in it ("100.", an emoji), a period that belongs to an abbreviation ("etc.", "U.S.", "p.m.", "Cameron K."), a period with text after the caret before the next line break, or the last period of a list whose item above ends in one too. Ordinary words that are also abbreviations ("no", "max") lose it. "One sentence" counts sentence ends between words, so "Version 2.5 is out." is one. `CleanedTranscript` gets `kind` and `droppedFinalPeriod`.

**The next dictation repairs it.** "On my way" followed by a second dictation in the same message must not become "On my way Be there at five". After an insertion with a dropped period the controller keeps the element token, a count (at most 16) and an in-process `Hasher` value of that many UTF-16 units at the end of the inserted text. It keeps no text, so the value may stay until the next insertion or quit. If the next dictation targets the same element and the same number of units at the end of `context.before` hash to that value, cleanup is given `before + "."` for the casing pass and the session notes the repair; delivery puts "." in front of the text it inserts. No repair when the new text starts with punctuation, or when the whole dictation is a snippet. History, Paste Last and the last transcript keep the text without that mark. With no caret context there is no repair; the sheet's footnote says so, and the App Store edition, which has no such switch, shows no footnote.

### D5 Email layout

The rules route, which every email over 40 words takes, does no layout, and how reliably s1-mini lays out a shorter one was not measured. So the same pass runs after both routes and returns an already laid out text unchanged. `EmailLayout.apply` puts a greeting at the very start and a sign-off at the very end on their own lines, with a blank line around the body. It adds line breaks and at most one comma after each, drops the period after the signed name, and starts the body as the style starts a sentence. It never changes, adds or removes a word, keeps a line break that is already there, and returns the input when unsure. English only at first, because the phrase list was only checked for English.

- **Greeting:** "Hi", "Hello", "Hey", "Dear", "Good morning", "Good afternoon" or "Good evening", then at most four words: names, "and", titles ("Dr. Smith") and groups ("all", "team", "everyone"). It ends at a comma, a period, an exclamation mark, a line break, or a capitalized common word that starts the body ("Hi Jon Can you"). "Hi Jon can you send it" stays as it is, because nothing says whether the next word belongs to the name. Days and months name nobody ("Hi, Friday I'll be out"), except the months that are also first names. The engine also writes a comma after the greeting word ("Hi, Jon, can you"): the name that follows is still greeted, but only its own mark or a line break ends the greeting, because every place, product and "May I" has a capital too, and a second name after a comma ("Hi, Slack, Zoom and Teams are down") leaves the text as it is. After a period or an exclamation mark, names that end in a mark or a line break or before a capitalized common word ("Good morning. Jon and Cameron, the deck is in.") are unclear, so the text stays; names that go on into their sentence ("Good morning. Jon sent the deck.") are the body. "Hi, Cameron here." names the writer, who may sign the email. One case stays wrong, because nothing in the text tells it from a name: "Hi, Slack, which we use, is down." is read as greeting Slack. A greeting is laid out only when the text before the caret is empty or whitespace, or when there is no caret context.
- **Sign-off:** "Best", "Thanks", "Regards", "Kind regards", "Best regards", "Best wishes", "Sincerely" or "Cheers", after a sentence end or a line break, then one to three names and nothing else. All but "Best" and "Thanks" also stand alone. "Thanks so much.", "Thanks.", "Thanks, everyone." and "Thanks, Jon." in an email that greets Jon, laid out or not, are not sign-offs. A sign-off is laid out only when nothing but whitespace follows on the caret's line. A signed name keeps its capital with lowercase sentence starts.

Retry uses the same rules without context.

### D6 Settings for styles

Settings › Dictation › Cleanup loses the Style radio group. A new section, **Writing style**, follows it with one row per kind: title, the installed apps in it ("Messages, WhatsApp"), a summary ("Casual, no final period") and Edit…. Edit opens a sheet: Style (the same three radio options), Final period (Keep it, Leave it out of one-sentence messages, Leave it out), Start sentences in lowercase, the app list with Add App… and remove, and Restore Defaults. Everywhere else has no app list. An app also in Keep my wording in shows "Keeps your wording". Rows dim with cleanup off. Restore Defaults is offered as soon as the kind has a choice of the owner's or a stored sign, because it also deletes the signs. Under the rows a line says what a style does in the owner's languages other than English (`StyleReach`): only the final period and capitals, and nothing in Japanese and Chinese, whose text has neither. The menu and the notch get no style control: styles are set rarely.

### D7 Languages

Keys in `DictationSettings`: `dictation.otherLanguages` (ordered `[code]`) and `dictation.appLanguages` (`[bundle id: code]`). `dictation.language` stays the main language.

- Choosing an added language as the new main one puts the old main language in its place in the list, so no language is lost.
- `language(for bundleID:)`: the app's remembered language if it is still the main or an added one, else the main language.
- `language` answers for the app in front (`frontApp`, which the App sets; Halo while its composer has the focus), and `mainLanguage` is the stored one. The controller reads `language` at key-down, for the prewarm and for readiness, so languages per app need no change to it. `DictationAnnouncer` latches the language in the same turn, and the bar and the notch show that, not the language of the app in front later.
- `choose(_:for:)`: stores it and returns the previous value for Undo. Choosing the main language removes the app's row, so the app follows the main language again. Removing an added language removes its app rows.
- The session's language is fixed at key-down from the app in front, the same app `beginSession` already uses. A switch during a dictation applies from the next one.
- Halo's own windows are an app like any other; the notice then says "in Halo's own windows". With no app in front the choice sets the main language. Meetings, Try it, Teach Halo, calibration and speech readiness at launch keep the main language. Retry keeps the dictation's language.

**One language:** nothing changes from today. The menu shows the full list and sets the main language.

**Two or more:** the Language submenu (`NotchTools.languageMenu`, shared by the status menu and the notch) lists the main language and the added ones under "In Safari", a checkmark on the one in use, then Edit Languages…. Choosing one posts "Halo will write Spanish in WhatsApp." with Undo. `ShortcutAction.switchLanguage`, "Switch language", has no default chord, like Teach Halo, and moves to the next language for the app in front. With one language it posts "Add another language in Settings." with Open.

**Which one is on.** With two or more, the floating bar shows the code ("EN", "ES") between the mark's label and the timer in Martian Mono 11, ink-2, adding a fixed 26 pt to the bar in every dictation state, Ready included, so the bar does not shrink as the text lands. The bar reduced to its mark (`markOnly`) stays as it is. The notch wing shows the code in place of the text cursor symbol while listening into a field. The tray and no-microphone symbols stay, because they report a problem. VoiceOver says "Listening, Spanish", both as the bar's label and in `DictationAnnouncer`'s spoken announcement. Never gold, because it is neither listening nor provenance.

### D8 Learning: signs, not a profile

Two traits can be learned: `finalPeriod` (keep or never) and `lowercase` (on or off), only in email, workChat and personal. `other` mixes unrelated apps, so nothing is learned there.

`StyleSigns.compare(inserted:edited:)` is pure and gives at most one sign per trait, only when the words are otherwise the same (equal folded word lists, or a spelling fix within `LearnRules`' limits) after trimming whitespace. It answers changed or left alone. Removing the period is a sign for `never`, adding one for `keep`; leaving it alone is a sign for the value in use, which in work chat is `longer`. So a habit that differs from the default can only start from the owner's own edits, and Halo's own output never teaches it anything new. A text that ends in "?" or "!" gives no period sign, and a text left alone counts only where it shows the style in use. Capitals are read from sentence starts that are common words, so "I", names and acronyms never count, and all of them must agree. Sources: the existing same-field read (both when the owner changed the text and when they left it alone), and Correct… in Dictations (only for a trait the edit changed).

Both need Learn from my corrections and cleanup on, an app not in Keep my wording in, and no snippet in the text. A trait the owner has set, or that Very casual sets, gets no signs. There is no new read, no observer and no keystroke watching.

A habit is computed, never stored: for a kind and trait, take the newest 5 signs; if at least 3 have the same value, from at least 2 different days, and it is not the kind's default, that value is the habit. The controller reports signs, the store writes them, and when the style in use changes because of it Halo posts "Halo will leave out the final period in personal messages." with Undo and Show. The toast has two actions, so it is a `NoticeCenter.FeatureToast`. Undo stores the previous value as the owner's choice, which always wins, and deletes that kind and trait's signs, so the habit does not come back by itself after Reset Settings either. Restore Defaults clears the owner's choice and that kind's signs. A habit that ends, because its dictations were deleted or newer signs disagree, goes back to the default without a notice.

The sheet shows a habit's evidence as "Learned from 4 of the last 5 dictations Halo could check". They are the newest signs, not the owner's last five dictations: most dictations are never read again.

Honest limit: a chat app empties its field on send, so Halo sees few chat edits. That is why good defaults (D2) come first and learning third.

### D9 Table `writing_sign`

```sql
CREATE TABLE writing_sign (
  id INTEGER PRIMARY KEY,
  kind TEXT NOT NULL CHECK (kind IN ('email', 'workChat', 'personal')),
  trait TEXT NOT NULL CHECK (trait IN ('finalPeriod', 'lowercase')),
  value TEXT NOT NULL CHECK (value IN ('keep', 'longer', 'never', 'on', 'off')),
  source TEXT NOT NULL CHECK (source IN ('field', 'correction')),
  dictation_id TEXT,
  day TEXT NOT NULL,
  UNIQUE (dictation_id, trait),
  CHECK ((trait = 'finalPeriod') = (value IN ('keep', 'longer', 'never')))
) STRICT;
CREATE INDEX writing_sign_recent ON writing_sign (kind, trait, id);
```

No text, and no time: the day is all that says when, so what stays after a dictation expired is what the privacy policy names, a code and a day. `id` counts up and says which signs are newest; a later sign of the same dictation takes a new one. There is no foreign key: the dictation may still be in the journal file, and the id is NULL once it expired or when it was never kept. The newest 20 per kind and trait are kept. Writes go through the same gate as learned spellings (`LocalStore.learning(from:)` and `LearnedSources.source`): a dictation that was deleted or is in Trash teaches nothing, and one that ran with Keep dictations off, or that already expired, is written with a NULL id. `LearnedSources.willDelete` separates owner deletion from expiry: deletion removes the signs, expiry sets `dictation_id` to NULL. Signs of a dictation in Trash are not counted and count again after Put Back; until then they do not offer Restore Defaults either, although Restore Defaults deletes them with the rest. Signs are evidence, not edits, so they are not journaled.

### D12 Logging

Codes only: `dictation done` gains `kind=email|workChat|personal|other` and `period=dropped|kept|repaired`. The store logs `style signs added=` and `style habit kind= trait= value=` through `PersonalizationLogLine`. No text, length, bundle id, host or app name.

## Lead decisions 2026-12-21

Every open question the plan left to the owner has a default adopted here. None is left open.

1. **Unverified bundle ids (plan task 1.1).** Slack `com.tinyspeck.slackmacgap`, Zoom `us.zoom.xos`, WhatsApp `net.whatsapp.WhatsApp` and Messages `com.apple.MobileSMS` were read from the copies installed on this Mac. Teams, Telegram, Signal and Discord are not installed here, so their ids come from the vendors' own documentation and are marked as such in a comment in `WritingStyle.swift`. Reason: a wrong id costs nothing, because the app then falls to Everywhere else, while a missing one makes the owner move the app by hand. Teams ships under two ids over its versions, so both are listed.
2. **Linear stays out of Work chat.** It holds issue descriptions as much as comments; the owner can move it in one click. Reason: a default that is wrong half the time is worse than none.
3. **Email layout ships on.** It adds line breaks and at most one comma and drops the period after a signed name; it never adds, removes or changes a word, so the rule about words the person did not say does not reach it. It returns its input unchanged whenever it is not certain, and every test asserts that the words before and after are equal.
4. **The final period repair ships on, under Match the text around the cursor.** It puts back a period Halo itself removed, only when the hash of the text before the caret still matches what Halo inserted. With that switch off there is no repair and no memo. Reason: without the repair, two dictations in one message run together, which is worse than the memo, and the memo is a 64 bit hash of at most 16 units, never text.
5. **Learning stays under the shipped Learn from my corrections switch (default on) and changes only punctuation and capitals.** It needs the owner's own edits on at least two different days, says what changed, and offers Undo. Reason: it cannot put a word in the text, and a second switch for the same consent would be noise. A trait the owner set never collects signs.
6. **Learning is off for Everywhere else** and no sign is ever recorded for it, because that kind mixes unrelated apps.
7. **Migration number.** `v53-writing-signs`, as the lead assigned on 2026-12-21; v47 to v52 belong to other branches.
8. **Two or more languages mean the code shows; one language shows nothing.** The threshold is the number of languages the owner configured, not whether the session language differs from the main one, so the bar does not change width between dictations in the same setup.
9. **The hook in `DictationController.swift` ships with this change** (lead, 2026-12-22): without it two dictations in one personal message run together with no period, which is worse than 0.0.2. The file belonged to another track while the rest was built, so the hook is one commit of its own, and the logic of its four parts, with their tests, sits in files this change owns:
   - The period put back between two dictations: `DroppedPeriodMemo`. The controller keeps one memo after an insertion that lost its period, gives `clean` the repaired caret context, and types "." in front of the text. History, Paste Last and the last transcript keep the text without it. A target that moved during cleanup gets no period, and words that went into Halo's own window end the memo.
   - Signs from the same field: `InsertedStyle` in the insertion record, and `CleanupSettings.reportStyle` in `learn`.
   - `CleanedTranscript.styleFields` at the end of the `dictation done` line.
   - `ShortcutAction.switchLanguage`: the controller's switch over that enum is exhaustive, so the case has a line there. `LanguageSwitch.next()` is its action.
   One limit stays: a hands-free dictation reads the text around the caret when it starts. If the owner sends the message before they stop, the "." can land at the start of the emptied field.
10. **The body of a laid out email starts with a capital**, or in lowercase when the style asks for it. Reason: the engine writes "Hi Jon, can you", and on a line of its own "can you" reads as a mistake. The style sets capitals; the word is the same.
