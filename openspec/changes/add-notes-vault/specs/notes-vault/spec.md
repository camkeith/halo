# Spec Delta: notes-vault

## Purpose

Exchange files by explicit owner action while the canonical notes library and its journal remain encrypted.

## ADDED Requirements

### Requirement: One-shot Markdown import

Halo SHALL import owner-selected Obsidian vaults and Markdown folders, including Apple Notes Markdown with adjacent attachment folders. It SHALL preserve supported note content and relationships, report skipped or unsupported inputs, and journal and index accepted copies. Import SHALL offer progress and cancellation without changing the source or keeping access to it.

#### Scenario: Duplicate note names
- **GIVEN** two source folders contain `Plan.md`, a referring note links to the nearest Plan, and the library already has a live note named Plan
- **WHEN** the owner imports the folder
- **THEN** Halo resolves the source link before applying folder-path title suffixes, preserves its anchor and label, and links to the intended imported note without changing the library's existing Plan
- **AND** an unresolved or tied occurrence is reported and remains unresolved through reindex, restore, reopen, retry and rename unless the owner edits it; a pending occurrence resolves only to its intended committed ID, with no fallback to titles, aliases, Trash or attachment names
- **AND** two path-qualified occurrences with the same basename can resolve independently, with syntax-specific edits and all unrelated bytes unchanged

#### Scenario: Web links and links around an image
- **WHEN** an accepted note contains web or mail links, a remote image, or a link around an image and text
- **THEN** the note imports with those addresses unchanged, never fetched and not counted as unresolved links
- **AND** a link around an image and text binds the picture and the destination to their own targets

#### Scenario: A link on a later line of a paragraph
- **GIVEN** a note whose paragraph goes on in a line with another indent, a tab or no marker, as the second line of a task, list item, quote or callout can
- **WHEN** Halo imports the note, exports it or renames the note it links to
- **THEN** only the destinations of its links change, and every other byte stays as it was
- **AND** a link whose place Halo cannot confirm stays as written and is counted among the unresolved links of the review, or in the sentence after the export

#### Scenario: Links recorded by an older version
- **GIVEN** a note that Halo 0.0.2 indexed with some links at the wrong place, not saved since
- **WHEN** the owner exports an Obsidian vault
- **THEN** every link of that note stays as written, none opens another note than before, and the sentence after the export counts those recorded for an exported note or attachment
- **AND** a link to nothing, to a note in Trash or without a reviewed target does not keep the other links of a note from being rewritten

#### Scenario: Apple Notes attachments and unsupported content
- **GIVEN** an Apple Notes Markdown export beside its attachment folder, alongside supported note properties, unknown YAML and Obsidian plugin content
- **WHEN** the owner imports the selected folder
- **THEN** safe referenced attachments are encrypted internally and still resolve, supported properties retain their type, and unknown syntax and bounded opaque `.canvas` and `.base` files are preserved inertly with a notice and no execution or network access

#### Scenario: Interrupted or cancelled import
- **WHEN** an import ends after some but not all batches committed
- **THEN** committed rows have complete journal, attachment and index state; an uncommitted batch leaves no visible half-note
- **AND** the completion or interrupted state says how many notes actually imported and no job resumes access to the folder on launch
- **AND** explicit retry within the live reviewed operation skips its committed entry IDs; after relaunch a new folder pick and review is a fresh import with a duplication warning, not a resume

#### Scenario: Source has only opaque files
- **GIVEN** an accepted source contains an opaque `.canvas` and no notes
- **WHEN** import commits and Halo reopens and sweeps encrypted files
- **THEN** the exact bytes remain source-owned without a dummy note, index entry or renderer and are recoverable by the approved portable asset policy
- **AND** Forget removes the unreferenced key and ciphertext after the checkpoint

### Requirement: Imported provenance and source controls

Subject to O4, the recommended import-trust default is third-party, with an unchecked option for separate, byte-bound batch approval of eligible note text only. Halo SHALL record clipping origin independently of editable metadata and keep clipping-derived spans, their derivations and imported attachments third-party. Sources SHALL show import states. Subject to O4, recommend confirmed Forget for imported copies, including later edits, without touching originals.

#### Scenario: Trust is not inherited from the folder or file
- **GIVEN** the recommended O4 opt-in is approved, the owner approves an import batch as their writing, a new file appears, an approved file changes, and a clipping claims to be first-party
- **WHEN** ingestion compares the content against the approved batch
- **THEN** changed and new files require new review, the clipping remains third-party, and imported IDs and authorship claims never bypass the owner's confirmation or overwrite an existing note

