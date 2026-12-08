# Proposal: add-notes-live-preview

## Why

Styled Source shows the Markdown even when the reader is not editing that line; Reading shows the rendered note but is not the typing surface. Live Preview would let the owner read formatted text and edit it in place. Synthesis section 10 row 15c makes this a v1 should, not a dependency of any other change. Hiding syntax in an editable text view risks slow typing, broken selection and lost text (synthesis D1, D26 and R26; `docs/research/14-second-brain.md` section 3.3). A working Reading view or a passing Source benchmark does not resolve those risks.

## What Changes

- Prototype an editable TextKit 2 projection over the existing Markdown buffer. Measure a 50,000-word note with working autocomplete and visible inline local images. Proceed only after the spike passes the same strict typing gate as Source and proves editing and byte preservation. Repeat the gate on the integrated implementation before shipping.
- If qualified, offer **Live Preview** alongside **Source** and **Reading**. Render supported syntax off the caret line; expose literal Markdown on any line being edited or composed on. Reuse the existing editor, actions and journal, and keep both existing modes available. Settings › Notes can choose the default editing mode; Source remains the default.
- Use the existing attachment and link policies. No passive render, caret movement or mode switch loads a remote resource. Live Preview presents a remote resource placeholder and directs the owner to Reading for the existing explicit load flow.
- If the spike fails, is inconclusive or is not run, leave Live Preview unshipped: no control, no setting, no product claim. v1 ships the existing styled Source and Reading views. If the integrated candidate regresses, the same stop rule applies.

## Capabilities

- Modified capability: `notes-editor`. Updates row 15a's mode-switch requirement and adds Live Preview's conditional rendering, editing, privacy and acceptance requirements; the rest of 15a's contract remains in force.

## Out of Scope

- Changes to Halo Markdown, SQLCipher, versions, taint encoding, graph, indexing, attachment storage, note permissions or dictation policy. No rendered text is saved as a note body or written to a preview cache on disk.
- Vault import, export and Obsidian interoperability tooling (`add-notes-vault`, 15b); Mirror or Connected vault (15d); hover previews, tabs and split views; new Markdown constructs, network clients, browser surfaces or a rich-text storage model.
- Replacing Source or Reading, or making meetings, Notes, vault exchange or the v1 release depend on Live Preview.

## Dependencies and Impact

- Only direct prerequisite: `add-notes-editor` (15a), read from unmerged `feature/add-notes-editor` at `445fecb746dc509c2489bbec237d859b37184d45`. Integrate against the accepted 15a tree; the cited pin is design evidence, not a merge or acceptance receipt.
- Affected after the spike: `HaloUI` note rendering and tests, app note mode/menu/settings wiring, whole-window fixtures and docs. No dependency additions or pin changes, no migration slot, and no new release G0 condition. See design.md for the shared-file handoff and supplementary G0 coverage for preview work.
