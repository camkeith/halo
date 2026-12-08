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
- **AND** a tied or otherwise unresolved source link is reported and does not silently attach to the library's Plan

#### Scenario: Apple Notes attachments and unsupported content
- **GIVEN** an Apple Notes Markdown export beside its attachment folder, alongside supported note properties, unknown YAML and Obsidian plugin content
- **WHEN** the owner imports the selected folder
- **THEN** safe referenced attachments are encrypted internally and still resolve, supported properties retain their type, and unknown syntax and bounded opaque `.canvas` and `.base` files are preserved inertly with a notice and no execution or network access

#### Scenario: Interrupted or cancelled import
- **WHEN** an import ends after some but not all batches committed
- **THEN** committed rows have complete journal, attachment and index state; an uncommitted batch leaves no visible half-note
- **AND** the completion or interrupted state says how many notes actually imported and no job resumes access to the folder on launch

### Requirement: Imported provenance and source controls

Imported content SHALL be third-party by default. Only a separate owner action MAY mark eligible note text in the confirmed batch as the owner's writing, bound to the exact approved files and bytes. Clipped notes SHALL remain third-party. Imported metadata and derived records SHALL preserve source provenance. Sources SHALL show actionable import states and allow a confirmed Forget this source that does not touch the original folder.

#### Scenario: Trust is not inherited from the folder or file
- **GIVEN** the owner approves an import batch as their writing, a new file appears, an approved file changes, and a clipping claims to be first-party
- **WHEN** ingestion compares the content against the approved batch
- **THEN** changed and new files require new review, the clipping remains third-party, and imported IDs and authorship claims never bypass the owner's confirmation or overwrite an existing note

#### Scenario: Forget after editing
- **GIVEN** imported notes include one subsequently edited by the owner, and a native note links to an imported note
- **WHEN** the owner confirms Forget this source after seeing the scope
- **THEN** the imported copies, affected versions and derived records are purged under the existing purge rules, the native note remains and its stale relation is cleared or becomes unresolved, and the original files and independently kept exports are untouched

### Requirement: First-run import and recovery confirmation

Halo SHALL offer the optional “Build your brain” import sheet on first opening Home, including “Bring in Apple Notes” help. Unless already confirmed for the current library, Halo SHALL require correct recovery-key confirmation before the first Notes content write or import. Confirmation SHALL protect the existing encrypted library without changing its layout, and the owner SHALL be able to recover it with the key when the keychain copy of its database keys is absent.

#### Scenario: Skip Home sheet and then import
- **WHEN** the owner skips the first-run sheet and later chooses Import Markdown Notes
- **THEN** the skipped sheet did not create any notes or grant access; Halo requests recovery confirmation if needed and cancelling it makes no import or new note
- **AND** reading existing notes, dictation and deleting existing data remain available

#### Scenario: First automatic Today append
- **GIVEN** recovery confirmation is outstanding
- **WHEN** a no-field dictation would otherwise create or update Today
- **THEN** no Notes write or recovery dialog occurs on key-up, and the ordinary allowed Dictations or copy outcome remains available

#### Scenario: Restore without the old keychain
- **GIVEN** a copy of an encrypted library with notes, versions and attachments but without its keychain keys
- **WHEN** the owner enters the correct recovery secret
- **THEN** Halo restores access to those contents; a wrong key or missing database neither replaces them nor writes new keys

### Requirement: Vault filesystem confinement and ownership

Import and export SHALL resolve file operations under the selected directory descriptor, SHALL reject link traversal and unsafe file types, SHALL validate final names against portable filesystem and Git rules, and SHALL treat manifests and file metadata as untrusted input. Re-export SHALL replace or remove only verified, unmodified Halo-owned outputs at the approved destination. Publication and retry SHALL not claim success for a partial generation or change unrelated files.

