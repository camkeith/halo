# Spec Delta: notes-editor

## Purpose

Define the optional editable presentation of a Halo Markdown note, the evidence required to ship it, and what stays available when it does not qualify.

## MODIFIED Requirements

### Requirement: Styled source mode and Reading view
A note SHALL open in styled Source unless qualified Live Preview is the owner's default under an approved setting. Source SHALL show dimmed syntax, styled roles and ink underlines for links (dotted if unresolved), never in accent or gold. The picker SHALL retain Source and Reading. Reading SHALL render the same note, retaining the top visible source block. Mode changes SHALL NOT edit the text. Without Live Preview, ⇧⌘E SHALL retain the Source/Reading toggle.

#### Scenario: Switch modes at a heading
- **GIVEN** the approved three-mode chord behavior
- **WHEN** the owner presses ⇧⌘E while editing near the third heading in Source or qualified Live Preview
- **THEN** Reading shows the same heading at the top and the stored body is unchanged
- **AND** pressing ⇧⌘E again returns to the previous editing mode

#### Scenario: Open directly in Reading
- **GIVEN** the approved three-mode chord behavior and an editable note opened directly in Reading
- **WHEN** the owner presses ⇧⌘E without a previous editing mode for this note
- **THEN** the note switches to the effective editing default, or Source if there is no valid configured default

#### Scenario: Stale or unknown default preference
- **WHEN** the saved default is Live Preview but Live Preview is withheld, or the stored value is unknown
- **THEN** the note opens in Source, and if Live Preview is withheld, neither its picker option nor its Settings row is shown
- **AND** the preference stores no note identity, selection or text

### Requirement: Text size
⌘+, ⌘− and ⌘0 SHALL scale text in Source, Reading and qualified Live Preview through one `ReadingStyle`, from SF Pro 12 to 20 with 14 as the default. The chosen size SHALL persist across launches.

#### Scenario: Bigger text
- **WHEN** the owner presses ⌘+ twice from the default size in Source, Reading or qualified Live Preview, then presses ⌘0
- **THEN** the body grows from 14 to 17 points and returns to 14, and the stored body is unchanged

#### Scenario: Text size carries across modes and launches
- **WHEN** the owner sets a nondefault size in Live Preview, switches to Source or Reading, and relaunches Halo
- **THEN** the same size remains selected in the shared `ReadingStyle` and the stored body is unchanged

### Requirement: Remote images only on a click
Nothing rendered in a note SHALL fetch a remote resource without a click. Reading SHALL retain "Load image", "Leaves this Mac: <host>" and "Load All (n)" for multiple HTTPS images and ask before loading third-party or mixed content. In rendered views, plain HTTP images SHALL be browser links, never loaded. Live Preview SHALL show an inert HTTPS placeholder until the owner invokes the approved explicit action (design O6).

#### Scenario: Remote image in an opened note
- **WHEN** a note with an HTTPS image is opened in Reading or Live Preview and no explicit load action is invoked
- **THEN** the image loader is never called, even on scroll or mode switch
- **AND** if Show in Reading is approved, that action only switches modes and does not load the image
- **AND** if inline load is approved instead, it remains unavailable until the shared Offline policy is in force and uses the same host disclosure and consent as Reading

#### Scenario: Tainted remote image
- **WHEN** the owner presses Load on a remote image inside pasted text
- **THEN** a confirmation names the host before any request is made

#### Scenario: Plain-http image
- **WHEN** a note contains a plain HTTP image
- **THEN** it is shown as a browser link and offers no Load control

## ADDED Requirements

### Requirement: Qualification before availability
Halo SHALL expose Live Preview only after the TextKit 2 spike and integrated implementation pass the typing and correctness gates and the owner approves availability. Styled Source and Reading SHALL remain available even if Live Preview is withheld.

