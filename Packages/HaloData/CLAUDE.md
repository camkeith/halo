# HaloData

The encrypted library, linked only by `Halo.app`. One SQLCipher 4.20.0 database and per-recording AES-256-GCM audio under the interim Application Support root `HaloData.noindex`. The database key never crosses XPC and is never logged. The recovery-key screen is not built; that owner decision is still open. The repository guide is the root [CLAUDE.md](../../CLAUDE.md).

## Manifest

- `Package.swift`: swift-tools 6.2, platform macOS 26.0, product `HaloData`, targets `HaloData` and `HaloDataTests`. Warnings are errors in both.
- Depends on `HaloCore` and the vendored GRDB fork (`Vendor/GRDB`). The fork links the static SQLCipher amalgamation (`Vendor/SQLCipher`, product `CSQLCipher`). No `SQLCipher.framework` and no `usePassphrase` in `Sources/`.
- `Migrations/v1.sql`, `Migrations/v2.sql` and `Migrations/v3-library-views.sql` are copied into the bundle and registered in that order with the identifiers `v1`, `v2` and `v3-library-views`. Each file's SHA-256 is pinned in `LocalStore` (`migrationV3Digest` is `3b19bfa2f59a04d3be8fc1a49c298a18a6a0e2e4f1b1baa82d0d9a3145ac7e65`) and in `MigrationTests`. `v2.sql` is the change journal (`change_set`, `change_field`, `section_blob`, `note_version`, `note_version_section`, and `section_seen`). `v3-library-views.sql` (add-library-views D11) adds `folder` (nested through `parent_id`, `name_key` unique among siblings), `tag` (`path`, unique `path_key`), `note_tag` (cascades with the note and the tag) and `note.folder_id`. The keys are folded in Swift (`.caseInsensitive`), because SQLite `NOCASE` folds ASCII only. Do not edit `v1.sql`, `v2.sql` or `v3-library-views.sql`.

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
| `LocalStore` | `LocalStore.swift` | actor. `open()`, `close()`, `unlock(secret:)`, inserts, deletes, `search`, `searchLibrary`, `libraryRows(_:)`, `dictationPreviews(ids:)`, `dictationTexts(ids:)`, `writeRecording`, `readSamples`, `runRetention(at:)`, note commits, Undo, Trash, folders and tags (below), `thinHistory(at:capBytes:)`, `storageReport()`, and `noteText(id:asOf:)`. Opens with `useRawKey`, `HMAC_SHA256`, `secure_delete`, and a 256 MB pool cache cap. Open also runs retention and `thinHistory` |
| `LibraryRow` | `LocalStore.swift` | one list row: `id`, `createdAt`, a display `title`, and for notes `folderID` and `tagIDs` (defaults nil and empty). Dictation is the word Dictation. An empty meeting title is Meeting. An empty note title is Note. Newest first. Transcript text is not read; dictation previews come from `dictationPreviews(ids:)` |
| `FolderRow`, `TagRow`, `TrashRow` | `Folders.swift`, `Tags.swift`, `LocalStore.swift` | a folder (`id`, `parentID`, `name`, `noteCount`), a tag (`id`, `path`, `noteCount`), and a trashed note (`id`, `title`, `trashedAt`, `eraseAt` = `trashedAt` plus 30 days). Counts exclude trashed notes |
| `SearchQuery` | `SearchQuery.swift` | the library search language (add-library-views D8): `parse(_:visibleKinds:)` never throws and returns `problems` (the exact sentences, for example "Filters work outside parentheses and OR." and "tag: and path: arrive with Notes."); `scoped(tag:path:)`; `hints(visibleKinds:)` for the empty field's hint row. Every term is emitted as a quoted FTS5 string, the last bare term gets a prefix `*`, and unbalanced quotes and parentheses close at the end |
| `SearchHit`, `SearchGroup`, `SearchResults` | `LibrarySearch.swift` | grouped results: a hit has `id`, `kind`, `title` (a dictation's preview), `createdAt` and an optional `excerpt` whose matches sit between U+E000 and U+E001 (`matchStart`, `matchEnd`); a group has its `total` beyond the limit; `SearchResults.cancelled` and `unreadableProblem` ("Search couldn't read that query.") |
| `ChangeAuthor` | `ChangeSet.swift` | `owner` or `agent`. An agent change set pins the versions it references for 12 calendar months |
| `UndoState` | `ChangeSet.swift` | `available`, `expired`, `tombstone`, `undone` |
| `UndoResult` | `ChangeSet.swift` | what one undo did, including any kept fields and `recordedChangeSetID` (Redo undoes it). `unavailableReason` is "This change can't be undone because a note in it was erased." for a tombstone and "This change is too old to undo." for an expired set |
| `TaintLabel` | `TaintRuns.swift` | `first-party`, `mixed`, `third-party` |
| `TaintRun` | `TaintRuns.swift` | a half-open UTF-16 span on a note version |
| `DerivedDataEvent` | `DerivedData.swift` | `purge` and `removeHistory` |
| `DerivedDataHandler` | `DerivedData.swift` | a registered copy that purge or history removal clears inside the caller's transaction |
| `StorageReport` | `HistoryThinning.swift` | referenced section-blob bytes, the cap, pinned and unpinned bytes, and whether the store is over the cap |
| `SearchScope` | `LocalStore.swift` | `dictation`, `meeting`, `note` |
| `SubjectKind` | `LocalStore.swift` | `dictation`, `meeting` |
| `StoreError` | `StoreError.swift` | case names only. Not a key, and not logged with associated text. `invalidFolder` (empty, longer than 120 characters, contains `/`, a sibling has the name, a cycle, or a delete whose child would collide), `invalidTag` (outside letters, digits, `_`, `-` and `/` levels, or digits only) and `tagExists` |
| `HaloLog.store` | HaloCore | category `store`. Open logs cipher version, `cacheCapKiB` from the read-back page cache times the connection count (262144 for this pool), and the root with `~` for the home directory |

`useRawKey` lives on GRDB's `Database` in the fork. It passes a 67-byte `x'<64 hex>'` buffer to `sqlite3_key` and wipes the buffer. Sources do not call `usePassphrase`.

## Library API (add-library-views)

- **Search.** `searchLibrary(_ query: SearchQuery, kinds: Set<SearchScope>, range: DateInterval? = nil, calendar: Calendar, limit: Int = 200) async throws -> SearchResults` runs one statement per kind. With positive text it uses `MATCH`, `bm25` then newest first, and `snippet()` with the U+E000 and U+E001 markers. With no positive text (filters only, or a lone negation) it reads the base table with no `MATCH`, no `snippet()` and no `bm25()`, a nil excerpt and newest first. `tag:`, `path:`, `type:`, `after:`, `before:` (local day starts from `calendar`) and `has:audio` are SQL filters; descendant tags compare with `substr`, never `LIKE`; top-level negation is `rowid NOT IN (...)`. Trashed notes are excluded, `range` is the Lens range, hits cap at `limit` with the total. `Task.isCancelled` is checked after `exclusive` is acquired and before each statement, returning `.cancelled` without SQL. Only an FTS5 syntax error maps to `unreadableProblem`; storage errors throw. One log line, `search ms=<n> kinds=<n> hits=<n>` (`SearchLogLine`, integers only). The old `search(_:query:)` stays for its callers.
- **Dictation text.** `dictationPreviews(ids:)` returns the first line of the cleaned text, else the raw text, trimmed and cut to 120 characters in SQL. `dictationTexts(ids:)` returns the cleaned text, else the raw text, for the item view and Copy.
- **Folders.** `folders()`, `createFolder(name:parentID:at:)`, `renameFolder(id:name:at:)`, `moveFolder(id:parentID:at:)`, `deleteFolder(id:at:)` and `fileNotes(ids:folderID:at:)`, each returning its change set id. Deleting a folder moves all its notes (trashed ones included) and its child folders to its parent in one change set and never trashes a note, so a note's `folder_id` is always a live folder or NULL.
- **Tags (provisional).** `tags()`, `tagNotes(ids:path:at:)` (creates the tag when needed, strips a leading `#`), `untagNotes(ids:tagID:at:)`, `renameTag(id:path:at:)` (rewrites descendants in the same set) and `deleteTag(id:at:)`. Parent tags are implied by paths. The tag write API and the journal's `tags` note field are **provisional** (add-library-views D11): `note_tag` is a tag index, not the canonical store. When `add-notes-editor` (15a) ships, an owner tag becomes the note's front-matter `tags` property, 15a migrates the index rows into front matter once and rebuilds `note_tag` from body `#tags` and front matter on every note write, and these calls become journaled body edits. 15a owns their final shape. Folders have no Markdown form and stay canonical in `folder` and `note.folder_id`.
- **Trash.** `trashRows()` (newest trash first), `emptyTrash()` (one `exclusive`, the private `purgeNoteNow` path per note, never the public `deleteNoteNow`, then one full-truncate check). `trashNote` and `restoreNote` return their change set ids (`@discardableResult`). Restore only clears `trashed_at`.

## Change journal: multi-object sets

- One change set per call, however many notes it touches. Organization sets write `message_refs` as `{"count": n, "objects": [{"id", "kind"}]}` (ids and a count, never a name); single-note sets keep the older `[{"kind","id"}]` shape, which still decodes.
- Stored fields: note `title`, `body` (the note-version path), `folder`, `tags` (a sorted JSON array of tag ids) and `trashed_at`; object kinds `folder` (`name`, `parent`) and `tag` (`path`). `undo` groups fields by `(object_kind, object_id)` and reverts each field only when its current value equals the change's after value (compare-and-swap); others land in `keptFields`. `recordUndo` writes one inverse set over the same objects, so Redo is `undoChangeSet(id: result.recordedChangeSetID)`.
- Message keys: `created-note`, `edited-note`, `marked-own`, `trashed-note`, `restored-note`, `filed-notes`, `tagged-notes`, `untagged-notes`, `created-folder`, `renamed-folder`, `moved-folder`, `deleted-folder`, `created-tag`, `renamed-tag`, `deleted-tag` and `undone`. Messages render from live names ("Moved 3 notes to Clients") and fall back to a sentence with no name ("Moved 3 notes") when the object is gone.
- **Purge tombstones the set.** The frozen v2 `note_journal_ad` trigger nulls a purged note's field values and tombstones every set holding one, so purging one member of a bulk set (Delete Now, Empty Trash, 30-day retention) tombstones the whole set, `deleted-folder` and `deleted-tag` sets included. There is no partial undo.
- **Name expiry.** When a `deleted-folder` or `deleted-tag` set is 30 days old and the folder or tag is still gone, `runRetention(at:)` NULLs `before_value` and `after_value` in every `change_field` naming it (create, rename and delete sets alike) and marks those `available` sets `expired`. `PurgeScanTests` proves the names leave the file.

## Rules

- Only `Halo.app` links this package. `HaloAppTests` imports it with `link: false`. Neither XPC service imports it (lint guard 9, `storeConfinement`).
- SQLCipher is static. Smoke check 15 requires a defined `_sqlite3_open_v2` in the app image (`Halo.debug.dylib` when Debug emitted one) and rejects `libsqlite3` and `SQLCipher.framework`.
- The database key stays in the `LocalStore` actor. It is not `Codable` and it is not a type in `HaloCore`.
- Schema changes are a new migration file with its digest pinned. Do not edit an existing migration.
- Deletes commit, then `wal_checkpoint(TRUNCATE)` must report both frame counts as 0, and only then is the audio file unlinked.
- Logs use `privacy: .public` and never include the key, the recovery secret, transcript text, audio samples, search queries, excerpts, previews, titles, folder names or tag paths.
- Tests use a temporary directory and `MemoryKeyStore`. They do not call `SecItemAdd`, open the real Application Support root, or use the network.

## Build and test

| Command | Use |
|---|---|
| `swift test --package-path Packages/HaloData` | the store suites, offline. Library suites: `FolderTests`, `TagTests`, `OrganizationUndoTests`, `TrashTests`, `SearchQueryTests`, `LibrarySearchTests` (with the 10,000-string fuzz through `searchLibrary`), `SearchLogLineTests`, `LibraryRowsTests`, `MigrationTests`, `RetentionTests`, `PurgeScanTests` |
| `HALO_PERF_TESTS=1 swift test --package-path Packages/HaloData --filter SearchPerformanceTests` | opt-in: 10,000 seeded items, 200 fixed queries, p95 under 100 ms (68.3 ms on the development M4 Max in Debug). Skipped otherwise; never in CI |
| `swift build --package-path Packages/HaloData` | the package and the static SQLCipher target |
| `make test` | the full suite, including `HaloDataTests`. The test host does not open the real store |
| `make lint` | swift-format and guard 9 |
| `make smoke` | check 15, `sqlcipher-binding` |

## Not in this package

History UI, the Trash view, and library screens are outside this package (`HaloUI` and `App/Library/`). `libraryRows`, `trashRows`, `folders`, `tags`, `dictationPreviews` and `searchLibrary` are what those screens read. The recovery-key screen, the app group container, and the data protection keychain are not in this package. Note history, Undo, Trash retention, `thinHistory`, and as-of reads are in this package. The screen's wording and when it is shown are still an open owner decision. Until that screen exists, losing the login keychain loses the library, because the user has not been shown the secret. The interim root above is unchanged.
