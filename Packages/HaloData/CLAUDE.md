# HaloData

The encrypted library, linked only by `Halo.app`. One SQLCipher 4.20.0 database and per-recording AES-256-GCM audio under the interim Application Support root `HaloData.noindex`. The database key never crosses XPC and is never logged. The recovery-key screen is not built; that owner decision is still open. The repository guide is the root [CLAUDE.md](../../CLAUDE.md).

## Manifest

- `Package.swift`: swift-tools 6.2, platform macOS 26.0, product `HaloData`, targets `HaloData` and `HaloDataTests`. Warnings are errors in both.
- Depends on `HaloCore` and the vendored GRDB fork (`Vendor/GRDB`). The fork links the static SQLCipher amalgamation (`Vendor/SQLCipher`, product `CSQLCipher`). No `SQLCipher.framework` and no `usePassphrase` in `Sources/`.
- `Migrations/v1.sql`, `Migrations/v2.sql` and `Migrations/v3.sql` are copied into the bundle. Each file's SHA-256 is pinned in `LocalStore` and in `MigrationTests`. `v2.sql` is the change journal (`change_set`, `change_field`, `section_blob`, `note_version`, `note_version_section`, and `section_seen`). `v3.sql` is dictation history (add-dictation-history D1): `dictation` gains `state` (`recording`, `untranscribed`, `done`), `language`, `mode`, `app_name`, `engine`, `audio_ms`, `decode_ms`, `outcome`, `cleanup_model`, `cleanup_ms`, `ai_edit_undone`, `recovered`, `previous_text`, `previous_engine`, `previous_decode_ms`, and an index on `created_at`. `v5-notes-editor.sql` (add-notes-editor D23, renumbered by the lead at merge) adds `note.title_key`, `daily_date`, `is_template` and `indexed_at` and the tables `note_alias`, `note_property`, `property_type`, `graph_node`, `edge`, `edge_evidence` and `attachment`. Do not edit `v1.sql`, `v2.sql` or `v3.sql`.

## Interim root

`StoreLocation.root(applicationSupport:bundleIdentifier:)` joins `<application support>/<bundle id>/HaloData.noindex` and creates nothing. `defaultRoot()` uses the user-domain Application Support directory and `Bundle.main.bundleIdentifier`. Debug and Release therefore differ. This is not the app-group container. Sources do not call `containerURL(forSecurityApplicationGroupIdentifier:)`.

Inside the root: `halo.db` (and `-wal`, `-shm`) and `recovery.bin` at mode `0600`, eligible for backup; `Audio/`, `Staging/`, and `Exports.tmp/` excluded from backup. `Audio/` and `Staging/` and each audio file are Class A when `LocalStore.canApplyClassA` is true (a scratch file accepts `NSURLFileProtectionComplete` and reads it back). A process that cannot set the class leaves the directories unmarked, because a stuck class rejects new files. A failed set after a successful probe throws `fileSystem`.

## Public types

