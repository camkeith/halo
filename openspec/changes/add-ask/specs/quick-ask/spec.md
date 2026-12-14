# Spec Delta: quick-ask

## Purpose

Defines the Quick Ask panel: summoning it over any app, its placement and upward growth, its header, dismissal that never loses work, Open in Halo, and its status item entries.

## ADDED Requirements

### Requirement: Summoning Quick Ask
Halo SHALL show Quick Ask, a non-activating floating panel with the composer focused, from the status item's "Ask Halo…" and from the global chord ⌃⌘K once the owner has seen and kept checked the row "Ask from any app with ⌃⌘K". Halo SHALL NOT register the chord before that. When macOS does not accept the chord, Settings › Ask SHALL say "macOS didn't accept ⌃⌘K. Record another shortcut." with the recorder open. The island dial SHALL also open Quick Ask.

#### Scenario: Chord over another app
- **WHEN** TextEdit is frontmost and the owner presses ⌃⌘K
- **THEN** Quick Ask appears with its field focused while TextEdit stays the active app with its menu bar

#### Scenario: Chord not yet seen
- **WHEN** the owner has never seen the ⌃⌘K row
- **THEN** ⌃⌘K is not registered and the status item's "Ask Halo…" shows no key equivalent

### Requirement: Panel geometry and growth
With no thread the panel SHALL be exactly the composer card. Its bottom edge SHALL stay fixed and it SHALL grow only upward, to a height cap below the top of the visible frame, past which the thread scrolls. The composer's control row SHALL never move on screen during the first send, growth, or changes to the composer at the cap.

#### Scenario: First send
- **WHEN** the owner sends the first message in an empty panel
- **THEN** the header and thread appear above the composer by growing the panel upward while Send stays at the same screen position, and the first bubble appears at its final right-aligned position with no horizontal motion

### Requirement: Header
After the first send the panel SHALL show a header with Close, the chat title (wrapping to two lines before it would cut), Open in Halo (⌘J, Ask About This applied to the panel's chat) and New Chat (⌥⌘N), each icon button with a tooltip naming its shortcut. The panel's microphone tooltip SHALL name the dictation key ("Hold {key} to dictate"). The empty panel SHALL show Open in Halo in the composer's row.

#### Scenario: Open in Halo
- **WHEN** a reply is writing in the panel and the owner presses ⌘J
- **THEN** Halo activates, the main window shows the chat in Ask with its draft and attachments, the reply keeps streaming there, and the panel hides

### Requirement: Dismissal keeps everything
Esc, ⌘W, the chord while the panel is key, and a click outside SHALL hide the panel, keeping the draft, attachments, Look in and any running reply. A click outside SHALL NOT hide it while a drag that began outside is in flight or while the owner dictates into it. Halo SHALL NOT activate, so the previous app keeps focus.

#### Scenario: Click outside with a draft
- **WHEN** the owner types a draft, clicks in another app, and presses ⌃⌘K again
- **THEN** the panel shows the same draft

#### Scenario: Drag a file in
- **WHEN** the owner starts dragging a file in Finder while the panel is shown
- **THEN** the panel stays as a drop target and the file attaches when dropped on it

### Requirement: Idle reset and Continue
Summoning the panel after the Settings › Ask idle time (default 15 minutes) with no running reply SHALL start a new chat, carrying over a non-empty draft. The status item menu SHALL list "Continue: {title}" while a recent panel chat exists: the chat the hidden panel holds, or the one an empty composer replaced (the idle reset or New Chat). A chat moved to Trash or erased SHALL leave the panel and the menu.

#### Scenario: After lunch
- **WHEN** the panel was hidden for 40 minutes with an empty draft and the owner summons it
- **THEN** it shows an empty composer, and the status item lists "Continue: {previous title}"

### Requirement: First summons hint
For the first three summons the panel's placeholder SHALL read "Ask Halo. Esc hides this and keeps your draft."

#### Scenario: Fourth summons
- **WHEN** the owner summons the panel for the fourth time
- **THEN** the placeholder names the Look in choice instead