#### Scenario: Measure the typing gate
- **WHEN** the spike or integrated editor is measured through viewport layout on a 50,000-word note
- **THEN** both Live Preview and matched Source stay strictly below 16 ms p95 and 33 ms p99 (15a's own p99 bound), with no TextKit 1 fallback
- **AND** the same limits hold on at least 500 matched edits with active autocomplete and decoded local inline images visible in Live Preview

#### Scenario: Spike or candidate does not qualify
- **WHEN** the spike is missing, inconclusive, or reaches 16 ms at p95, the interoperability receipt is absent without an owner waiver, or the candidate fails a required gate
- **THEN** no Live Preview control, setting or shipped-feature claim appears
- **AND** Notes still offers styled Source and Reading without Live Preview

#### Scenario: Qualified candidate
- **WHEN** a release candidate includes qualifying spike and integrated evidence and the change is approved to ship
- **THEN** Live Preview is an optional editing mode and Source is the initial default
- **AND** the owner can choose the default under Settings › Notes only if the setting is approved for v1; otherwise opt in through the note's picker

### Requirement: Interoperability qualification evidence
The qualified candidate SHALL reference the report-14 section 3.3 receipt for a 1,000-note Export, Obsidian 1.15.1 and Import round trip with zero link breaks and zero property-type changes, or an explicit owner waiver for the missing receipt with rationale. A waiver SHALL NOT count as a passed round trip, override a failed run or replace any editor gate.

#### Scenario: Only the vault writer and reader have been exercised
- **WHEN** the only receipt is the 15b portable round trip plus a manual offline Obsidian open
- **THEN** the versioned interoperability receipt remains pending, and without an explicit owner waiver Live Preview is withheld

### Requirement: One editable Markdown source
Live Preview SHALL share Source's TextKit 2 buffer and Markdown offsets. It SHALL hide supported syntax off the caret line, reveal source lines touched by a caret, selection or marked text, and leave unsupported or unresolved syntax literal. Presentation SHALL NOT change text, taint, dirty state or Undo history. Real edits SHALL use the Source edit and save paths.

#### Scenario: Caret, selection and IME can reach the delimiters
- **GIVEN** formatted emphasis and a resolved wikilink on neighboring lines
- **WHEN** the owner navigates by keyboard or click, extends a selection across both lines, or composes marked text with an IME
- **THEN** the affected lines show their Markdown and the caret, selection and composition address the canonical source positions without skipping or inserting characters
- **AND** when the owner leaves those lines, the supported markup renders again without creating an edit or Undo entry

#### Scenario: Modes and save round trip
- **GIVEN** a note containing YAML properties, Unicode, code, heading and block links, and mixed-provenance text
- **WHEN** the owner switches among Source, Live Preview and Reading without editing
- **THEN** no body, taint, version or derived index changes because of the presentation switch
- **AND** the top visible source block and last editable selection survive the round trip back to an editing mode, or fall back to the nearest valid source position if the note changed externally

#### Scenario: Editing commands retain their meaning
- **WHEN** the owner completes `[[`, uses find and replace, copies selected Markdown, applies a Format command, pastes, dictates into the editor, or invokes Undo or Redo in Live Preview
- **THEN** the same edit, selection, paste provenance and journal behavior applies as in Source, with no extra edit from rendering

#### Scenario: External update supersedes an older render plan
- **WHEN** a background plan returns after an edit, busy reload, mode change or note closure invalidates it
- **THEN** the stale plan is discarded and cannot repaint another revision, reopen a resource or change selection

### Requirement: Native viewport work stays bounded
Live Preview SHALL re-scan at most the edited block on the main thread for each keystroke. It SHALL use cached spans for caret-only presentation changes, and defer downstream parsing and layout reconciliation to generation-checked, bounded work. Deferrable preview work SHALL yield through the integrated 15a notes work gate, SHALL NOT create a second gate, and SHALL NOT add any wait to capture or insertion.

#### Scenario: Opening a fence in a long note
- **WHEN** inserting a fence alters the state of following blocks in a 50,000-word note
- **THEN** the edit scans only its block on the main thread, affected unresolved spans remain literal until ready, and downstream work is planned away from the keystroke and applied in bounded viewport-first batches
- **AND** new background batches pause while the notes work gate is held for dictation

### Requirement: Dictation non-interference before shipping
Halo SHALL qualify deferrable Live Preview work on the shared paired G0 path before merging or shipping a candidate that includes that work. This supplementary result SHALL NOT substitute for a release G0 condition.

#### Scenario: Supplementary load is active
- **WHEN** the integrated candidate runs the owner-approved supplementary `notes-live-preview` arm against paired idle
- **THEN** the receipt demonstrates actual preview work, guard park and resume, and passing shared non-interference limits
- **AND** a no-op or index-only arm does not qualify the feature

### Requirement: Resource and accessibility boundaries
Live Preview SHALL use the authorized local attachment resolver and leave unavailable attachments literal. Rendering and navigation SHALL NOT make requests or open URLs. Explicit links SHALL use the Notes policy. The editor SHALL retain provenance cues, expose visible text, images and mode choices to keyboard and VoiceOver, and keep canonical Markdown accessible in Source.

#### Scenario: Authorized image and purged image
- **WHEN** an authorized local image is visible off the caret line
- **THEN** it renders inline without network access and has an accessible description
- **AND** moving the caret onto its source line reveals the original reference; a purged image cannot be resurrected by an old preview plan or image cache