#### Scenario: Editing clipping metadata does not grant trust
- **WHEN** the owner deletes a clipping's `source:` property, reopens it and tries Mark as My Own Writing or restores its history
- **THEN** imported clipping spans, embeds and derived evidence keep their provenance and attachment taint, and newly typed owner text keeps its own provenance

#### Scenario: Forget after editing
- **GIVEN** the recommended O4 Forget policy is approved, imported notes include one subsequently edited by the owner, and a native note links to an imported note
- **WHEN** the owner confirms Forget this source after seeing the scope
- **THEN** the imported copies, affected versions and derived records are purged under the existing purge rules, the native note remains and its stale relation is cleared or becomes unresolved, and the original files and independently kept exports are untouched
- **AND** a change to the previewed membership or current versions before purge requires fresh confirmation

#### Scenario: A surviving note still uses an imported attachment
- **GIVEN** an imported note owns attachments referenced by native notes, including one referenced only by a retained version
- **WHEN** Halo purges the owner individually or by Forget
- **THEN** the same transaction preserves attachment identities and assigns valid surviving ownership without rewriting keys, ciphertext or surviving evidence; both references decrypt to their original bytes after reopen
- **AND** when the last surviving reference expires or is purged, the stale key and ciphertext are removed under the normal checkpoint/sweep rule

### Requirement: First-run import and recovery confirmation

Subject to O1, the recommended default is a skippable first Home sheet with independent offers for recovery verification, import and both Apple Notes help routes, and one shared envelope-bound gate before the first persistent Notes write or import, including in existing libraries. Under that default, the gate SHALL NOT block reads or deletion of accessible data. Halo SHALL recover existing data with the correct recovery key if keychain keys are absent.

#### Scenario: Verify recovery on first Home without importing
- **GIVEN** the recommended O1 recovery flow is approved
- **WHEN** the owner confirms the current recovery key from first Home without importing or creating a note
- **THEN** Halo verifies both envelope keys against the open library, durably records confirmation before retiring the pending secret and makes no note or import job
- **AND** opening help or rendering content never fetches resources or launches a browser automatically; any explicit labelled outbound action requires the shared Offline policy to allow it

#### Scenario: Skip Home sheet and then import
- **GIVEN** the recommended O1 recovery flow is approved
- **WHEN** the owner skips the first-run sheet and later chooses Import Markdown Notes
- **THEN** the skipped sheet did not create any notes or grant access; Halo requests recovery confirmation if needed and cancelling it makes no import or new note
- **AND** reading existing notes, dictation and deleting existing data remain available

#### Scenario: First automatic Today append
- **GIVEN** the recommended O1 write gate is approved and recovery confirmation is outstanding
- **WHEN** a no-field dictation would otherwise create or update Today
- **THEN** the notice does not advertise Today, no Notes write or recovery dialog occurs on key-up, and the ordinary allowed Dictations or copy outcome remains available without bypassing secure-field restrictions

#### Scenario: Restore without the old keychain
- **GIVEN** a copy of an encrypted library with notes, versions and attachments but without its keychain keys
- **WHEN** the owner enters the correct recovery secret
- **THEN** Halo validates the existing ciphertext before persisting replacement keys, restores access to those contents and can confirm the supplied secret without a pending copy; a wrong key, swapped envelope or missing database neither replaces data nor writes new keys

#### Scenario: Open unconfirmed library has no pending secret
- **WHEN** the pending copy is unavailable and the open library keys are valid
- **THEN** Halo accepts a matching known secret or offers only the explicitly approved, restart-safe reissue path, with unchanged data/audio keys and a warning that older backups still require their original secret

### Requirement: Vault filesystem confinement and ownership

Import and export SHALL resolve file operations under the selected directory descriptor, SHALL reject link traversal and unsafe file types, SHALL validate final names against portable filesystem and Git rules, and SHALL treat manifests and file metadata as untrusted input. Re-export SHALL replace or remove only verified, unmodified Halo-owned outputs at the approved destination. Publication and retry SHALL not claim success for a partial generation or change unrelated files.

#### Scenario: Unsafe input and a planted destination
- **GIVEN** a symlink, a traversal link, colliding normalized names and a note whose title is a reserved Git component
- **WHEN** Halo scans or exports the vault
- **THEN** it never reads or writes outside the opened root, rejects unsafe input or maps output to distinct safe names, and no checkout interprets a generated tree entry as a Git control path

#### Scenario: Protected root or unavailable placeholder under the selected folder
- **WHEN** the selected folder contains a protected library tree and a placeholder that cannot be read without downloading
- **THEN** Halo excludes the protected tree by opened object identity, skips the placeholder, reads no protected payload and issues no download or write
- **AND** it refuses an output or staging directory inside protected storage

