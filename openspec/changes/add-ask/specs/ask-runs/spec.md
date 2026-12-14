# Spec Delta: ask-runs

## Purpose

Defines how Ask runs answers: an app-side runner that owns runs, background chats writing at once within a per-tier cap, persistence of partial answers, Stop and queued messages, model readiness states, notices and quitting.

## ADDED Requirements

### Requirement: Runs outlive views
An Ask run SHALL belong to the app's `AskRunner`, not to a view. Switching chats, hiding Quick Ask and closing the main window SHALL NOT stop a run, and reopening the chat SHALL show the text so far and keep streaming into it.

#### Scenario: Switching chats
- **WHEN** a reply is writing in chat A and the owner opens chat B and sends a message
- **THEN** both replies keep writing and chat A shows its full text when the owner returns to it

#### Scenario: Closing the window
- **WHEN** the owner closes the main window while a reply writes
- **THEN** the reply finishes and is stored in the library

### Requirement: Concurrent chats with a per-tier cap
Ask SHALL let several chats write at once, up to 1 on an 8 GB Mac, 2 on 16 GB, 3 on 32 GB and 4 on 48 GB and up. A run beyond the cap SHALL wait in arrival order, showing "Waiting · starts after {title}" with its place and Cancel, and SHALL start when a running chat ends. Dictation SHALL still pause every chat.

#### Scenario: Fourth chat on 32 GB
- **WHEN** three chats are writing on a 32 GB Mac and the owner sends in a fourth
- **THEN** the fourth shows "Waiting · starts after {title of the oldest running chat}" and starts writing when one of the three finishes

#### Scenario: Dictation preempts chats
- **WHEN** the owner holds the dictation key while two chats are writing
- **THEN** both show "Paused while you dictate" within one generation step and resume after the dictation settles

### Requirement: Chat state is visible
Each chat row in Recent, the chat list and the status item's Continue row SHALL show Writing with a Martian Mono timer, Waiting, or an unread dot when a reply finished while no view showed it. The sidebar's Ask row SHALL show the number of writing and waiting chats. When a reply finishes unseen, Halo SHALL post an app toast "Answer ready" with Open, and when a reply ends unseen with a failure, "Ask could not finish a reply" with Open. Neither toast SHALL name the chat or show its words.

#### Scenario: Unread dot
- **WHEN** a reply finishes in a chat the owner is not viewing
- **THEN** the chat's row gets an unread dot, the toast "Answer ready" appears with Open, and opening the chat clears the dot and retires the toast

### Requirement: Answer-ready notice goes where the owner looks
The answer-ready notice SHALL be one app toast through Halo's toast presenter, in Halo's key window when Halo is active and otherwise in the passive toast panel, with the notch's toast cue, and never a status menu row. A chat on screen in the active, key main window or a visible Quick Ask panel SHALL get no toast. Open SHALL open the chat in Halo, or reopen Quick Ask on it when the chat lives in Quick Ask.

#### Scenario: Halo in the background with the window open
- **WHEN** the main window is open behind another app and a reply finishes unseen
- **THEN** the toast appears in the passive toast panel, not in the hidden window, and the notch cues it


#### Scenario: Quick Ask chat
- **WHEN** a reply finishes in a Quick Ask chat after the panel was hidden and the owner chooses Open
- **THEN** Quick Ask reopens on that chat over the current app

### Requirement: An answer's toast retires with its chat
Seeing, opening or deleting a chat SHALL retire its answer toast, visible or queued.

#### Scenario: Chat deleted
- **WHEN** a chat with an unseen reply's toast is moved to Trash
- **THEN** the toast is retired

### Requirement: Notch parity for Ask
Every Ask state shown in the status item SHALL have a notch rendition or a recorded, reasoned exclusion. The notch dial at rest SHALL offer Quick Ask, mirrored by the status item's "Ask Halo…".

#### Scenario: Quick Ask from the dial
- **WHEN** the owner opens the island dial and chooses Quick Ask
- **THEN** Quick Ask appears over the current app with its field focused

#### Scenario: Parity check
- **WHEN** the parity test enumerates Ask's status item rows
- **THEN** each has a notch rendition or is listed with its reason as an exclusion

### Requirement: Working ring on the island
While the island is at rest and some chat has been writing or waiting for 30 s, the island SHALL show a quiet working ring with the count of chats working. The ring SHALL move only while a chat writes (one short arc at a constant rate, never gold, no pulse or glow) and SHALL be a still with Reduce Motion. Dictation SHALL take the island back at once.

#### Scenario: Two chats working
- **WHEN** two chats have been writing for 30 s and Show Halo in is Notch
- **THEN** the island shows the working ring with "2", and VoiceOver reads "Writing in 2 chats"

