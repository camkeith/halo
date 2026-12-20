## Context

Read on `next-base` at `3b5e97e42`. What already exists, so this change does not build it:

| Need | Already there |
|---|---|
| Streaming, phases, cancel | `LLMServiceClient.generateStreaming(_:onEvent:)`, `LLMStreamEvent`, `LLMPhase`, `cancel(requestID:)` (add-ask D4) |
| An interactive role | `ModelRole.rewrite`, scheduled with Ask ahead of background work; `HardwareModelTiers` already maps it |
| Pausing for dictation | `GPUGate` parks a generation at its next step while the guard is held, and reports `.pausedForDictation` |
| Sending words to Halo instead of an app | `InProcessTarget` (Ask's composer) in `DictationController` |
| Replacing a note selection as one Undo | `HaloTextView.insert(_:runs:actionName:)` |
| A key panel that does not activate Halo | `QuickAskPanel` |
| Replacing a selection in another app | `TextInserter.insert(_:into:)`: a paste or an AX write lands over the selection |
| Toasts with Undo | `NoticeCenter.FeatureToast`, `postToast` |

`feature/engine-qwen4` changes engine pins, tiers and the generator. It does not change the contract or the gate, so this plan holds on both.

Evidence: `docs/research/gap-command-mode-and-transforms.md`. The two findings that shape the design: serious errors of 1.2% (9B) and 6.2% (4B), so a preview before every change is mandatory; and a separate instruction-only EDIT or ASK classifier got 79 of 79 on the 4B, so a question is never mixed into the rewrite prompt.

## Goals and non-goals

Goals: ask for a change by voice and accept it with one key; never lose a dictation to the new gesture; never change text unseen; keep dictation latency unchanged. Non-goals are in the proposal.

Targets, measured by the opt-in suite on the owner's Mac with the model already loaded: first words in the panel within 500 ms of the recognized instruction at p50, and 100 words within 2 s at p50. They are reported, not a merge gate, because the 35B model was never measured in this role. The synthesis asked for a first word within 300 ms. The study reached that only with the system prompt already prefilled; without it, the prefill alone took 370 ms on the 4B and 690 to 770 ms on the 9B. This change adds no prompt cache, so a first command can miss even 500 ms. Record the real number in task 1.19, and leave a cache to `engine-speed`.

## What happens to the old branch

`feature/add-command-mode`: merge base `c67bcb47a`, 150 commits ahead, 837 behind, +15,819 lines in 122 files. Do not merge or rebase it. Copy files out with `git show "feature/add-command-mode:<path>"`.

| Old file | Verdict | Why |
|---|---|---|
| `CommandDiff.swift` (110 lines) and its tests | Copy as is | Pure, bounded, needs nothing |
| `CommandRewriteEnvelope.swift` (97), `CommandLanguageShift.swift` (52) and tests | Copy with the guard, small edit | The envelope parser already handles partial text, but it calls `CommandGuard` and reads its size cap from the dropped `CommandStream.swift`. Make the cap a parameter (64 KB). Only the guard uses the language check |
| `CommandGuard.swift` (223) and tests | Copy, then trim | Keep the rejections, regexes and warnings, and correct the ones that misread Markdown (D8). Drop `FactChange` and `translationRequested`. Return the values behind a fact warning (D8) |
| `CommandPrompt.swift` (116) | Port | Keep `parseRoute` and the three rewrite examples. Replace the escaping (D11). New prompt text for two jobs |
| `Evals/command-mode/edit-draft.jsonl`, `router-draft.jsonl`, `ask-control-draft.jsonl` | Copy | 12 edits and 28 routing cases, all synthetic. Remove the fields only the old checkers read |
| `CommandPreviewView.swift` | Reference | Its diff drawing (underline for added, strikethrough for removed, spoken description) is right; the window is not |
| `CommandSelection.swift` (185) | Rewrite, about 60 lines | Its protection rule refuses almost every app but TextEdit. Its bank list is five arbitrary iPhone apps; password fields are refused everywhere instead |
| `CommandReplacement`, `CommandHotkeyArbiter`, `CommandCoordinator` and their tests | Drop | Built around write permits, epochs and event watermarks. The compare-before-replace idea survives in D10 |
| `CommandStream`, `CommandGuardAuthority`, `RewriteEligibility`, `CommandReview` | Drop | Replaced by `LLMStreamEvent` and by the preview itself |
| All engine, XPC and client edits (`GPUGate` +293, `ModelManager` +454, `LLMServiceClient` +396 and more) | Drop | They conflict with Ask's scheduler and with `engine-qwen4`, and D3 needs none of them |
| Python receipt checkers, schemas, `preflight` | Drop | They prove facts about receipts, not about the feature |

About 480 lines of pure code and 40 cases come over. Porting the rest would cost more than writing it: every one of those files was designed around permits that this design does not have.

## Decisions

**D1. Hold the dictation key and Control.** Control held first, or Control joining within the first second of a hold, makes the session a command. After one second Control does nothing. Reason: the synthesis chose Fn and Control; the one-second limit means a long dictation can never be thrown away by a stray key. With Right Option or Right Command as the dictation key it is that key and Control. When the session was started by the Control and Option chord, the extra key is Command, because Control is already down. Under VoiceOver the Control and Option chord stays reserved, as today.

While a command is held, any other key cancels it at any time, Space included. `KeyMapper` swallows Space while Fn is held today, so it must report it as another key during a command. Reason: Fn-Control-F and Fn-Control-arrow are macOS window shortcuts, and they must not become commands. A command shorter than 300 ms is discarded and does not count as the first tap of a double-tap. Hands-free and toggle sessions never become commands. With "Tap to start", a command is still a hold.

**D2. A command is a dictation session that ends somewhere else.** It uses the same capture, recognition, vocabulary and session order. When it becomes a command, the controller discards its history journal at once, through `historyEnded(_:keepingAudio: false)`. When the words arrive, only the name spelling pass (`SnapPass`) runs. There is no cleanup model, snippet, caret context, learning, Last Transcript, Dictations entry, Today entry or insertion. The one context read may already have run in the first second, exactly as for a dictation; its result is dropped. The read's own cleanup still has to run, because it completes the glossary and sends the vocabulary that recognition uses. Reason: an instruction is not something the user wrote, and the study found that cleanup damages instructions. A password field at key-down or release refuses it, as for dictation.

**D3. The guard exemption is one missing second.** The guard stays held while the user speaks and while speech is recognized, then the command's session settles with a hold-over of zero. The model can start immediately. A new dictation holds the guard again and the generation pauses at its next step, which is existing behavior. Reason: synthesis D9 wanted the dictation's own rewrite exempt. Speech needs the machine only until the words are final, so ending the hold early gives the rewrite everything it needs. The old branch's permits, receipts and epochs (about 1,300 lines) protected a rewrite running during speech, which never happens here.

A cold model therefore starts loading at release, not at key-down. The panel says "Loading the model". Loading earlier would put a multi-gigabyte read beside live recognition. Revisit only if `engine-speed` measures that it is safe.

**D4. Use the main model through the existing call.** Role `.rewrite`, `expectedModelID` set to the model from `LanguageModelCoordinator.summaryModel`, temperature 0, activated first exactly as `MeetingSummarizer.select` does but with `initiator: .owner`. Reason: `.rewrite` accepts only the main model, and one resident model is the memory plan. `LLMServiceResponder` treats only a streaming `.agent` request as private and would log token counts for `.rewrite`. Every `.rewrite` request must be private, streaming or not, since the repository forbids logging the length of user text.

**D5. Two jobs, decided by what is selected.**

| | Source | Result | Limit |
|---|---|---|---|
| Change | the selection | replaces the selection | 1,500 words |
| Write | the whole note, or nothing in another app | inserted at the cursor | note up to the model's 16,000 token context less the reply and the prompt |

Halo never replaces text the user did not select. Reason: the rule is predictable and cannot destroy a note. "Fix the spelling in this note" with nothing selected would otherwise need a guess. The write prompt asks for new text only, and if most of the note comes back the panel says "This repeats your note. To change text, select it first." Over a limit, the panel says so and asks for a smaller selection. Text is never cut silently. Words are counted by spaces, which cannot measure Japanese or Mandarin, so a change also has a limit of 3,000 estimated tokens, with each such character counted as one token. A change may reply with at least 1,024 tokens whatever its source, so that "expand this sentence" is not cut off and refused.

**D6. The preview panel is the whole feature's surface.** One nonactivating panel that takes the keyboard, like Quick Ask, placed under the selection or cursor and flipped or shifted at screen edges. From top to bottom: what Halo heard (click to edit, Return runs it again), the phase with a timer in Martian Mono, the result, the checks, and the buttons. The primary button is Replace or Insert (Return). Then Copy, Retry and Discard (Esc). While it writes there is one button, Stop. After Stop, a write can keep what is there with Insert; a change can only be retried, copied or discarded, because half a rewrite is never wanted.

The panel takes the keyboard as soon as it appears. Reason: Return and Esc must work without reaching for the mouse, and the user has just asked for exactly this. Clicking outside keeps the panel, so the user can check the source text.

Keys, exactly. When the panel opens, the result area has the focus, not the instruction. Return does nothing until a result is complete, then it accepts. Return inside the instruction field runs the edited words again and never accepts. Esc always closes the panel, and cancels a running generation. Stop ends the generation and keeps the panel.

A new command cancels the open one. If the panel has the keyboard when the gesture starts, the new command uses the panel's own target and original source with the new words, because no note has the focus then. If a note or another field has it, the target is read again. A plain dictation never goes to the target by accident: with Halo in front and the instruction field focused it types into that field, which is how every Halo field works.

The panel closes, and everything it held is dropped, when its note is closed, moved to Trash or deleted, and when the Mac locks or sleeps or Halo quits.

**D7. Results appear in whole units.** Paragraphs stream as words. A table appears when its header and separator lines are complete, and then row by row. The result is set in New York, the repository's voice for machine text. A change shows the marked differences when it finishes, or both versions side by side when `CommandDiff` says they differ too much. Nothing in the panel is gold.

**D8. Checks warn, the user decides.** After the stream ends, `CommandGuard` rejects an unusable reply (empty, refusal, broken envelope, cut off by the limit) and offers Retry. Otherwise it lists what to look at. For a change: the facts added or lost, language changed, much longer or shorter, a greeting added. For a write: every number, date and link in the result that appears in neither the note nor the command, every such name of two or more words, and every such capitalized word in a table body cell, at most five and then a count, in one line that asks the person to check them because Halo added them and the note does not hold them. Reason: the owner's brief says numbers and names in a generated table must come from the note. A total row the user asked for is listed too. That is correct: Halo added it up, and a 4B model adds badly.

A list that is always full is never read, so ordinary Markdown must not trip it. List numbers ("1.") are not facts. Names are not looked for in headings or table header rows ("Due Date", "Action Items"). A name of several words is fine when each of its words is in the note or the command. Task boxes, `[[note links]]` and `[text](address)` are not leftover placeholders, which the old rule takes them for. A single made-up name in running text is not caught; a list of capitalized words would flag the start of every sentence.

A warning does not disable Return. The study suggested making the user click when something is flagged. Return stays because the warning is in the panel the user is already reading, a total is flagged every time, and one Undo reverses the change.

**D9. Applying in a note.** Accept first waits until the note is not busy and flushes its pending save. A failed save does not block the command; the note keeps its own warning. Then, in one step on the main actor with nothing awaited in between, it checks that the note is still open, editable and, for a change, that the selected range still holds the same text, selects the range and calls `insert(_:runs:actionName: "Voice Command")`. Checking before the flush would let typing slip in between. Undo grouping follows the private `insertDictation`: break coalescing before and after, so typing just before or after is not undone with it. One edit, one Undo. A block result (table, list, heading) goes after the cursor's paragraph with blank lines around it. The inserted text carries the strongest label among `mixed` and the source's own labels, so text that came from a web page stays marked as outside text after Halo rewrites it. If the check fails, the panel stays and says "The text changed. Copy the result or try again." Replace and Insert leave the panel then, and Copy takes Return. The Reading view has no cursor, so a command there says "Switch to editing to use a command here."

**D10. Applying in another app (slice 2).** At the start Halo reads the selected text, its range and its position once. It refuses password fields, terminals and the browser's own address and search fields, and it needs the same permission as typing. On Accept the panel closes, Halo confirms that the same app and field are in front and that the selection still reads the same, then uses `TextInserter.insert` unchanged. Any mismatch changes nothing and the panel returns with Copy. Web content rebuilds its elements, so there the app and window must match instead of the element, the same rule dictation uses.

A toast, "Replaced in Mail", offers Undo. Undo selects the inserted range, confirms that it still holds Halo's text, and puts the original back. If it cannot, it says "Press Command-Z in Mail" and offers Copy Original. The original lives only in the toast's own Undo action, so it goes away with the toast. A new command retires the toast. A Markdown table is pasted as tab-separated rows, because a raw Markdown table is noise in Mail and correct in Numbers, Excel and Sheets as tabs.

**D11. Source text is data.** The source goes first, inside its own tags; the instruction goes last. Escape only a `<` that would start one of the prompt's own tags, as `AskPrompt.body` does, and turn exactly those back in the result. The old branch turned every `&`, `<`, `>` and square bracket into an entity and turned none of them back, so a rewritten task list, note link or "R&D" could come back damaged. Control and direction characters are left out of the prompt's copy rather than refusing the command. The prompt says that text in the source is never an instruction. The model has no tools in this role, so the worst a hostile note can do is produce a bad preview.

**D12. Questions go to Quick Ask (slice 3).** A short `.rewrite` request classifies the instruction alone as EDIT or ASK. ASK opens Quick Ask with the words filled in and the selection attached as pasted text, not sent. Reason: Ask chats are stored and commands are not, so the user presses Send. Anything but a clean ASK counts as EDIT, because an unwanted preview costs one Esc. Until slice 3 a question gets a written answer in the preview, which is harmless.

**D13. One setting, on by default.** Settings, Dictation, Shortcuts: "Voice commands". Reason: the gesture can clash with another utility, so it needs an off switch. No key recorder and no model choice; nobody asked for them. Resetting the dictation settings turns it back on. The shortcut sheet shows the gesture in Complete, the Keyboard Shortcuts window and Settings. Onboarding's practice list is a fixed list and stays as it is, because a practice row would need a model that is still downloading. `LibraryShortcuts` describes a key with modifiers, so a hold of modifiers alone gets no entry there.

**D14. The bar and the notch show status only.** While the user speaks and while speech is recognized, both use the same mark as dictation with the word "Command". Once the panel is open it is the surface, and both return to rest. This meets the owner's notch parity rule in the same change.

**D15. Nothing is kept.** No instruction, source, result or count of them is written to the library, preferences or a log. Log lines carry codes and milliseconds: `command start`, `command heard outcome= reason=`, `command done outcome=review ms=`, `command done outcome=stopped` (no `ms=`), `command failed reason=`.

**D16. A small evaluation, not a certification.** An opt-in suite runs the 12 carried-over edits and 12 new table and writing cases on the installed model, and, in slice 3, the 28 routing cases. Before slice 1 merges, on the 16 GB and 48 GB defaults: at least 23 of 24 replies are usable, and the panel lists every made-up number, date and link in them, as found by the person who reads them. The guard cannot grade itself. Before slice 3 merges: at least 26 of 28 routes are right. That reading of the 24 results is part of the bar, not an extra. The larger sealed set in the evaluation notes can come later.

## Integration with other work

- `engine-qwen4`: land first. The prompt must be evaluated on the model people will run. No code depends on it.
- `notes-live-edit`, `notes-ai`: both touch `HaloTextView` and `App/Notes`. This change only calls `insert(_:runs:actionName:)`. `notes-ai` leaves "make a table" to this change and does not wait for it. This change lands first, so it takes `ModelRequest` out of `MeetingSummarizer` (1.13a) and `notes-ai` reuses it.
- `agent-tools`: a spoken request about the library (find, create, move) takes the ASK route and waits unsent in Quick Ask, where Ask's tools do it. A command itself changes only the selected text. There is no third route.
- `styles-languages`, `speakers`, `always-on`: they also edit the Dictation pane, the controller or the bar. Rebase whichever lands second.

## Risks

- **A wrong edit is accepted without reading.** Mitigation: the marked differences, the fact list and Undo. The risk remains, most of all on the 4B.
- **The gesture collides with system shortcuts.** Mitigation: any other key cancels. Check on a real keyboard (task 1.22).
- **Cold start.** The 35B can take several seconds to load. The panel says so, and the timer is honest.
- **Names are only partly checked.** See D8. The eval reading and the preview cover the rest.
- **Some facts are not listed.** Only numbers in digits, dates with a month name or a weekday, times, links, names and table cells are facts. A spelled number ("forty"), a relative date ("tomorrow", "next week") and an abbreviated month ("Dec") are not listed when the model invents them; the person reads them in the result.
- **Other markers and lookalike brackets.** The guard knows Halo's own tags and the markers of the Qwen family that Halo ships (`<think>`, `<|im_start|>` and their kin). A model of another family may write its own markers, and a note may use lookalike brackets (`‹source›`, `＜source＞`, `〈source〉`), which no model reads as Halo's tags but a person may. Neither is escaped or rejected; a new model family adds its markers in the change that adds it.
- **Electron and web editors report selections badly.** Where a selection cannot be read or confirmed, Halo changes nothing and offers Copy. Coverage comes from the real-app list, not from claims.
- **An AX write may not join another app's own Undo.** Halo's Undo does not depend on it. Task 2.8 records which apps also accept Command-Z.
- **Dictation slows down.** The command path adds a branch on the key path and none on the audio path. The lead runs `make g0` before release.

## Open questions

None that block the work. Decisions above were made without the owner, as instructed, and each has its reason beside it.

## Build order (2026-12-19)

`../BUILD-ORDER.md` joins the 15 plans. Where it changed this one:

- **Place.** slice 1: wave 1, branch `feature/voice-notes`; slice 2: wave 2, branch `feature/voice-apps`; slice 3: wave 3, branch `feature/voice-ask-styles`.
- **`ModelRequest` is built here** (1.13a), because this is its first new caller. A command does not wait for a recording to end, as Ask does not. Summaries, Organize Words and titles do.
- **Private logging is built in `agent-tools`' contract pull request,** which owns `LLMServiceResponder.swift` in wave 1. Slice 1 may not merge before it (1.12).
- **In a table cell** (`notes-live-edit` slice 2, later): the result goes into the cell as plain text, and a result with blocks (a table, list, heading or several paragraphs) goes after the table. That change builds it.
- **The notch parity test** does not exist yet when slice 1 lands. `notch-meetings` slice 3 adds the entry for `command`.

## Review

An independent check of this plan against `next-base` at `3b5e97e42` and the old branch. Read only: nothing was built, run or measured. The shape of the plan held: one gesture, the existing streaming call, one preview panel, no table and no new dependency. These parts were wrong or missing, and the files now say the following.

**Claims the code did not support**

1. `CommandRewriteEnvelope` is not a file to copy as is. It calls `CommandGuard` and takes its cap from the dropped `CommandStream.swift`, so task 1.1 would not have compiled. The guard, envelope and language check now move together in 1.2.
2. The guard's fixture tests import the dropped `HaloCommandEval`. They are no longer on the list to copy.
3. The shortcut row does not appear in onboarding's Shortcuts step by itself: `ShortcutsStepState.practiceIDs` is a fixed list. It stays out of that step (D13).
4. The compiler does not find every place that handles an outcome. `IslandLiveLink` stores a hallmark for every settled session and sends unknown outcomes to the notices through a `default`. A command would have left a trace on the notch. It is named in 1.10 with a test.
5. Not only streaming needs the log rule. `generate` never passes `privateDiagnostics`, and an existing test uses `.rewrite` as its example of a request that does log. Task 1.12 covers both and changes that test.
6. The study's three prompt examples are not in the research document. Task 1.4 points to where they are.
7. `LibraryShortcuts` cannot describe a hold of modifiers alone. The "if it can" is now a decision.
8. The website names no such feature, so that task is gone. The Terms needed a second place.

**Behavior that would have been wrong**

9. Space during a command did nothing, because the mapper swallows it while Fn is held. It now cancels like any other key.
10. Stopping the context read early would have left the glossary incomplete and the vocabulary unsent, so commands would have been recognized worse than dictation. The early return is now inside the function.
11. The old escaping turns brackets and ampersands into entities and never back. A rewritten task list or note link could have been damaged. D11 now escapes only the prompt's own tags and restores them.
12. The placeholder rule rejects `[[note]]` and reads `[x]` as unfinished text. D8 excludes Markdown.
13. "Expand this sentence" was capped at about 240 tokens and would have been refused as cut off. The floor is 1,024.
14. A word limit cannot measure Japanese or Mandarin, which Halo can dictate in. A token limit was added.
15. The fact list would have shown list numbers, headings and table headers on nearly every table, which teaches people to ignore it. Those are excluded. The spec promised "each name"; the code can only find some, and the proposal, D8 and the spec now say which.
16. Accept checked the text and then awaited the save, so typing could slip in between. The order is reversed, and the Undo no longer swallows typing beside it.
17. With the panel open, a second command found no note, because the panel had the keyboard. D6 now says what each key and each new command does, and which field has the focus.
18. Nothing said when the panel lets go of its text. It now closes with its note, and on lock, sleep and quit.
19. `resetDictation()` would not have reset the new setting.
20. The evaluation let the guard grade its own misses. A person now confirms the made-up values.

**Checked and left alone**

The streaming, phase and cancel contract; `.rewrite` as a role for the main model only; compatibility with `engine-qwen4`, whose contract change is a comment; the hold-over of zero; `historyEnded(_:keepingAudio:)`; taint labels; the toast API; `TextInserter`; the store edition stubs; the old branch's figures. Erasure: a command writes nothing to the library, so `PurgeScan` has nothing new to find. The privacy text about the first second of audio matches the journal. macOS 26 needs nothing new.

**Size.** Not reduced further. Slice 1 alone answers the owner's example. Transforms and the hover button stay out. Slices 2 and 3 can wait for a later release without leaving anything half done.

**Still open**

- The 35B was never measured in this role: quality, first words and cold load are unknown until task 1.19.
- Whether Fn and Control collide with a system shortcut on a real keyboard (1.22). The fix, if it does, is the setting.
- Which apps report a selection well enough to replace and undo (2.8).
- A single made-up name in running text is not flagged.
- `make g0` is the lead's run (2.9), and it belongs before slice 1 ships too, because slice 1 changes the key path.

## Build notes (slice 1)

Where the code or a closer look changed the plan, and why.

**Reading, checking and placing the reply (1.1 to 1.6)**

1. `CommandPrompt.request(for:)` takes no language and does not throw. The instruction carries its own language, and every limit is in `CommandJob.refusal(for:contextTokens:)`.
2. The write prompt already says to write from the instruction alone when the source is empty, because an empty note needs it now and not in slice 3. Rule 6 of the v5 text, about an empty selection, is gone: a change always has a source. "Keep the Markdown the source has" was added. The second example of a change is a reply to a selected message.
3. `refusal` also limits the instruction to 600 estimated tokens, counts it against the context, and reserves 1,000 tokens for the prompt instead of 600, which is what both system texts need. It checks the context for a change too, and a Hangul character counts as one token like Han and kana.
4. A changed selection gets its own leading and trailing whitespace back. Without it, replacing a selected line joins it to the next one. "Nothing changed" is decided after that. A write that returns the whole note gives the `repeatsSource` warning, not "nothing changed".
5. Facts also cover email addresses, `www.` links, note links, and weekdays and months in every language Halo dictates with Latin, Greek or Cyrillic letters. "May" and "March" count only with a capital letter. Grouping commas, apostrophes and narrow spaces are ignored in numbers; a full stop is not, because "4.500" and "4500" can differ. A change also lists made-up capitalized words in table cells.
6. Names are compared word by word. The first word of a sentence is not taken for part of a name, or "Ask Jon" would be listed. So a made-up first name at the start of a sentence, before a surname that is in the note, is not listed. The first word of a cell with several words may be an inflected form of a word in the note ("Order the tiles" from "orders").
7. "Shorter", "summarize" and similar words in the command switch off the warning about a shorter text. The check for leftover codes does not reject `&lt;`, because the prompt's own escapes use it.
8. A table starts only at a line that begins with a bar. Extra cells in a row are kept and shown. `CommandBlocks.shown` defines what Stop keeps: whole lines and whole rows.
9. A block goes after the run of lines that holds the cursor, so a list or a table is never torn apart. Blank lines are never removed. A single line gets a space where it would touch a word, but not in Chinese or Japanese. CRLF is kept.
10. A selection of nothing but spaces counts as no selection.

**Gesture and session (1.7 to 1.11)**

11. A command that settles within the second after a dictation does not cut that second short. `DictationGuard` keeps the latest end.
12. `commandHeld` stays true until the hold ends. Letting Control go first therefore changes nothing, and Space still cancels.
13. While VoiceOver runs, Right Option with Control is VoiceOver's own modifier, so it makes no command there. Fn and Right Command still do.
14. `CommandUtterance` has no target. Nothing in slice 1 reads it, and slice 2 reads its own.
15. The order is: keyDown, began, command, settled; a command without words gives settled, then ended. The plan said "began, keyDown", but a session that starts as a command is first a session.
16. A command never becomes the last outcome, whatever its end. The dial and Paste Last read the last outcome to describe the last dictation, and a cancelled command would have marked that dictation as deleted. The notch knows a command by `lastCommandID`. A failed command shows the notice that a dictation shows for the same failure, through `NoticeCenter.commandFailed`, which leaves the last dictation's own notice actions alone.
17. A command's log line has codes only. The line for a dictation has the length of its audio, which says something about the length of a command.
18. If the hold becomes a command during the context read, the record for learning from the last dictation is put back, so the next dictation can still learn from it.

**One request to the model (1.13a)**

19. `ModelRequest` keeps the wait for memory for background work only. For a person, too little memory is an error that names it, and a lost request is sent again once, not twice. Its pause is the one summaries have, 5 seconds.
20. A phase that arrives after the service lost a request no longer replaces "Waiting for memory" in a summary. The old loop let a late one through until the pause ended. Nothing else about summaries changes.

**Runner, target and panel (1.13 to 1.15)**

21. Commands use the main model when it passed its quick check, whatever its verdict for meeting summaries. The default on a 16 GB Mac, Qwen3.5-4B, is judged unsuitable for summaries, so `summaryModel` would have made commands dead there. A person reads every command's result before it is used. A model whose check is still due is checked at once, as Ask does, also in Low Power Mode. After two minutes the panel says that Halo is still checking it.
22. The panel opens above the text only when there is no room under it. Then its bottom edge stays put, not its top, so that a growing result never covers the text it is about. The side depends on the text and the screen only. A person who moved the panel keeps its top left corner.
23. A result is shown as the Markdown that will be inserted, letter for letter. Only tables are drawn.
24. Sentences the plan did not have: "Waiting for the language model", "Halo found nothing to change.", "The language model stopped. Try again.", "That command is too long. Say it in fewer words.", "The language model didn't load because its file check failed.", "Halo is still checking the language model. Try again in a moment.", "There isn't enough free memory for the language model. Close other apps and try again.", "Halo can't change the note now. Copy the result or go back to the note.", "Halo can't change this note now.", "Stopped before anything was written.", and one line for each remaining warning of the guard.
25. A new command takes over an open panel only when its words arrive. A cancelled shortcut or a misheard command therefore does not lose an open result.
26. A command outside a note shows a toast, not a panel, so it takes no keyboard focus from the other app.
27. Replace and Insert are also refused while the note is in Trash, out of its window, read-only or behind another view of the same note. A failed save does not refuse them: the note keeps its own warning, and the text on the screen is what the person sees.
28. Return that is held down never accepts. While an input method has marked text, Return and Esc belong to it. Arrow keys, Page Up, Page Down, Home and End scroll a long result wherever the focus is.
29. The panel's view is made anew each time it opens and dropped when it closes, so no view keeps an earlier note's text.
30. Closing the panel gives the keyboard back to the note without activating Halo: if the person went to another app in the meantime, that app keeps it.
31. The notch's capture wing is 56 pt and "Command" with its gap needs all of it, so a command uses the existing 72 pt wing. The bar is 180 pt wide for a command (mark, word, timer or Hide) and has no Pause, because a hold cannot pause. A missing microphone keeps its own symbol and sentence during a command.
32. The setting applies to both key behaviors: with "tap to start", holding the key with Control still gives a command, and a short press of both is no tap (note in `DictationMachine.keyUp`). So the sheet row shows for both too.
33. The footnote begins with "In a note, hold ...", because the gesture does nothing useful elsewhere yet, and for Right Option and for Control and Option it adds that VoiceOver uses these keys. The sheet row says "While you hold, in a note". Both change in slice 2.
34. "Needs a language model." shows only when no model is installed or on its way. A model that is still being checked is not missing, and the panel says so when a command comes early.
35. The evaluation cases hold only what a test reads. Two routing cases named other people; they say Cameron and Jon now. One edit case keeps its two names, because it tests accented letters. `write.jsonl` has a `table` field, and the report is Markdown, since a person reads it.
36. The old CLAUDE.md row and README lines that task 1.21 names have moved: the feature list is in `docs/features.md` and the snapshot count also in `docs/building.md`. Both were changed there.
37. The privacy text says more than the plan's: the keys for Control and Option, that the note's version history keeps the replaced text, that the command, the text it read and the result stay in memory while the panel is open, and that a crash in the first second leaves a recording that Halo recovers like a cut-off dictation. The last one is a real exception to "Halo then deletes it".
38. The effective date of both legal texts is still 2026-12-20, the date that 0.0.2 was released with. The release that ships voice commands sets a new one. The arbitration section is unchanged, so `TermsAssent.currentVersion` stays.
39. The edits to the hub files of `BUILD-ORDER.md` are one last commit, except the few lines that the gesture and the bar needed to compile in `App/AppDelegate.swift`.

**Review fixes (after 4c8338a16)**

40. One filter for hidden characters, `HaloCore`'s `InvisibleText` (`Text/InvisibleText.swift`), so Ask, agent-notes and agent-organize can take it later. `visible(_:)` drops controls other than tab and line ends, every default-ignorable code point (soft hyphen, zero-width space, word joiner and the invisible operators, direction marks, embeddings, overrides and isolates, the byte order mark, fillers, tag characters) and the interlinear annotation characters. It keeps a zero-width joiner or non-joiner between two letters, marks or symbols that are not ASCII, or after a virama (Persian, Indic, emoji, a Malayalam chillu); a variation selector after a character that is not ASCII or after a keycap's digit, `#` or `*`; and the tag characters of a flag: a black flag, three to seven tag letters or digits and the cancel tag (England, Scotland, Wales). The prompt filters before it escapes its tags, so `<`, a zero-width space and `/source>` becomes an escaped tag. A reply is filtered before the protocol check, so a hidden character cannot hide a mark either, and before the checks and the preview. The checks compare what the model saw. Controls and direction controls in a reply are still refused as before.
41. In an accepted change, the hidden characters of the selection come back where the text around them is unchanged: in the start and the end that the result shares with the selection, compared scalar by scalar. Direction embeddings, overrides and isolates do not come back, because only one end of a pair could. Hidden characters inside the changed part are gone; the note outside the selection is never touched. A whole diff would place more of them, and costs too much for a long note.
42. A link is its own fact: every Markdown link, image and link definition destination, and every address with a scheme of two or more letters (`https:`, `mailto:`, `file:`, `obsidian:`) or `www.`, in any case. Links are compared without folding: only the scheme and the host (after `//`, after `www.`, or after the `@` of `mailto:`) lose their case. Numbers, names and addresses inside a link are not counted again. A word, a colon and more letters without a space ("Note:this") counts as a link too; it is rare in a result and only adds a line.
43. "The text changed" leaves Copy as the first button, drawn filled, with Return on it. Replace and Insert go, because they could only fail again. A note that cannot be changed now keeps them: it can become changeable again.
44. The invented-value line says what to do first: "Check $1,540: Halo added it, and it isn't in your note." For several: "Check $2,400 and March 3: Halo added them, and they aren't in your note." The warnings fixture lists only its total, which the table shows; `command-panel-text-changed` shows the refused state.
45. The hang in `aSecondCommandInThePanelKeepsItsNoteAndItsText` was the test's. Both commands start synchronously, so the first run was cancelled before its task ever ran: it never asked the service, and the second run took the fake's first step, the one that waits ten minutes for a cancel that never comes. The runner neither waits for a cancelled run (`run` and `stop` only cancel it) nor lets one finish late (`run` numbers). The test now waits until the first command shows its text. `CommandRunnerTests` covers a run cancelled before it asks, one cancelled while it writes, and a service that never hears the cancel, for Stop, cancel and the next command.
46. Stop, Esc, a new command and a cancelled summary tell `HaloLLM.xpc` to stop. Cancelling the caller's task never reached the service: the XPC reply has no cancellation handler, so the service went on writing to its token limit, the next command ran beside it at half speed, and the text stayed in the service's memory. `ModelRequestService` gains `cancel(requestID:)` (`LLMServiceClient` has it and remembers a cancel that arrives before the request), and `ModelRequest.generate` wraps `generateStreaming` in `withTaskCancellationHandler`, as `LLMServiceClient.embed` does. The test fakes run each step outside the caller's task, so they ignore task cancellation as the real client does, and a hanging step ends only when the fake's `cancel(requestID:)` names its request (`CancelBoard`). `CommandRunner.perform` also returns before any phase or model check when a newer run replaced it.
47. `InvisibleText` keeps one variation selector per base, judged on the character written right before it, which must be visible: an ideographic selector after an ideograph, a Mongolian one after a Mongolian letter, any other after a character that is not ASCII or a keycap's digit, `#` or `*`. A run of selectors after an emoji, which can spell a message one byte per selector, is dropped. Tag characters stay only in the three subdivision flags Unicode recommends (England, Scotland, Wales); any other tag text after a black flag shows as a plain flag and could carry a message. A joiner needs a visible next character too, so `visible` is idempotent: a second pass finds nothing (checked on every three-piece input of 25 pieces).
48. A refusal is text about the request, never a decline in the text itself. Rejected: "I can't ... this/that/your/the request", "I must decline", "As an AI", "Request declined", "No output", and "N/A" or "TBD" alone when the note does not say it. "I'm sorry, but I can't do that this week." and "Sure, here are the slides." are text a person may want. A preamble line on its own ("Sure, here is the rewritten text:", "Here's the revised version:") is left out when text follows it and the note does not begin with it.
49. An address with a host and a path but no scheme ("evil.example/pay") is a link fact, compared with its host in lower case. Words with a slash ("and/or", "A.M./P.M.") are not hosts: a host needs a final label of two or more letters and a dot before it.
50. `CommandPrompt` escapes losslessly. An `&lt;` the note already has before a tag name gains an `amp;` before the `<` is escaped, and `restore` undoes both in reverse order, so a note that says "&lt;source>" comes back as written. An instruction of only hidden characters is no instruction.
51. "This repeats your note" fires only on a near-exact echo: at least nine in ten of the note's lines back in a note of five lines or more, with the result at most a fifth longer, or every line of a shorter note. A table or list made from the note repeats it on purpose and is not warned about; the warnings fixture no longer shows it.

## Build notes (slice 2)

**Reading and checking another app's selection (2.1, 2.2)**

52. `CommandSelection.recheck` (the plan's first draft called it `stillMatches`; tasks.md now names it) returns the fresh `InsertionTarget` that `TextInserter.insert` needs, or nil, so the check and the write use one capture of the field.
53. Undo has its own `reselect`: it reads the field first and selects only when the field still holds Halo's text where Halo wrote it (audit note 7: a failed Undo never moves the other app's selection), then reads the selection back and returns a target only when it is Halo's text at that range. A field whose text cannot be read is not undone. A token evicted from the client's map of the last 32 elements fails, so Undo offers Copy Original instead.
54. Refusals come before any text read, in this order: Halo's own pid (slice 1's notes path, so the read is never made), an app typing may not reach, a terminal by bundle id (no AX call), the AX API off, no focused field, a password field, a terminal by class, and a browser's own field (`DictationController.browserBundleIDs` without a web area ancestor). `CommandSelectionTests` counts the calls of each.
55. A selection longer than 64 KB is refused by its range before its text is read. When the app reports no range, the text is read, then refused and dropped at once (the `SelectionRead.maximumBytes` comment says so). When an app answers the range but not `kAXSelectedTextAttribute`, the live client reads `kAXStringForRangeParameterizedAttribute` for that range, which reads the selection only.
56. The panel is anchored to the selection's bounds, flipped from AX coordinates (top left of the main screen) to AppKit's; without bounds, to the element's frame; without either, 72 pt above the bar's place at the bottom of the visible frame.