| Type | File | Role |
|---|---|---|
| `StoreLocation` | `StoreLocation.swift` | `root(applicationSupport:bundleIdentifier:)` and `defaultRoot()`; creates nothing |
| `KeyStore` | `KeyStore.swift` | database key, audio key, and pending recovery secret |
| `MemoryKeyStore` | `KeyStore.swift` | in-memory store used by tests; no `SecItemAdd` |
| `LoginKeychainStore` | `KeyStore.swift` | login-keychain items. `query(account:bundleIdentifier:)` omits `kSecAttrAccessible` and `kSecUseDataProtectionKeychain` and is not synchronizable. The stored value is `HALOKC01` sealed to the host UUID. Service name is `io.github.camkeith.halo.store.` plus the bundle id |
| `RecoverySecret` | `RecoverySecret.swift` | 16-byte secret, Base32 text (`aaaa-aaaa-aaaa-aaaa-aaaa-aaaa-aa` for 16 zero bytes), `recovery.bin` seal and open. A wrong secret throws `wrongRecoverySecret` and writes nothing |
| `LocalStore` | `LocalStore.swift` | actor. `open()`, `close()`, `unlock(secret:)`, inserts, deletes, `search`, `libraryRows(_:)`, `writeRecording`, `readSamples`, `runRetention(at:)`, note commits, Undo, Trash, `thinHistory(at:capBytes:)`, `storageReport()`, and `noteText(id:asOf:)`. Opens with `useRawKey`, `HMAC_SHA256`, `secure_delete`, and a 256 MB pool cache cap. Open recovers dictation journals, then runs retention and `thinHistory`. Recovery (D4) turns every `recording` row into `untranscribed` with `recovered = 1`, keeps every complete frame whose tag verifies and truncates a torn tail, which can be several frames long after a power loss (`AudioFile.readCompleteFrames`: a failed frame is torn unless a later frame authenticates where the journal would have written it), marks a failed frame followed by one that authenticates `audioUnreadable`, leaves a journal whose file cannot be finalized for the next launch (`history recovery failed reason=`) without failing `open()` (the file's class and mode are set before its move, and `open()`'s unreferenced-file sweep keeps any file named for a recording the library holds, so a moved file whose commit failed is repaired at the next launch, not unlinked), shreds rows with no complete frame, sets `lastRecoveryCounts`, and logs `history recovered count= empty=` |
| `LocalStore` dictation history | `LocalStore+Dictations.swift` | the journal (D2): `beginDictationJournal(id:createdAt:language:mode:appName:bundleID:expiresAt:audioExpiresAt:)` inserts the `recording` dictation and its `Staging/` file; `appendJournal(id:samples:)` seals a frame per 16,000 samples (`fsync` each frame, `F_FULLFSYNC` every 10th); `finishDictationJournal(id:text:)` seals the tail, moves the file to `Audio/` and writes the text; `markUntranscribed(id:)`; `discardDictation(id:)` shreds. The begin and finish commits run with `synchronous = FULL` (the store sets `fullfsync` and `checkpoint_fullfsync`), so both are durable; other writes keep `NORMAL`. Reads: `dictationSummaries(before:limit:)` (newest first, keyset paging), `dictationSummary(id:)` (one row, nil while recording or gone), `dictation(id:)`, `searchDictations(query:)` (FTS5), `recoveredDictationIDs()`, `dictationCount(createdBefore:)`, `dictationAudioCount(createdBefore:)`. Edits: `setDictationOutcome`, `setDictationText(id:fields:audioExpiresAt:)` (only an `untranscribed` row; false when another pass stored text first; sets the audio window and sweeps when it has passed, so Until transcribed audio goes with the text), `retryDictation` (moves the current text to `previous_text`), `restorePreviousTranscript`, `setAIEditUndone`, `deleteAllDictations` (never a live journal). Retention: `applyDictationRetention(keepSeconds:audioSeconds:untilTranscribed:at:)` (nil keep is Forever) recomputes `expires_at` and `audio_expires_at` from the settings, writing only rows whose window changes (the v1 FTS trigger re-indexes any updated row), then sweeps; the app calls it at open and after a settings change and `runRetention(at:)` alone on wake and hourly; the sweep shreds expired dictations and the audio of `done` dictations past `audio_expires_at`, never a `recording` row or untranscribed audio, and logs `retention dictations= audio=` |
| `DictationState`, `DictationOutcomeCode`, `DictationSummary`, `DictationRecord`, `DictationTextFields`, `DictationRecoveryCounts` | `DictationRecord.swift` | the row's state; the stored outcome codes (`inserted`, `insertedUnverified`, `copied`, `held`, `cancelled`, `failed`, `recovered`); a list row (preview, app, audio length, state, `cleanedDiffers`, `hasAudio`); the whole record (`shownText` is raw when the AI edit is undone, `audioUnreadable`); the text a finish, retry or recovery writes (cleanup fields nil until `add-dictation-cleanup`); recovery's `recovered` and `empty` counts |
| `LocalStore` notes | `LocalStore+Notes.swift`, `NoteTitles.swift` | `createNote(title:body:runs:dailyDate:isTemplate:at:)`, `noteID(forTitleKey:)` and `nextUntitledTitle()`. Titles are unique under `TitleKey` among notes not in Trash (add-notes-editor D7): create and rename throw `titleTaken`; a trashed note reserves nothing; a restore (or Undo of a trash) into a taken title appends " 2", " 3" in the same change set, and one Undo of the restore returns the note to Trash with its old title. `open()` fills `title_key` for older rows |
| `LibraryRow` | `LocalStore.swift` | one list row: `id`, `createdAt`, and a display `title`. Dictation is the word Dictation. An empty meeting title is Meeting. An empty note title is Note. Newest first. Transcript text is not read |
| `ChangeAuthor` | `ChangeSet.swift` | `owner` or `agent`. An agent change set pins the versions it references for 12 calendar months |
| `UndoState` | `ChangeSet.swift` | `available`, `expired`, `tombstone`, `undone` |
| `UndoResult` | `ChangeSet.swift` | what one undo did, including any kept fields |
| `TaintLabel` | `TaintRuns.swift` | `first-party`, `mixed`, `third-party` |
| `TaintRun` | `TaintRuns.swift` | a half-open UTF-16 span on a note version |
| `DerivedDataEvent` | `DerivedData.swift` | `purge` and `removeHistory` |
| `DerivedDataHandler` | `DerivedData.swift` | a registered copy that purge or history removal clears inside the caller's transaction |
| `StorageReport` | `HistoryThinning.swift` | referenced section-blob bytes, the cap, pinned and unpinned bytes, and whether the store is over the cap |
| `SearchScope` | `LocalStore.swift` | `dictation`, `meeting`, `note` |
| `SubjectKind` | `LocalStore.swift` | `dictation`, `meeting` |
| `StoreError` | `StoreError.swift` | case names only. Not a key, and not logged with associated text |
| `HaloLog.store` | HaloCore | category `store`. Open logs cipher version, `cacheCapKiB` from the read-back page cache times the connection count (262144 for this pool), and the root with `~` for the home directory |

