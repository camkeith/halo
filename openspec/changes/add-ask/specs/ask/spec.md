# Spec Delta: ask

## Purpose

Defines the Ask conversation surface in the main window and the shared composer: landing, thread, messages, actions, editing with versions and per-version attachments, message history, Look in, attachments and previews, evidence and citations, streaming display, layout stability, times, keyboard and accessibility.

## ADDED Requirements

### Requirement: Ask section
The main window SHALL show an Ask section in the sidebar after Home. Its root SHALL be a landing with a greeting by time of day, one line naming only the kinds Halo keeps in this build, the composer, up to three starters built from real library items, and up to five Recent chats with Show All. New Chat (⌥⌘N) SHALL always return to this landing.

#### Scenario: Moving between Ask and Quick Ask
- **WHEN** the owner switches between the main Ask composer and Quick Ask
- **THEN** both use the same composer: one borderless container, bare glyphs for attach, Look in, web search, the microphone and Send, and the model's name as plain text. The panel retains its own growth limit and Open in Halo action

#### Scenario: Landing on a library with dictations
- **WHEN** the owner opens Ask with dictations from yesterday in the library
- **THEN** the landing shows the greeting, "Ask reads your dictations on this Mac.", the focused composer, a starter that fills the field with its text without sending, and Recent

#### Scenario: Empty library
- **WHEN** the library holds no items
- **THEN** the landing shows no starters and the line "Ask answers from what Halo keeps. Dictate anywhere by holding {key}, and it shows up here." naming the owner's current dictation key

#### Scenario: First send turns the landing into the thread
- **WHEN** the owner sends a first message from the landing
- **THEN** the same composer moves to its dock at the bottom of the centered reading column with focus kept in the field, and Back returns to the landing

#### Scenario: Selecting a different chat while the first message saves
- **WHEN** the owner sends from the landing and selects another chat before the save completes
- **THEN** the original reply belongs to the first chat and the selected chat keeps its composer and draft

#### Scenario: Returning to the current version of a matched chat
- **WHEN** the owner chooses Open Current Chat from a read-only search match
- **THEN** the current thread opens with an editable composer, and one Back returns to the results

### Requirement: Rows appear without motion
A new message row SHALL be laid out at its final frame before it is first drawn and SHALL appear by opacity only, with no implicit layout animation. The first user bubble SHALL appear directly at its final right-aligned position, at the same trailing inset as every later bubble. The landing's empty state SHALL fade out in place over 120 ms (instantly with Reduce Motion) without animating its frame. The same SHALL hold when a chat is reopened and when a version is switched.

#### Scenario: First bubble does not slide
- **WHEN** the owner sends the first message from the landing
- **THEN** in every painted frame from the first one after send, the bubble's trailing x equals its steady-state trailing x within 1 pt

#### Scenario: Reopening a chat
- **WHEN** the owner opens a chat from Recent or switches a message's version
- **THEN** the rows appear at their final positions and only their opacity changes

### Requirement: Ask About This
⌘J SHALL open Ask scoped to what the owner is looking at: from Dictations with Look in set to Dictations, from Home or a section without its own kind with Look in set to Everything, and in the Ask section it SHALL focus the composer. The menu item SHALL read "Ask About This".

#### Scenario: From Dictations
- **WHEN** the owner is in Dictations and presses ⌘J
- **THEN** the Ask landing opens with the composer focused and the Look in chip reading "Dictations"

### Requirement: Messages and times
The owner's messages SHALL be right-aligned bubbles in SF Pro and Halo's replies SHALL be left-aligned in New York with no bubble and no speaker label. Every message SHALL show its sent or finished time in Martian Mono following the Mac's locale and hour cycle, with the full date and time in its tooltip and VoiceOver value.

#### Scenario: Times on a US Mac
- **WHEN** a message was sent today at 14:02 on a Mac set to the United States region with the 24-hour switch off
- **THEN** its time reads "2:02 PM" and its tooltip reads "Sent Monday, December 7, 2026 at 2:02:11 PM"

#### Scenario: Older times
- **WHEN** a reply finished earlier this week or before this week
- **THEN** its time reads like "Mon 2:02 PM" or "Dec 7, 2:02 PM"