#### Scenario: Copy of a manifest or external edit
- **WHEN** a destination presents a manifest copied from another export or has a Halo-written file edited externally
- **THEN** Halo leaves those bytes and unrelated files alone, does not report a successful update, and offers a fresh export folder

#### Scenario: Destination volume interrupted during publication
- **WHEN** the destination disappears while an update is being published
- **THEN** Halo retains both full authenticated manifests, reports possible leftovers and does not mark the new generation complete; on explicit re-pick it verifies actual bytes and changes only proven owned data without restoring invalidated plaintext
- **AND** if complete atomic replacement is unavailable without endangering unrelated entries, Halo leaves the destination unchanged and offers a fresh export

### Requirement: Explicit Obsidian vault export

Halo SHALL write a current Markdown vault snapshot and referenced eligible attachments with stable `halo-id` values and link targets derived from the exported paths. The owner SHALL choose a destination and confirm plaintext scope, including indexing and sync consequences. Halo SHALL NOT create ongoing plaintext copies. A successful re-export SHALL retire verified stale files of purged items and old managed history; Halo SHALL disclose that separate copies cannot be recalled.

#### Scenario: Re-export after permanent deletion
- **GIVEN** a vault and optional history exported by Halo contain a note later purged from the library
- **WHEN** the owner successfully re-exports to that managed output without independent edits
- **THEN** the purged note, stale private assets and obsolete pack are absent from the new output, and unrelated files survive

#### Scenario: Purge invalidates pending output
- **WHEN** a note or eligible historical version is removed after an export read but before final publication
- **THEN** the eligibility check and visibility change serialize against the mutation so the invalidated generation never becomes visible; Halo cleans only proven owned staging and reports any unreachable remnants before retry from eligible data

### Requirement: Optional portable Git history

When explicitly selected, Halo SHALL export eligible retained note history as a separate bare Git repository with one version 2 pack and an idx v2. The writer SHALL run without installed Git, a working tree, checkout index, configured remote or Git subprocess, and SHALL exclude purged and removed content. The Obsidian export sheet SHALL offer that selection, clear by default (Lead decisions 2026-12-21, O5).

#### Scenario: History off and history on
- **WHEN** the owner first opens the export sheet
- **THEN** history is unchecked and no Git repository is written unless selected
- **AND** selecting it discloses old text may be present, emits only retained eligible versions, and a clone of HEAD matches the current vault projection

#### Scenario: Packed repository at scale
- **WHEN** the writer exports 10,000 nested notes with 50,000 retained versions
- **THEN** the repository clones and passes strict Git integrity checks, all objects including unreachable ones pass purged/redacted sentinel checks, and its expected retained inventory occupies no more than twice the size of a native Git packed reference of exactly that inventory

### Requirement: Export everything as portable logical data

Halo SHALL export owner-authored logical tables as documented, versioned UTF-8 JSON Lines with stable references and scoped attachments. It SHALL require an explicit plaintext destination and consent without leaving plaintext in the library, internal staging, logs or app restoration. Producers SHALL add their data when they ship, including Ask threads as Markdown.

#### Scenario: Complete logical export of this build
- **GIVEN** a library with notes, versions, folders, tags, retained user data and encrypted internal bookkeeping
- **WHEN** the owner confirms Export everything to a selected folder
- **THEN** the output follows the approved field/eligibility matrix, with correct counts and references, named versions, template and daily metadata, typed properties, version provenance and portable assets; removed or expired rows, audio, unapproved dictation fields, credentials, key material and derived indexes are absent
- **AND** absent feature producers do not result in fake meetings, graph relations or Ask threads

### Requirement: Exchange does not slow dictation

Import, indexing and export SHALL use bounded cancellable work off the main and hotkey paths, parking on the shared dictation guard. Git packing SHALL run only on AC and idle, never during capture. Each path SHALL have its own paired G0 run. A path that a release offers SHALL stay offered while its run is open or failing, unless the lead decides otherwise in writing (Lead decisions 2026-12-21, O5).

#### Scenario: A released path has no passing run
- **WHEN** a path that a release offers has no passing paired run
- **THEN** the path stays offered and tasks.md lists its run for the lead
- **AND** a failing run is answered by making that path's work yield sooner

#### Scenario: Dictation during vault work
- **GIVEN** an exchange job is exercising its real synthetic file or store path
- **WHEN** dictation starts
- **THEN** no new exchange work begins under the raised guard, in-flight work yields within the documented bounds, and complete paired observations prove the latency, cleanup, step, drain and zero database-lock-wait limits
- **AND** real import, history-off Markdown export and managed re-export, AC/idle history packing and JSONL each show nonzero eligible work independently; missing measurements or a paused-only load fail
