# Proposal: add-notes-live-preview

## Why

Styled Source shows the Markdown even when the reader is not editing that line; Reading shows the rendered note but is not the typing surface. Live Preview would let the owner read formatted text and edit it in place. Synthesis section 10 row 15c makes this a v1 should, not a dependency of any other change. Hiding syntax in an editable text view risks slow typing, broken selection and lost text (synthesis D1, D26 and R26; `docs/research/14-second-brain.md` section 3.3). A working Reading view or a passing Source benchmark does not resolve those risks.

## What Changes

- Prototype an editable TextKit 2 projection over the existing Markdown buffer. Measure a 50,000-word note with working autocomplete and visible inline local images. Proceed only after the spike passes the same strict typing gate as Source and proves editing and byte preservation. Repeat the gate on the integrated implementation before shipping.
- Resolve the separate report-14 interoperability gate before a qualifying disposition: a 1,000-note Export, Obsidian 1.15.1 and Import receipt with zero broken links and zero property-type changes, or a recorded owner waiver for a missing receipt. The proposed 15b handoff is not yet assigned; this is an evidence gate, not a transfer implementation dependency.
- If qualified and approved, offer **Live Preview** alongside **Source** and **Reading**. Render supported syntax off the caret line; expose literal Markdown on any line being edited or composed on. Reuse the existing editor, actions and journal, and keep both existing modes and shared text-size behavior. Source remains the initial default; a Settings › Notes default editing mode and the three-mode ⇧⌘E behavior await owner decisions.
- Use the existing attachment and link policies. No passive render, caret movement or mode switch loads a remote resource. The recommended remote-image placeholder directs the owner to Reading for the existing explicit load flow; that UX awaits owner approval.
- If the spike fails, is inconclusive or is not run, or required evidence is unresolved, leave Live Preview unshipped: no control, no setting, no product claim. v1 ships the existing styled Source and Reading views. If the integrated candidate regresses, the same stop rule applies.

## Capabilities

- Modified capability: `notes-editor`. Updates row 15a's mode-switch, text-size and remote-image requirements for Live Preview and adds conditional rendering, editing, privacy and acceptance requirements; the rest of 15a's contract remains in force.

## Out of Scope

- Changes to Halo Markdown, SQLCipher, versions, taint encoding, graph, indexing, attachment storage, note permissions or dictation policy. No rendered text is saved as a note body or written to a preview cache on disk.
- Vault import, export and Obsidian interoperability tooling (`add-notes-vault`, 15b); Mirror or Connected vault (15d); hover previews, tabs and split views; new Markdown constructs, network clients, browser surfaces or a rich-text storage model.
- Replacing Source or Reading, or making meetings, Notes, vault exchange or the v1 release depend on Live Preview.

## Dependencies and Impact

- Only direct prerequisite: `add-notes-editor` (15a), rechecked at `d4426399ee567d2115d5395dd0329bfce54006fb` on unmerged `feature/add-notes-editor`, two commits after the initial read. The editor, typing test and work-gate files checked in design.md are unchanged. Integrate against the accepted 15a tree; the cited pin is design evidence, not a merge or acceptance receipt.
- Affected after the spike: `HaloUI` note rendering and tests, app note mode/menu/settings wiring, whole-window fixtures and docs. No dependency additions or pin changes, no migration slot, and no new release G0 condition. The shared ownership handoff and proposed supplementary `notes-live-preview` G0 adapter await PM and registry-owner allocation; D30 still requires evidence for any added background work.