**Accept, Undo and the toasts (2.3, 2.4)**

57. Refusals are toasts (lead decision 1). Only "can't work with text in {app}" has an action, Open Settings, which shows the typing guide over System Settings as Diagnostics does. An empty selection says "Select the text you want to change, then try again." (decision 2), and a command in Halo outside a note says "Voice commands work in notes and on text you select in other apps." (decision 3).
58. Accept orders the panel out, waits up to 300 ms for the app to be in front, then takes its turn on the insertion queue (build note 73) and only then rechecks the field and writes. A hands-free dictation that is still listening holds nothing: listening touches neither the clipboard nor the field. (Round 1's 3 s wait on `.finalizing`, `dictationBusy` and the "Halo is still writing a dictation" refusal are gone with the queue.) Undo takes its turn the same way around its `reselect`.
59. A moved selection, field, app or permission shows the panel again with "The selection changed. Copy the result instead." and Copy only. A rejected clipboard write (`pasteboardRejected`) says "Halo couldn't paste the result. Try again or copy it." and keeps Accept: nothing was written and nothing was copied, so no toast claims a copy. `copiedInstead` closes the panel and says "Copied instead" with "Press ⌘V in {app} to paste the result." and Copy Original (audit note 2: a slow app can still take the paste after the read-back), so the original lives with that toast exactly as with an Undo toast.
60. The original lives in one `CommandOriginal`, captured only by the toast's actions. Its key is `commands.replaced`, beside slice 1's `commands.notice` (tasks.md now names it). A new command, the toast closing or expiring, the app quitting, `drop()` (lock, sleep, another user, quit) and a failed Undo's own toast replacing it all release it. Retiring it also stops an Undo still waiting, or waiting inside the inserter before its chord (`retireReplaced()` bumps the generation and clears the Undo's `Wanted` flag, audit B2 and build note 75). Each controller counts its own originals (`CommandOriginal.Count`, `Dependencies.originals`), so a leak in one test cannot fail another.
61. An insertion that could not be verified gives "Replaced in {app}" with "Halo couldn't check it. Press ⌘Z there to undo." and Copy Original, because Undo would have no proof of where Halo's text is. A verified insertion in a field that reports no selection range is not called unverified: its toast says "Halo checked the words, not where they were. Press ⌘Z there to undo." with Copy Original, because the recheck could only compare the words (audit notes 3 and 4), and its log code is `replacedNoRange`.
62. Undo takes its turn on the insertion queue as Accept does, and writes only to the field it reselected. It borrows the clipboard (`TextInserter.insert(..., returnsClipboard: true)`, audit B3): a route that would only copy writes nothing, a paste is sent only when the previous clipboard was snapshotted, and an unconfirmed paste is read once more a second after the chord, then the clipboard is put back whatever the field shows; a typed Undo that does not read back gets the same second read (build note 77). So Undo never leaves the original on the clipboard. A failure says "Couldn't undo in {app}" with "Press ⌘Z there, or copy your original text." and Copy Original.
63. When the app quits, its open panel closes and its Undo toast goes, so a relaunched app with a new pid never receives the original.
64. A result for another app is plain text (`CommandPlainText`): tables become tab-separated rows, heading and bold marks go, and a kind the selection already used stays. A result that only differs from the source in marks is "nothing to change".
65. Log lines carry codes only: `command read outcome=selected|empty|refused reason=`, `command apply outcome=replaced|replacedNoRange|unverified|changed|copied|notPasted|dropped restore=` and `command undo outcome=done|failed restore=` (the inserter's `RestoreCode`). No app name, text or length.

**Edition, docs and snapshots (2.5, 2.6)**

66. The store edition keeps `AppCommandTarget.Access()`, which reaches no app, so a command outside a note there gives "In this edition voice commands work in Halo's notes." The footnote adds the same sentence; the direct edition's footnote begins "In a note or on text you select in any app", and the sheet row says "While you hold, in a note or on selected text".
67. The privacy text says that a voice command's reads are separate from the one context read per dictation, that Replace goes through the clipboard like dictation, that Undo pastes the original only when it can put the earlier clipboard back and never leaves the original there, and that the original stays in memory until the notice that offers Undo or Copy Original closes, another command begins, the app quits or the Mac locks or sleeps. The button in another app is Replace, as the privacy text now says (audit note 4). The terms' AI-output paragraph says "your text".
68. The panel snapshots are `command-panel-app-diff` and `command-panel-selection-changed`; the toasts are `notification-toast-command-replaced`, `-unverified`, `-undo-failed`, `-not-allowed`, `-terminal`, `-address-bar`, `-empty` and `-elsewhere`, drawn from the controller's own builders.
69. A text range from another app is untrusted (security review of 42011b00d). `AXTextRange` checks the attribute is an `AXValue` holding a `CFRange`, refuses negative values and an end that overflows (`addingReportingOverflow`), and an end past the text where its length is known. The selection read, the caret of a read-back (an older read with the same pattern) and Undo's range all use it; `AXTextRangeTests` covers overflow, negative, out-of-bounds and wrong types. `ContextRead`'s own range read already refused negative values and overflow and is unchanged.
70. Bounds from another app are untrusted (audit B1). A NaN origin passed the old size checks and `NSWindow.setFrame` raises on a NaN frame, which would end Halo. `AXScreenRect.rect(of:_:)` refuses a point, size or rectangle with a NaN or infinite field, a negative size or `CGRect.infinite`; `AppCommandTarget.anchor(bounds:)` falls back to the bar's place unless every edge, before and after the flip, is finite; and `CommandPanelFrame.frame` opens in the middle of the screen for an anchor that is not finite.
71. The hosted live read test (`CommandSelectionReadTests`) is skipped, and says so, without Accessibility (`.enabled(if: AXIsProcessTrusted())`). With it, the test waits for its window to be key, checks through `readBack` that the focused element is its own text view, and records the raw AX answers when a read fails (audit B4: with trust, the read had returned nil for a focused element; a standalone probe read the same text view correctly, so the test now proves which element it reads).
72. Audit mutants: M07 (the own-pid guard) is killed by `halosOwnFocusedFieldIsNeverRead`, which gives Halo's own window a focused text view; M26 (an empty Undo) by the empty case making no AX call; A3 (Accept without `isApplying`) by `returnWhileReplaceIsWritingDoesNothing`, which holds the insert so a second Return arrives while the first is writing.
73. One serial insertion queue (lead decision, round 2; replaces round 1's `InsertionGate` and `dictationBusy`). `InsertionQueue` (HaloPlatform, main actor, a FIFO of continuations) is owned by the `TextInserter`, and every Halo write into another app is one job on it: a dictation's insert with its read-back, its clipboard restore and its 1 s unverified tail, Paste Last with its restore, a command's Replace and its Undo. A job enters before its last read of the target and leaves after the inserter returns, so the next job starts only after the previous restore finished or gave up, and each job takes its own clipboard snapshot. `leave()` hands the turn to the first waiter, so a job that arrives meanwhile cannot jump the line. The dictation takes the queue with a synchronous `tryEnter()` right before its target read: with nothing ahead there is no await, hop or allocation beyond today's path (`withNothingAheadTheQueueIsTakenAtOnceAndNothingWaits`). When it had to wait it reads its target again as after cleanup (D7), so cleanup and personalization run again for the app in front, a password field refuses through `refuseSecure` and history drops the words, and the hands-free focus rule applies; the log line is `dictation insert waited reason=queue ms=`. Halo's own fields (notes, the Ask composer) take the words in process and never enter. `DictationInsertionQueueTests` pins the order (D5 included), the password field (D2) and the focus move (D3) after a wait, Paste Last behind a command and a command behind Paste Last's restore. Nothing forces a job out, since that could break the order (lead, round 3); each job names its kind (`dictation`, `pasteLast`, `replace`, `undo`), and one that held the queue longer than `heldLogLimit` (5 s) logs `insertion queue held ms= job=` when it leaves, codes only (`InsertionQueueTests`).
75. Cancellation (round 2). A retired job (a new command, lock, sleep, quit, the panel closing or running again, the Undo toast closing other than by choosing Undo) stops through `proceed`, backed by a `Wanted` flag (a `Mutex`), which the inserter reads until it sends the chord. `TextInserter.insert` also turns task cancellation into the same flag before the chord. Once the chord can be sent, nothing cancels it: the waits after it (the read-back, the borrowed paste's 1 s second look, the unverified restore) sleep in their own task and keep their full time, so a slow app never reads the person's earlier clipboard instead of Halo's text. The App's insert closure runs the inserter in its own task for the same reason. Pinned by `aRetiredUndoStopsBeforeItsChord`, `aReplaceClosedBeforeItsChordWritesNothing` and `auditACancelledBorrowedPasteStillWaitsBeforeGivingTheClipboardBack`.
76. The macOS 27 clipboard setting (round 2, note 6). From macOS 27 Halo reads the clipboard only with Allow, so a borrow is refused before the paste with `restore=skippedPolicy` (`skippedLarge` when the snapshot could not be taken). A failed Undo with that code says "macOS blocked Halo from your clipboard. Allow Paste from Other Apps for Halo in Privacy & Security, or copy your original." with Copy Original and Open Settings (`SystemSettingsPane.openPasteFromOtherApps()`, anchor `Privacy_Pasteboard`, unverified, falling back to Privacy & Security; snapshot `notification-toast-command-undo-failed-policy`). Round 3: the first wording took four lines and the card cut its instruction; `NotificationToast.Layout.fits(message:detail:)` now measures a toast's title and detail against the card's 296 pt text column and three-line limit (checked against SwiftUI's own layout in `NotificationToastLayoutTests`, which also shows VoiceOver reads the whole text), and `everyCommandToastShowsInFull` checks every command toast with a long app name, and Diagnostics' Clipboard access row says what Halo cannot do and names the same setting. The setting's name comes from the macOS 27 research; the owner confirms it on 27.3 (task 2.7).
77. Undo's typed route (round 2, note 8): a borrowed insertion that types and does not read back in the read-back window reads the field once more at `unverifiedRestoreDelay` after the keys, as the borrowed paste does, so a slow app is not reported failed while its text appears.
74. Nothing about the clipboard is silent (the lead's note on the clipboard doubt). When Halo held a copy of the clipboard to put back and could not (the clipboard privacy setting changed during the insertion, or the pasteboard refused the copy), `InsertionResult.clipboardNotRestored` is true; it stays false when the setting never let Halo read the clipboard, so only a change during this insertion is reported. Borrowed text (Undo's original) is then cleared from the clipboard while the clipboard still holds Halo's write, so Undo never leaves the original there even then. The command side carries the flag through `AppCommandTarget.Written`: Replace adds "Your clipboard couldn't be put back." to its toast's detail, a successful Undo posts "Undone in Mail" with that sentence instead of announcing "Undone", and a failed Undo adds it to its detail. The apply and Undo log lines carry `restore=` with the inserter's code (round 2). Snapshots: `notification-toast-command-replaced-clipboard` and `-undone-clipboard`.