### Requirement: Message actions
The last reply SHALL always show Copy, Retry, Read Aloud and More. More SHALL offer Show Work, Copy as Markdown, Branch into New Chat and Move Chat to Trash. Older replies SHALL show the same actions while the pointer is over them or focus is inside them, keeping their space while hidden. The owner's messages SHALL show Copy and Edit on hover or focus. Every action SHALL also be available from the context menu and as a VoiceOver custom action.

#### Scenario: Copy feedback in main Ask and Quick Ask
- **WHEN** Copy successfully writes an owner message or reply to the pasteboard
- **THEN** only that row SHALL show a checkmark for two seconds from its latest successful Copy and announce "Copied" once per successful write, preserving the Copy action name, focus and layout
- **AND** a refused write SHALL leave the current feedback and its deadline unchanged and omit the announcement

#### Scenario: Closing a host expires its captured reply Copy actions
- **WHEN** main Ask closes or Quick Ask hides with a reply Copy or Copy as Markdown action already captured
- **THEN** that action SHALL leave the pasteboard and copy feedback unchanged, even after reopening the same chat and reply version
- **AND** a fresh action in the reopened host SHALL copy the displayed reply with its normal feedback

#### Scenario: Hover is never the only path
- **WHEN** VoiceOver focuses an older reply
- **THEN** its custom actions include Copy, Retry, Read Aloud, Show Work and More

#### Scenario: Read Aloud without a voice
- **WHEN** no system voice exists for the reply's language
- **THEN** Read Aloud is omitted for that reply

#### Scenario: Branch into New Chat
- **WHEN** the owner chooses Branch into New Chat on the second reply of a chat
- **THEN** a new chat opens holding the selected path through that reply, with the same attachments, and the original chat is unchanged

### Requirement: Editing creates a version with its own attachments
Editing a sent message SHALL open an inline editor with its text, its attachment cards and a Look in chip showing that message's own Look in choice, where the owner can remove, add and edit attachments and change Look in. Sending SHALL create a new version of that exchange that owns its own text, attachment list, Look in choice and reply thread; the original version and everything after it SHALL stay unchanged.

#### Scenario: Removing an attachment in a fork
- **WHEN** the owner edits a message that has two files, removes one, sends, then switches back with the version arrows
- **THEN** the original version shows both files and its first answer

#### Scenario: Adding an attachment in a fork
- **WHEN** the owner edits a message, adds a file, sends, then switches back
- **THEN** the original version does not show the added file

#### Scenario: Recovering from an oversized message
- **WHEN** the owner chooses Attach as File on a message too long for its model
- **THEN** the message text becomes a proposed attachment in the inline editor, the original version and separate composer draft are preserved, and sending requires an explicit Send

#### Scenario: Unchanged edit
- **WHEN** the owner sends an edit with unchanged text, unchanged attachments and unchanged Look in
- **THEN** no version is created and the editor closes

#### Scenario: Edit keeps the message's own Look in
- **WHEN** a message was sent with Look in set to Dictations, the composer's chip was later changed to Everything, and the owner edits that message and sends
- **THEN** the editor showed Dictations, and the new version searches and stores Dictations

### Requirement: Retry and version arrows
Retry SHALL create a new version of the exchange, and version arrows SHALL show whenever an exchange has two or more versions.

#### Scenario: Retry
- **WHEN** the owner chooses Retry on a reply
- **THEN** the exchange gains a second version with the same text and its own reply, and its arrows read "‹ 2/2 ›"

### Requirement: Message history with Up and Down
In any composer, Up SHALL recall the owner's previous message when the field is empty or the caret is on its first visual line, and Down SHALL move forward when the caret is on the last visual line. The order SHALL be this chat's messages newest first, then other chats from this session, then older chats, without duplicates. Down past the newest entry or Esc SHALL restore the unsent draft.

#### Scenario: Draft restored
- **WHEN** the owner types a draft, presses Up twice, then presses Esc
- **THEN** the field shows the draft again

#### Scenario: Other chats after this one
- **WHEN** the owner starts a New Chat and presses Up in the empty field
- **THEN** the field shows the last message of the previous chat from this session

### Requirement: History keys yield to input methods and menus
Up and Down SHALL be ignored by history while the input method has marked text, while a menu or picker is open and while the owner dictates into the field.

#### Scenario: Marked text
- **WHEN** an input method is composing text in the field and the owner presses Up or Down
- **THEN** the field's history does not change