`useRawKey` lives on GRDB's `Database` in the fork. It passes a 67-byte `x'<64 hex>'` buffer to `sqlite3_key` and wipes the buffer. Sources do not call `usePassphrase`.

## Rules

- Only `Halo.app` links this package. `HaloAppTests` imports it with `link: false`. Neither XPC service imports it (lint guard 9, `storeConfinement`).
- SQLCipher is static. Smoke check 15 requires a defined `_sqlite3_open_v2` in the app image (`Halo.debug.dylib` when Debug emitted one) and rejects `libsqlite3` and `SQLCipher.framework`.
- The database key stays in the `LocalStore` actor. It is not `Codable` and it is not a type in `HaloCore`.
- Schema changes are a new migration file. Do not edit `Migrations/v1.sql`.
- Deletes commit, then `wal_checkpoint(TRUNCATE)` must report both frame counts as 0, and only then is the audio file unlinked.
- Logs use `privacy: .public` and never include the key, the recovery secret, transcript text, or audio samples.
- Dictation history logs codes and counts only: `history journal open`, `history journal finish frames=`, `history journal failed reason=`, `history recovered count= empty=`, `history recovery failed reason=`, `retention dictations= audio=`. Never the text, its length, the app name or the bundle id.
- Tests use a temporary directory and `MemoryKeyStore`. They do not call `SecItemAdd`, open the real Application Support root, or use the network.

## Build and test

| Command | Use |
|---|---|
| `swift test --package-path Packages/HaloData` | the store suites, offline, including `DictationJournalTests`, `DictationRecordTests`, `DictationRecoveryStoreTests` (torn tails, a zero-filled multi-frame power-loss tail, mid-file corruption, empty journals, one journal that cannot be finalized while another recovers, Until transcribed on `setDictationText`), `RetentionTests` (the dictation and audio windows, Until transcribed, Forever), `AudioFrameTests` and `CryptoShredTests` |
| `swift build --package-path Packages/HaloData` | the package and the static SQLCipher target |
| `make test` | the full suite, including `HaloDataTests`. The test host does not open the real store |
| `make lint` | swift-format and guard 9 |
| `make smoke` | check 15, `sqlcipher-binding` |

## Not in this package

The Dictations UI, the history settings, the Trash view, and library screens are outside this package. `libraryRows` is the list those screens read. The recovery-key screen, the app group container, and the data protection keychain are not in this package. Note history, Undo, Trash retention, `thinHistory`, and as-of reads are in this package. The screen's wording and when it is shown are still an open owner decision. Until that screen exists, losing the login keychain loses the library, because the user has not been shown the secret. The interim root above is unchanged.
