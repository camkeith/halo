# Proposal: add-notes-vault

## Why

The Notes editor keeps Halo Markdown, attachments and versions in the encrypted library. That protects the canonical copy, but it does not let someone bring their notes with them or take them out again. Row 15b of [the synthesis](../../../docs/research/00-synthesis.md#10-ordered-openspec-changes-for-v1) makes three explicit, owner-controlled operations v1 requirements: import Markdown notes, export an Obsidian vault with optional Git history, and Export everything. A folder pick is permission for that operation, not a connection, a trust decision, or consent to sync. The library stays canonical and encrypted (D15, D26, D27, §8.3, §8.9 and §8.11).

## What Changes

- **Import Markdown notes.** Copy a selected Obsidian vault or Markdown folder, including Apple Notes' per-note Markdown exports and adjacent same-named attachment folders. Preserve Halo Markdown and supported properties, tags, aliases, links, embeds and attachments. Resolve source links before adding folder-path suffixes to conflicting titles. Index accepted copies through the Notes writer and journal; leave the input unchanged. Keep unsupported Obsidian content inert and report what did not import or render. Imported content is third-party by default; explicit trust is limited to the exact selected batch and never clears a clipping.
- **Sources and first run.** Ship Sources as a nonprimary library destination with import status, another import action and Forget this source. Offer recovery-key verification, Markdown import and both Apple Notes conversion routes independently in the first Home sheet. Vault owns the shared recovery write gate and validated restore for the interim store; if verification is skipped, require it at the next explicit Notes write or import. Other Notes writers and Release Pipeline consume this same gate. Use `recovery.bin` without moving the store or changing signing. Apple Notes outbound help uses the single Offline policy first implemented by `add-model-browser`; local instructions do not depend on it.
- **Export as Obsidian vault.** Write Markdown and attachments to an owner-picked folder, with stable `halo-id` values and links based on the exported paths. A successful re-export retires only verified Halo-owned outputs that no longer belong, including purged notes and old managed history. It does not touch unrelated, independently edited or separately copied files. The optional “Include history as a git repository” checkbox adds a separate bare repository containing retained, eligible note versions in one version 2 pack and idx v2, written by Halo without Git installed and with no remote. The checkbox is off by default.
- **Export everything.** Write a documented, versioned JSON Lines bundle of the owner-authored data available in this build, with portable attachment payloads and explicit scope and exclusions. Ask threads become Markdown once their owning feature ships. Both export actions explain what becomes plaintext and that Spotlight, backup or a sync folder may expose it. Neither creates a background feed.
- **One vault path policy and one scheduling gate.** Descriptor-scoped I/O, safe pathname mapping, manifest ownership checks, and Git tree validation serve both exports and the import reader, with a reusable seam for 15d. Import, indexing and export stay off the hotkey path and run within the paired G0 gate before merge.

## Capability

- `notes-vault`: owner-controlled import, source provenance and Forget, recovery confirmation, portable exports, retained Git history, and their shared filesystem boundary.

## Dependencies

- Integrated at `c67bcb47a8115270aa48be6826f3e820b796836f`: `add-dictation-cleanup` (11, `make g0`), `add-library-views` (15, Sources registry and owner-view seam), `add-change-journal` (9a), `add-local-store` (9), and the guard from `add-llm-service` (13).
- Required integrated contracts: `add-notes-editor` (15a), reviewed at `53c8cefc9daec3a98988c8158f5cec7bd72bd10f`, plus the actual predecessor migration chain, verified editor bridge and shared guard. Reuse the parser, title uniqueness and note/attachment/index APIs, not a second Notes implementation. The provisional Vault slot is `v12-notes-vault`; the single data owner binds the final ordinal at integration. See the design's Owner decisions for pending dispositions and rollout gates.

## Out of scope

- Live preview (15c), Mirror and read-only Connected vault including bookmarks and relaunch access (15d), two-way sync, watched folders and automatic re-import. No Apple Notes database or permission access; use an explicit file export or the documented external bulk conversion route.
- Meeting/transcript vault export and citations (17), layer E link-valued relationship properties with validity and Calendar/Contacts in the first-run sheet (18a), Ask-thread Markdown and later logical tables (19 or the change that ships the table). No placeholders or dependency on these producers; each producer adds its exporter when it lands. No embeddings or agent tools for vault operations.
- Scheduled sealed export is a row 15b **should**, not part of the must path. Recommend deferral pending O2; any approved follow-up must seal to a public key derived from the owner's recovery key, prove offline recovery, and never fall back to plaintext. Shipping group container, data-protection keychain and provisioning stay with row 24.