#### Scenario: Unsafe input and a planted destination
- **GIVEN** a symlink, a traversal link, colliding normalized names and a note whose title is a reserved Git component
- **WHEN** Halo scans or exports the vault
- **THEN** it never reads or writes outside the opened root, rejects unsafe input or maps output to distinct safe names, and no checkout interprets a generated tree entry as a Git control path

#### Scenario: Copy of a manifest or external edit
- **WHEN** a destination presents a manifest copied from another export or has a Halo-written file edited externally
- **THEN** Halo leaves those bytes and unrelated files alone, does not report a successful update, and offers a fresh export folder

#### Scenario: Destination volume interrupted during publication
- **WHEN** the destination disappears while an update is being published
- **THEN** Halo reports possible leftovers and does not mark the new generation complete; on explicit retry it can clean or replace only files whose prior or pending ownership is proven

### Requirement: Explicit Obsidian vault export

Halo SHALL write a current Markdown vault snapshot and referenced eligible attachments with stable `halo-id` values and link targets derived from the exported paths. The owner SHALL choose a destination and confirm plaintext scope, including indexing and sync consequences. Halo SHALL NOT create ongoing plaintext copies. A successful re-export SHALL retire verified stale files of purged items and old managed history; Halo SHALL disclose that separate copies cannot be recalled.

#### Scenario: Re-export after permanent deletion
- **GIVEN** a vault and optional history exported by Halo contain a note later purged from the library
- **WHEN** the owner successfully re-exports to that managed output without independent edits
- **THEN** the purged note, stale private assets and obsolete pack are absent from the new output, and unrelated files survive

#### Scenario: Purge invalidates pending output
- **WHEN** a note or eligible historical version is removed after an export read but before final publication
- **THEN** Halo invalidates the pending generation rather than publishing it as a successful snapshot and can retry from eligible data

### Requirement: Optional portable Git history

When explicitly selected, Halo SHALL export eligible retained note history as a separate bare Git repository with one version 2 pack and an idx v2. The writer SHALL run without installed Git, a working tree, checkout index, configured remote or Git subprocess, and SHALL exclude purged and removed content.

#### Scenario: History off and history on
- **WHEN** the owner first opens the export sheet
- **THEN** history is unchecked and no Git repository is written unless selected
- **AND** selecting it discloses old text may be present, emits only retained eligible versions, and a clone of HEAD matches the current vault projection

#### Scenario: Packed repository at scale
- **WHEN** the writer exports 10,000 nested notes with 50,000 retained versions
- **THEN** the repository clones, passes strict Git integrity checks, and occupies no more than twice the size of a native Git packed reference of the same history

### Requirement: Export everything as portable logical data

Halo SHALL export owner-authored logical tables as documented, versioned UTF-8 JSON Lines with stable references and scoped attachments. It SHALL require an explicit plaintext destination and consent without leaving plaintext in the library, internal staging, logs or app restoration. Producers SHALL add their data when they ship, including Ask threads as Markdown.

#### Scenario: Complete logical export of this build
- **GIVEN** a library with notes, versions, folders, tags, retained user data and encrypted internal bookkeeping
- **WHEN** the owner confirms Export everything to a selected folder
- **THEN** the declared logical files parse, counts match, attachments are portable and origin is represented; removed or expired rows, staged audio, credentials, key material and derived indexes are not in the output
- **AND** absent feature producers do not result in fake meetings, graph relations or Ask threads

### Requirement: Exchange does not slow dictation

Import, indexing and export SHALL use bounded cancellable work off the main and hotkey paths, parking on the shared dictation guard. Git packing SHALL run only on AC and idle, never during capture. The shipping paths SHALL pass the paired G0 gates before merge.

#### Scenario: Dictation during vault work
- **GIVEN** an exchange job is exercising its real synthetic file or store path
- **WHEN** dictation starts
- **THEN** no new exchange work begins under the raised guard, in-flight work yields within the documented bounds, and the paired run meets the synthesis latency and background-step limits without database lock waits
