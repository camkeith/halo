# HaloData

The encrypted library, linked only by `Halo.app`. One SQLCipher 4.20.0 database and per-recording AES-256-GCM audio under the interim Application Support root `HaloData.noindex`. The database key never crosses XPC and is never logged. The recovery-key screen is not built; that owner decision is still open. The repository guide is the root [CLAUDE.md](../../CLAUDE.md).

## Manifest

- `Package.swift`: swift-tools 6.2, platform macOS 26.0, product `HaloData`, targets `HaloData` and `HaloDataTests`. Warnings are errors in both.
- Depends on `HaloCore` and the vendored GRDB fork (`Vendor/GRDB`). The fork links the static SQLCipher amalgamation (`Vendor/SQLCipher`, product `CSQLCipher`). No `SQLCipher.framework` and no `usePassphrase` in `Sources/`.
- `Migrations/v1.sql` and `Migrations/v2.sql` are copied into the bundle. Each file's SHA-256 is pinned in `LocalStore` and in `MigrationTests`. `v2.sql` is the change journal (`change_set`, `change_field`, `section_blob`, `note_version`, `note_version_section`, and `section_seen`). Do not edit `v1.sql`.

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
| `LocalStore` | `LocalStore.swift` | actor. `open()`, `close()`, `unlock(secret:)`, inserts, deletes, `search`, `libraryRows(_:)`, `writeRecording`, `readSamples`, `runRetention(at:)`, note commits, Undo, Trash, `thinHistory(at:capBytes:)`, `storageReport()`, and `noteText(id:asOf:)`. Opens with `useRawKey`, `HMAC_SHA256`, `secure_delete`, and a 256 MB pool cache cap. Open also runs retention and `thinHistory` |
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
- Tests use a temporary directory and `MemoryKeyStore`. They do not call `SecItemAdd`, open the real Application Support root, or use the network.

## Build and test

| Command | Use |
|---|---|
| `swift test --package-path Packages/HaloData` | the store suites, offline |
| `swift build --package-path Packages/HaloData` | the package and the static SQLCipher target |
| `make test` | the full suite, including `HaloDataTests`. The test host does not open the real store |
| `make lint` | swift-format and guard 9 |
| `make smoke` | check 15, `sqlcipher-binding` |

## Not in this package

History UI, the Trash view, and library screens are outside this package. `libraryRows` is the list those screens read. The recovery-key screen, the app group container, and the data protection keychain are not in this package. Note history, Undo, Trash retention, `thinHistory`, and as-of reads are in this package. The screen's wording and when it is shown are still an open owner decision. Until that screen exists, losing the login keychain loses the library, because the user has not been shown the secret. The interim root above is unchanged.
