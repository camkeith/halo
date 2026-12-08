# Spec Delta: notes-editor

## Purpose

Define the optional editable presentation of a Halo Markdown note, the evidence required to ship it, and what stays available when it does not qualify.

## MODIFIED Requirements

### Requirement: Styled source mode and Reading view
A note SHALL open in styled Source unless qualified Live Preview is the owner's default. Source SHALL show dimmed syntax, styled roles and ink underlines for links (dotted if unresolved), never in accent or gold. The picker SHALL retain Source and Reading. ⇧⌘E SHALL toggle read-only Reading with the last editing mode (or the editing default). Reading SHALL render the same note, retaining the top visible source block. Mode changes SHALL NOT edit the text.

#### Scenario: Switch modes at a heading
- **WHEN** the owner presses ⇧⌘E while editing near the third heading in Source or qualified Live Preview
- **THEN** Reading shows the same heading at the top and the stored body is unchanged
- **AND** pressing ⇧⌘E again returns to the previous editing mode

## ADDED Requirements

### Requirement: Qualification before availability
Halo SHALL expose Live Preview only after the TextKit 2 spike and the integrated implementation pass the typing and correctness gates. The typing gate SHALL measure a 50,000-word note with active autocomplete and visible inline local images through viewport layout: p95 strictly below 16 ms and p99 strictly below 33 ms, with no TextKit 1 fallback. The Source control arm SHALL pass the same thresholds. Styled Source and Reading SHALL remain available even if Live Preview is withheld.

#### Scenario: Spike or candidate does not qualify
- **WHEN** the spike is missing, inconclusive, or reaches 16 ms at p95, or the candidate fails a required gate
- **THEN** no Live Preview control, setting or shipped-feature claim appears
- **AND** Notes still offers styled Source and Reading without Live Preview

#### Scenario: Qualified candidate
- **WHEN** a release candidate includes qualifying spike and integrated evidence and the change is approved to ship
- **THEN** Live Preview is an optional editing mode, Source is the initial default, and the owner can choose the default editing mode under Settings › Notes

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
Live Preview SHALL re-scan at most the edited block on the main thread for each keystroke. It SHALL use cached spans for caret-only presentation changes, and defer downstream parsing and layout reconciliation to generation-checked, bounded work. Deferrable preview work SHALL yield to the shared dictation guard and SHALL NOT add any wait to capture or insertion.

#### Scenario: Opening a fence in a long note
- **WHEN** inserting a fence alters the state of following blocks in a 50,000-word note
- **THEN** the edit scans only its block on the main thread, affected unresolved spans remain literal until ready, and downstream work is planned away from the keystroke and applied in bounded viewport-first batches
- **AND** new background batches pause while the dictation guard is held

### Requirement: Dictation non-interference before shipping
Halo SHALL qualify deferrable Live Preview work on the shared paired G0 path before shipping. This supplementary result SHALL NOT substitute for a release G0 condition.

#### Scenario: Supplementary load is active
- **WHEN** the integrated candidate runs the `notes-live-preview` G0 arm against paired idle
- **THEN** the receipt demonstrates actual preview work, guard park and resume, and passing shared non-interference limits
- **AND** a no-op or index-only arm does not qualify the feature

### Requirement: Resource and accessibility boundaries
Live Preview SHALL use the authorized local attachment resolver. Unavailable attachments SHALL stay literal. Rendering SHALL NOT make requests or open URLs. Explicit links SHALL use the Notes policy, and remote image placeholders SHALL direct to Reading without loading. The editor SHALL retain provenance cues, expose visible text, images and mode choices to keyboard and VoiceOver, and keep canonical Markdown accessible in Source.

#### Scenario: Opening or scrolling over an external image
- **WHEN** Live Preview lays out remote image markup, even in first-party text or at a previously approved host
- **THEN** it shows an inert placeholder with a Reading affordance and makes no network request
- **AND** opening Reading still does not load the image; its explicit action remains subject to the existing host consent and shared Offline policy when available

#### Scenario: Authorized image and purged image
- **WHEN** an authorized local image is visible off the caret line
- **THEN** it renders inline without network access and has an accessible description
- **AND** moving the caret onto its source line reveals the original reference; a purged image cannot be resurrected by an old preview plan or image cache