#### Scenario: Dictation takes the island
- **WHEN** the working ring shows and the owner presses the dictation key
- **THEN** the ring hides in the same update and the island shows the dictation

### Requirement: Partial answers survive
While a reply writes, its text SHALL be written to the library at least once per second. A reply that was writing when Halo quit or crashed SHALL show as stopped with "Halo quit while this was writing." and Retry at the next launch.

#### Scenario: Crash during a reply
- **WHEN** Halo is killed while a reply has written two paragraphs
- **THEN** after relaunch the chat shows those paragraphs as a stopped reply with Retry

#### Scenario: The library refuses the final write
- **WHEN** a reply finishes and Halo cannot save it to the library
- **THEN** Ask frees its model slot, keeps the full answer in memory and offers Save Reply. Retrying saves the same reply without calling the model again or sending any queued follow-up

### Requirement: Stop and queued messages
Stop (the button or ⌘.) SHALL end the reply and keep its partial text as stopped. Stop All SHALL stop every running reply. Return while a reply writes SHALL queue one message under it with Send Now and Remove; a second Return SHALL append to it; the queued message SHALL send when the reply ends or is stopped.

#### Scenario: Send Now
- **WHEN** a message is queued and the owner presses ⌘Return
- **THEN** the running reply stops with its text kept and the queued message is sent

### Requirement: An answer never dead-ends
With no language model installed, Ask SHALL answer with the matching passages as cited source cards and a notice offering Get Model…, and Send SHALL stay enabled. While the Ask model is downloading, Ask SHALL answer with passages at once and keep a waiting reply that runs when the model is ready. Loading, a failed model file check, memory waits, not enough memory, service exits and a blocked microphone SHALL each show one sentence with one action, and none SHALL clear the draft or the question.

#### Scenario: No model
- **WHEN** the owner sends a question on a Mac with no language model
- **THEN** the turn shows the evidence line and the passages with "on this Mac" and no model name, and the composer's notice offers Get Model…

#### Scenario: Model downloading
- **WHEN** the owner sends while the Ask model is downloading
- **THEN** passages show at once and the reply reads "Answers when {model} is ready", then writes when the download and its quick check finish

#### Scenario: Model check failed
- **WHEN** the Ask model fails its file check while loading
- **THEN** the turn reads "{model} didn't load because its file check failed." with Open Models

#### Scenario: Microphone not allowed
- **WHEN** the owner clicks the composer's microphone without microphone permission
- **THEN** a one-line popover reads "Halo needs microphone access to dictate." with Open Settings

#### Scenario: Service quit
- **WHEN** the language model service exits while answering
- **THEN** the turn reads "The model service quit while answering. Your question is kept." with Retry

### Requirement: A smaller model for one reply
When the Ask model does not fit in memory and a smaller installed model that passed its quick check would fit, the not-enough-memory turn SHALL offer "Use {smaller} for This Reply", which runs only that reply on the smaller model and does not change Settings › Ask.

#### Scenario: Not enough memory with a smaller model
- **WHEN** the Ask model does not fit after the 30 s wait and a smaller qualified model is installed that fits
- **THEN** the turn reads "Not enough free memory for {model} right now ({n} GB needed, {m} GB free)." with "Use {smaller} for This Reply", and choosing it writes this reply on the smaller model without changing Settings › Ask

### Requirement: Content-free notifications
When Settings › Ask's notification setting is on and Halo is not the active app, a finished reply SHALL post one system notification reading "An answer is ready in Halo." with no chat title or text. Halo SHALL request notification permission only when the owner turns the setting on.

#### Scenario: Setting off
- **WHEN** the setting is off and a reply finishes while Halo is in the background
- **THEN** no system notification is posted

#### Scenario: Setting on
- **WHEN** the setting is on and a reply finishes while Halo is not the active app
- **THEN** one notification is posted whose title and body contain no chat title and no chat text, and whose body reads "An answer is ready in Halo."

### Requirement: Quitting while a reply writes
Quitting Halo while any reply is writing SHALL ask "A reply is still writing." with Wait and Quit; Quit SHALL keep every partial reply as stopped.

#### Scenario: Quit chosen
- **WHEN** the owner chooses Quit in that alert
- **THEN** Halo stops every run, stores their partial text as stopped, and quits

#### Scenario: Quit with an unsaved reply
- **WHEN** a reply is still in memory after a library write failure and the owner quits
- **THEN** Halo retries the write. If it still cannot save, Halo stays open and explains how to retry

### Requirement: Ask logs codes and counts only
Ask SHALL never log questions, answers, titles, passages, excerpts, attachment names or contents. Its log lines SHALL carry codes and counts only.

#### Scenario: A run's log line
- **WHEN** a run finishes
- **THEN** one line like `ask run state=done passages=12 items=6 ttftMs=1480 ms=4210 model=<id>` is logged and no text of the chat appears in the log