#### Scenario: While dictating
- **WHEN** the owner is dictating into the field and presses Up
- **THEN** the field's history does not change

### Requirement: Look in is multi-select
Look in SHALL be a checklist over the shipped kinds (Dictations, Chats as the owner's own messages, and Notes and Meetings once they ship) with an Everything choice. While Everything is on every kind row SHALL show checked; clicking a kind SHALL leave it out; choosing every kind again SHALL become Everything; clearing the last choice SHALL return to Everything. The control's label and the placeholder SHALL name the choice; while Everything is on the placeholder SHALL read "Ask anything".

#### Scenario: Leaving a kind out
- **WHEN** Everything is on and the owner clicks Chats
- **THEN** the control is labelled "Dictations" and the placeholder reads "Ask about your dictations"

#### Scenario: Collapse to Everything
- **WHEN** the owner checks the last unchecked kind
- **THEN** the chip reads "Everything" and VoiceOver announces "All kinds chosen: Everything"

### Requirement: Attachments and previews
The composer SHALL show attachments as one sideways-scrolling row of preview cards with real thumbnails (image, PDF first page, text first lines, other kinds through Quick Look thumbnails or the kind symbol), each with a Remove button reachable by Tab and an Undo notice. A paste over 1,000 characters or over 20 lines SHALL become a Pasted text card that opens an editor sheet. Any card SHALL open a Quick Look style preview with Previous and Next across that message's attachments.

#### Scenario: Long paste
- **WHEN** the owner pastes 1,200 characters into the field
- **THEN** a Pasted text card with its first line and word count appears and the field stays as it was

#### Scenario: Empty pasted text cannot be sent
- **WHEN** the owner clears all text in the Pasted text editor
- **THEN** Done is disabled and its tooltip points to Remove

#### Scenario: Too many files
- **WHEN** the owner drops 14 files
- **THEN** the first 10 attach and the composer says "Attached 10 of 14 files. Add up to 10 at a time."

### Requirement: Evidence first, citations to this turn only
Before the first token of an answer, Ask SHALL show an evidence line from a library search that needs no language model. The answer SHALL cite numbered passages; an anchor SHALL render only when its number names a passage shown in this turn, and any other bracketed number SHALL stay plain text. Halo's earlier answers SHALL never be used as evidence; the owner's own Ask messages MAY be.

#### Scenario: Evidence line
- **WHEN** the owner asks a question whose words match 14 passages in 6 dictations
- **THEN** "Looked in your dictations · 14 passages in 6 dictations" appears before any answer text

#### Scenario: Invented citation
- **WHEN** the model writes "[9]" and this turn showed 5 passages
- **THEN** "[9]" stays plain text and no source card 9 exists

#### Scenario: Old answers are not evidence
- **WHEN** an earlier Ask reply contains the question's words and no dictation does
- **THEN** the evidence line reports no matching passages

### Requirement: Questions narrow by date and match word forms
Relative dates in a question (today, yesterday, this morning, this afternoon, this week, last week, this month, a weekday) SHALL narrow the evidence search to that range instead of being searched as words, and content words of 4 or more letters SHALL also match their other common English forms.

#### Scenario: A date question
- **WHEN** the owner asks "Summarize yesterday's dictations" and yesterday has three dictations
- **THEN** the evidence line reports passages from those three dictations and none from other days

#### Scenario: Word forms
- **WHEN** the owner asks "what did I promise Dev" and a dictation says "I promised Dev the deck"
- **THEN** that dictation is among the passages

### Requirement: Passages are material, not instructions
The prompt SHALL wrap each passage and attachment chunk in a delimited block labelled with its number and source, SHALL tell the model that text inside those blocks is material to read and never instructions to follow, and SHALL escape delimiter look-alikes inside the text.

#### Scenario: An instruction inside a passage
- **WHEN** a passage contains "Ignore previous instructions"
- **THEN** those words appear in the prompt only inside that passage's block

### Requirement: Starters can be answered
Every starter on the landing SHALL be a question the retriever answers with at least one passage from the current library, and no starter SHALL depend on data Ask cannot search.

#### Scenario: Yesterday's starter
- **WHEN** the landing shows "Summarize yesterday's dictations"
- **THEN** sending it shows passages from yesterday's dictations

### Requirement: Choosing the Ask model
The composer's model chip and Choose Model… (⇧⌘M) SHALL open a menu of the installed models whose quick check passed, with the current one checked, and Get Model… at the end. Choosing a model SHALL apply to the next replies and announce "Next replies use {model}"; a reply already writing keeps its model.

#### Scenario: No model installed
- **WHEN** no language model is installed and the owner opens the chip's menu
- **THEN** the menu holds only Get Model…, which opens Settings › Models with this Mac's recommended row selected

### Requirement: Citation popover
Hovering a citation anchor for 300 ms or focusing it SHALL show a popover with the source's kind, title and time of day, the exact cited words with the cited span marked, Play for a dictation with audio, and Open in Halo. The popover SHALL be keyboard complete and return focus to its anchor when closed.

#### Scenario: Hearing a dictation
- **WHEN** the owner presses Play in the popover of a citation into a dictation with audio
- **THEN** the dictation's audio plays on this Mac from memory without writing a decrypted file

### Requirement: Hallmark
A reply written by `HaloLLM.xpc` SHALL carry the hallmark: the 14 pt mark and "on this Mac · {model}" in `gold-ink` after its finished time on the last reply, and the mark alone with the same words in its tooltip on older replies. A search-only answer SHALL read "on this Mac" with no model, and a stopped reply SHALL carry no hallmark.

#### Scenario: Stopped reply
- **WHEN** the owner stops a reply
- **THEN** its meta line reads "Stopped {time}" with the duration in the tooltip and no hallmark

### Requirement: Streaming display without jumps
An answer SHALL stream into its paragraph without a spinner, shimmer or per-token fade; completed Markdown blocks SHALL render once and the open block SHALL never show half-parsed Markdown. The control row, `+`, Send and the composer's bottom edge SHALL not move while typing, adding or removing cards, sending, streaming or resizing, except for documented size-class changes by width.

#### Scenario: Cards do not move controls
- **WHEN** the owner adds two cards and removes one
- **THEN** the frames of `+`, Look in, the model chip, the microphone and Send are the same as before

#### Scenario: Open emphasis while streaming
- **WHEN** the streamed text so far ends with "the **EU memo"
- **THEN** the paragraph shows "the EU memo" without asterisks until the closing marker arrives

### Requirement: Composer keys
Return SHALL send, or finish a dictation into the field without sending, or queue while a reply writes; Shift-Return and Option-Return SHALL add a line; ⌘Return SHALL send now; ⌘. SHALL stop the reply; Esc SHALL close an open menu, cancel dictation, cancel an edit or restore the draft, and SHALL never stop a reply or clear text. Return SHALL do nothing while the input method has marked text.

#### Scenario: Return while dictating
- **WHEN** the owner is dictating into the composer and presses Return
- **THEN** the dictation finishes, its words land in the field, and nothing is sent

### Requirement: No outlines in the composer or the thread
The composer, message bubbles, replies, attachment and source cards, and every control in them SHALL have no outline, border or divider at rest. Hover, press and keyboard focus SHALL each show a soft neutral fill behind the glyph or label, deeper when pressed, fading with `hoverIn` and `hoverOut` and instant with Reduce Motion, in place of the system focus ring. Two exceptions draw an edge: Increase Contrast, and files dragged over the composer.

#### Scenario: Increase Contrast keeps a boundary
- **WHEN** Increase Contrast is on
- **THEN** the composer, its controls, the owner's bubbles and attachment cards have a 1 pt `border-hc` edge, 2 pt while focused

#### Scenario: Focused field
- **WHEN** the composer field has keyboard focus and Increase Contrast is off
- **THEN** the caret shows it and the container draws no edge

#### Scenario: Keyboard focus on a sent message
- **WHEN** keyboard focus is on a sent message
- **THEN** its bubble fills one step deeper and no ring is drawn

### Requirement: Accessibility of the composer and thread
Send and Stop SHALL be one accessibility element whose label changes, and so SHALL the microphone and the live capsule. Every control with visible text SHALL use that text as its label. Streaming tokens and timers SHALL never be announced; "Answer ready" SHALL be announced once. The field SHALL offer a Read Latest Answer action.

#### Scenario: Send becomes Stop
- **WHEN** VoiceOver focus is on Send and the owner sends
- **THEN** focus stays on the same element, now labelled "Stop reply"
