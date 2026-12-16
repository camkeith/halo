# Design: add-local-store

## Context

Sources, cited by section. "Synthesis" is `docs/research/00-synthesis.md`. Report names drop the `docs/research/` prefix and `.md`.

| Decision input | Source |
|---|---|
| Change scope: GRDB fork plus SQLCipher, keys, recovery key, group container or interim dev root, schema v1, FTS5 secure-delete, encrypted audio frames, retention and crypto-shredding, CI binding checks. Depends on the scaffold only. Team ID gates the shipping layout | synthesis section 10, row 9; scratchpad note `add-local-store.txt` |
| One SQLCipher 4.20.0 database, GRDB 7.12.1 fork, raw 256-bit key, HMAC_SHA256, 256 MB page cache, `secure_delete`, FTS5 `secure-delete`, AES-256-GCM 1 s frames, Class A audio, backup policy | synthesis D15; section 2.7; section 8 items 3, 4, and 11 |
| Interim root before a Team ID exists: dev-only data root, login-keychain key, migrated on the first Team-ID-signed launch | synthesis section 2.7 last paragraph; section 11; R1 |
| Recovery key is ThisDeviceOnly plus a user-held secret; the experience (wording, when it is shown, confirmation) is still open | synthesis section 11 row "Recovery key"; gap-local-data-protection section 12 item 1 |
| Dictation history 30 days; meeting audio 30 days with text kept | synthesis section 11 |
| System SQLite `PRAGMA key` writes plaintext and returns success. CI must check symbol binding, not only the file header | gap-local-data-protection sections 4.1 and 9.9; gap-swift-stack-parity-integration section 4 and section 12 item 5; synthesis R8 |
| The official `SQLCipher.framework` does not launch in an ad hoc hardened Release build ("different Team IDs"). Debug launches it only because library validation is disabled on the app | gap-swift-stack-parity-integration sections 0 item 10 and 10.2; add-dev-signing design.md D7 |
| PBKDF2 on a passphrase costs about 102 ms per connection. A raw key does not. HMAC_SHA256 is the chosen page MAC. A 256 MB cache brings read overhead to about 7 to 13 percent. FTS5 without `secure-delete` keeps deleted tokens | gap-local-data-protection sections 4.3 and 4.4 |
| Audio is 1 s AEAD frames, fsync per frame, plaintext never touches disk. Capture format is 16 kHz mono Float32 | gap-local-data-protection section 6.3; gap-long-hands-free-dictation-pipeline section 5 (journal frames) and section 6.2; `SpeechAudioFormat` in HaloCore |
| Model root stays the shared interim folder, spelled once, not from the bundle id | add-model-store design.md D3; add-dev-signing design.md D6 |
| Schema migrations stay append-only. History UI, library views, the recovery screen, and the Team ID migration are out of this change | this change's binding decisions |

Pins re-checked on 2026-12-04 against the GitHub API:

| Pin | Result |
|---|---|
| `groue/GRDB.swift` tag `v7.12.1` | commit `ba709ef3c4976c5bde0eea7e997d6a7e31ac1c8d`, published 2026-11-30. It is still the latest release. License MIT |
| `sqlcipher/sqlcipher` tag `v4.20.0` | annotated tag, commit `355d4db92d3404e71faa8088d071a71d767807f4`, published 2026-10-27. License BSD-3-Clause |
| Newer SQLCipher tags, not adopted | `v4.21.0` (2026-12-01, maintenance, including a rare schema-rollback cache fix) and `v5.0.0-rc` (2026-12-01, not file-compatible with 4.x). D15 names 4.20.0, which is the build the benchmark measured. This change does not bump |
| `sqlcipher/SQLCipher.swift` | tags `4.20.0` and `4.21.0` exist. Not a dependency. The package ships a dynamic `SQLCipher.framework` |

What exists today on this branch: `HaloCore`, `HaloUI`, `HaloML`, `HaloModels`, `HaloPlatform`, the AppKit app, both XPC services, lint guards 1 to 8, smoke checks 1 to 14. `Packages/HaloData` does not exist. `AppDelegate` returns before creating a `ResourceCoordinator` when `XCTestConfigurationFilePath` is set, and returns even earlier for the snapshot and permission-probe launch arguments. `swift-format` lints `Packages/*/Sources`, `Packages/*/Tests`, and `Packages/*/Package.swift` only, so a vendor tree nested under `Packages/HaloData/Vendor/` is not formatted. `make docs-check` requires a `CLAUDE.md` for every directory in `Packages/`.

## Goals / Non-Goals

**Goals**

- One encrypted database and encrypted audio files, opened only by the app, with the key kept out of XPC and out of the log.
- SQLCipher linked statically, so Release ad hoc builds do not need a new framework and the system SQLite library cannot win symbol resolution.
- Schema v1 for dictations, meetings, notes, and audio refs, with FTS5 secure-delete, retention, and crypto-shredding.
- A recovery secret that can reopen the database in tests, and no recovery screen.
- `make test` offline, on temporary directories, with no login-keychain writes and no permission prompts.

**Non-Goals** (the owning change is in the proposal): history UI, library views, the change journal, the recovery-key screen, the app group container, the data protection keychain, moving the model store, live dictation or meeting capture, SQLCipher 4.21 or 5.

## Decisions

### D1. Static SQLCipher 4.20.0, compiled into the app

`Packages/HaloData/Vendor/SQLCipher/` is a local package named `SQLCipher` with one C target, `CSQLCipher`. It compiles the SQLCipher amalgamation (`sqlite3.c` plus `include/sqlite3.h`) and links `Security.framework` and `CoreFoundation.framework`, which `src/crypto_cc.c` includes. It does not produce a framework.

Both the amalgamation target and the GRDB header module that includes `sqlite3.h` use this `cSettings` list, so the header declares `sqlite3_key` and the compiled file defines it:

- `SQLITE_HAS_CODEC`
- `SQLITE_TEMP_STORE=2`
- `SQLITE_EXTRA_INIT=sqlcipher_extra_init`
- `SQLITE_EXTRA_SHUTDOWN=sqlcipher_extra_shutdown`
- `SQLITE_THREADSAFE=1`
- `SQLITE_ENABLE_FTS5`
- `SQLITE_ENABLE_SNAPSHOT`
- `SQLITE_OMIT_LOAD_EXTENSION`
- `SQLITE_ENABLE_DBPAGE_VTAB`
- `SQLCIPHER_CRYPTO_CC`
- `SQLCIPHER_OMIT_DEFAULT_LOGGING`
- `NDEBUG`

`SQLITE_OMIT_LOAD_EXTENSION` is deliberate. Retrieval uses Accelerate in memory (synthesis D12), not sqlite-vec, so leaving extension loading on would only add a way for a hostile SQL string to load a dylib. `SQLITE_ENABLE_COLUMN_METADATA` is not in the list. If the GRDB build fails on a missing column-metadata symbol, add that one flag to both targets and record it here. Do not add `ENABLE_LOAD_EXTENSION`.

The vendor script (task 2.1) downloads the `v4.20.0` tag archive, checks that `CIPHER_VERSION_NUMBER` in `src/sqlcipher.c` is 4.20.0, runs the tree's own configure and `make sqlite3.c`, and copies `sqlite3.c`, `sqlite3.h`, and `LICENSE.txt` into the package. Crypto provider selection happens at Halo's compile (`SQLCIPHER_CRYPTO_CC`), not by linking OpenSSL. If `make sqlite3.c` insists on probing `-lcrypto`, configure without that link and record the working command here. CI never runs configure. The committed amalgamation is the build input. Task 2.1 records its SHA-256 in the pin table below.

2026-12-04: the upstream `VERSION` file is the SQLite version `3.54.1`, not the SQLCipher version. `CIPHER_VERSION_NUMBER` is `4.20.0`, and that is what `PRAGMA cipher_version` reports. The working amalgamation command is `./configure --with-tempstore=yes --fts5` then `make sqlite3.c`. Autosetup's flag is `--fts5`; it does not offer `--enable-fts5`, and this configure does not probe `-lcrypto`. `SQLITE_ENABLE_DBPAGE_VTAB` is in the list because the secure-delete proof walks decrypted pages, including freelist pages, through `sqlite_dbpage`. `SQLCIPHER_OMIT_DEFAULT_LOGGING` keeps `sqlcipher_extra_init` from installing the default WARN logger before any connection can run a pragma. CommonCrypto's symbols come from libSystem; `-lcommonCrypto` does not resolve. The public `sqlite3.h` defines `SQLITE_HAS_CODEC` itself, because Swift rebuilds the clang module without the target's `cSettings` and would otherwise hide `sqlite3_key`.

To regenerate the Halo amalgamation, first reproduce the unpatched SHA-256 `8cd2347d18886fee4651153fabeeeffb7cec008700987dab1c00261febc4220f` using the pinned tag and configure command above. Then apply both Halo edits to the generated `sqlite3.c`. Initialize `default_hmac_algorithm` to `SQLCIPHER_HMAC_SHA256` so each codec inherits the on-disk profile at attachment. In `unixOpen`, obtain the PID once, compare it with `AtomicLoad(&randomnessPid)`, and on change use `AtomicStore` before the existing PRNG reset. In `unixRandomness`, publish the local PID with `AtomicStore` and use the local value and size in the time/PID fallback. Check the resulting SHA-256 against the dependency pin below.

Runtime proof, after the key is applied: `PRAGMA cipher_version` has prefix `4.20.0` (the community build reports `4.20.0 community`), `PRAGMA cipher_provider` is `commoncrypto`, and `PRAGMA compile_options` contains `HAS_CODEC`, `ENABLE_FTS5`, `TEMP_STORE=2`, and `OMIT_LOAD_EXTENSION`.

Alternative rejected: depend on `SQLCipher.swift` 4.20.0 and uncomment GRDB's stock fork lines. That embeds `SQLCipher.framework`. gap-swift-stack-parity-integration section 10.2 shows dyld refusing that framework in an ad hoc hardened app. Release stays ad hoc until row 24 (add-dev-signing D8). A static library has no separate Team ID, so library validation does not apply to it. Debug keeps the existing library-validation exception for `Halo.debug.dylib` (add-dev-signing D7). This change does not add another reason for that exception.

### D2. GRDB 7.12.1 fork, without the system SQLite module

`Packages/HaloData/Vendor/GRDB/` is a source drop of tag `v7.12.1` (commit `ba709ef3c4976c5bde0eea7e997d6a7e31ac1c8d`), not a git clone. Keep `LICENSE`, `Package.swift`, `GRDB/`, and `Sources/GRDBSQLite/`. Delete tests, Xcode projects, CocoaPods fixtures, and images before patching. `swift-format` does not scan this tree. Do not point swift-format at it.

The upstream comments say to uncomment a dependency on `SQLCipher.swift` and to delete the `GRDBSQLite` system-library target. Follow the deletion. Do not follow the uncomment. Also delete the `GRDB-dynamic` product so the fork cannot emit a framework, and delete the GRDB test target so the vendored manifest has nothing to fetch.

Replace the system library with a C target still named `GRDBSQLite`, so the existing `import GRDBSQLite` lines in GRDB stay valid:

- It depends on the `CSQLCipher` product of `../SQLCipher`.
- Its module map includes `shim.h` and does not contain `link "sqlite3"` or `link "SQLCipher"`.
- `shim.h` includes `sqlite3.h`.
- It has the same `cSettings` as D1, so the imported header declares the codec API.
- One empty C file compiles the module. `sqlite3.c` is compiled only by `CSQLCipher`.

`Package.swift` appends `.define("SQLITE_HAS_CODEC")` to `cSettings`, and `.define("SQLITE_HAS_CODEC")` plus `.define("HALO_STATIC_SQLCIPHER")` to `swiftSettings`. It does not append `.define("SQLCipher")`. In `GRDB/Core/Database+SQLCipher.swift`, the `#else` / `#error` branch gains `#elseif HALO_STATIC_SQLCIPHER` with `import GRDBSQLite`. The `SQLCipher` import branches stay for the unused CocoaPods path and are not compiled.

Add `useRawKey(_ key: Data)` on `Database` next to `usePassphrase`. It requires `key.count == 32`. It builds a 67-byte buffer: `x'`, 64 lowercase hex digits, and a closing `'`. That is `key_sz * 2 + 3` in `sqlcipher_cipher_ctx_key_derive` (SQLCipher 4.20.0). A 66-byte buffer has no closing quote, so SQLCipher does not treat it as a raw key and runs PBKDF2 on the text. The helper passes that buffer to `sqlite3_key` and `resetBytes` the buffer before return. It does not build a `String`, and it does not call `usePassphrase`: the `String` overload only wipes the `Data` copy it allocates, and `usePassphrase(_ data: Data)` does not wipe the caller's buffer. Passing the raw 32 bytes to `sqlite3_key` would run PBKDF2 (about 102 ms per connection in the gap report). `Packages/HaloData/Sources` must not call `usePassphrase`. The lint guard checks that.

2026-12-04: `PRAGMA kdf_iter` stays `256000` for a raw key. It is the configured iteration count, not evidence that derivation ran. The raw-key branch still derives the HMAC key with `fast_kdf_iter` (2). That is not the passphrase KDF. The proof is a reopen: an independently built 67-byte literal opens the file, and a 66-byte buffer, the bare 32 bytes, and the 64 hex digits alone do not. `GRDBSQLite` includes `Vendor/SQLCipher/include/halo_sqlite3.h` by a relative path. A `headerSearchPath` outside the package root is rejected by SwiftPM. Four upstream comment em dashes in the GRDB drop were replaced so the repo hygiene check can pass.

At the first call to `Database.openConnection`, a lazy Swift static constant runs `sqlite3_initialize()` once. All GRDB connections check its stored result before `sqlite3_open_v2`. This lets callers configure `Database.logError` before the first open and ensures concurrent first opens observe completed initialization. An initialization failure propagates as the same `DatabaseError` result code for all opens in that process.

The fork tracks GRDB security fixes by re-vendoring a tag and re-applying this diff. It does not drift from a live branch. No newer tag exists as of 2026-12-04.

`HaloData` depends on `HaloCore` and on this fork's `GRDB` product. Only the app target links `HaloData`. `HaloAppTests` imports it with `link: false`, matching the other packages. Services do not list it.

### D3. Interim root, and what is inside it

```
StoreLocation.root(applicationSupport:bundleIdentifier:)
  Debug default:  ~/Library/Application Support/io.github.camkeith.halo.dev/HaloData.noindex
  Release default: ~/Library/Application Support/io.github.camkeith.halo/HaloData.noindex
    halo.db (+ -wal, -shm)     SQLCipher, mode 0600, eligible for backup
    recovery.bin               mode 0600, eligible for backup
    Audio/                     mode 0700, Class A, excluded from backup
    Staging/                   mode 0700, Class A, excluded from backup
    Exports.tmp/               mode 0700, excluded from backup, emptied at open
```

`defaultRoot()` uses `FileManager` application-support for the user domain and `Bundle.main.bundleIdentifier`. Tests call `root(applicationSupport:bundleIdentifier:)` with a temporary directory and do not create the real root. `defaultRoot()` creates nothing.

This is the section 2.7 interim paragraph, not the shipping layout. The shipping paragraph says to resolve the group container and fail closed, with no fallback to Application Support. That resolver does not exist yet, so this function does not call `containerURL(forSecurityApplicationGroupIdentifier:)` and does not fall back from anything. `add-release-pipeline` replaces the body of `defaultRoot()` and migrates. Adding a silent fallback then would violate section 2.7. A unit test greps `Packages/HaloData/Sources` and `App/` for `containerURL(forSecurityApplicationGroupIdentifier:` and expects no hits.

Directory creation saves the process `umask`, sets `0077` for the creation calls, and restores it before returning. The store does not leave the process umask changed, because the app also writes model files. Created directories are `0700` and created database and recovery files are `0600`.

`Audio/` and `Staging/` get `URLFileProtection.complete` (Class A) on the directory, at creation via `FileAttributeKey.protectionKey` and again every open, and on each audio file after it is written. `URLResourceValues.fileProtection` is read-only in this SDK; the store uses the `NSURL` setter. The gap report measured that a non-sandboxed ad hoc binary can set this and that the value sticks. If setting it throws, the store throws `fileSystem` rather than keeping audio at Class C. `isExcludedFromBackup = true` is set on `Audio/`, `Staging/`, and `Exports.tmp/`, and re-set every open. It is not set on the root, on `halo.db`, or on `recovery.bin`. Excluding the root would also exclude the ciphertext backup synthesis section 8 item 11 asks for.

2026-12-04: `LocalStore.canApplyClassA` probes a scratch file. When `NSURLFileProtectionComplete` cannot be set and read back, the store does not mark `Audio/` or `Staging/`, because a class that sticks on the directory then makes child creates return EPERM. A later set that fails after a successful probe still throws `fileSystem`. The probe fails under the agent seatbelt (Cocoa 513). A normal process is the case the gap report measured, and the audio-file test requires Class A there.

The model store is not moved. add-dev-signing D6 (Debug and Release share `io.github.camkeith.halo/Models`, and a `.dev` Application Support folder did not exist) stays true for models. This change is the first writer of `~/Library/Application Support/io.github.camkeith.halo.dev/`, and only for `HaloData.noindex`.

### D4. Keys, the login keychain, and recovery.bin

Two 32-byte keys from `SecRandomCopyBytes`: `K_db` and `K_audio`. They live in a `KeyStore` actor.

- `MemoryKeyStore` is what tests use.
- `LoginKeychainStore` is what the app uses. Service string: `io.github.camkeith.halo.store.` plus the bundle identifier, so Debug and Release do not share items. Accounts: `k-db`, `k-audio`, `recovery-pending`. Attributes: `kSecClassGenericPassword`, `kSecAttrSynchronizable` false. Do not set `kSecAttrAccessible`. Do not set `kSecUseDataProtectionKeychain`. Do not set an access group.

2026-12-05: `SecItem.h` does not store `kSecAttrAccessible` on a macOS file keychain item unless the item is synchronizable or `kSecUseDataProtectionKeychain` is set. ThisDeviceOnly cannot be synchronizable. Setting the data protection flag on this ad hoc and self-signed build returns `errSecMissingEntitlement` (-34018), and the flag stays off until `add-release-pipeline` has a provisioning profile. The value written to the login keychain is `HALOKC01`, a version, and `AES.GCM.SealedBox.combined` of the raw key. The wrapping key is HKDF-SHA256, salt `Halo keychain v1`, info the account name, over the 16-byte host UUID from `gethostuuid`. A copy of the item does not open on another Mac. A raw 16-byte or 32-byte legacy value is sealed on the next read. The host UUID is not logged.

`make test` never constructs `LoginKeychainStore` and never calls `SecItemAdd`. The attribute dictionary is a pure function, and a test asserts the accessibility value, the absent data-protection flag, and `synchronizable == false`. The real keychain is proved by the manual launch: a second launch opens the same file, which is only possible if the first launch's key was read back. Do not call `security find-generic-password` in that task. The item's ACL can prompt when a different process reads it.

`K_db` stays in the store actor for the life of the pool. GRDB opens reader connections lazily, and each one needs the key. That is the gap report's "keep the key for the process lifetime". The key is not copied into a log, an error string, or an XPC message. The key type has no `Codable` conformance and does not live in `HaloCore`.

Recovery, with no screen:

- Secret: 16 bytes from `SecRandomCopyBytes`.
- Text form, for the future screen and for tests: RFC 4648 Base32, unpadded, lowercase, hyphenated every four characters. Sixteen zero bytes encode as `aaaa-aaaa-aaaa-aaaa-aaaa-aaaa-aa`. The app does not display this string.
- Wrapping key: HKDF-SHA256, salt `Halo recovery v1`, info `wrap`, 32 bytes, over the 16-byte secret.
- `recovery.bin`: 8 bytes `HALORK01`, then `UInt16` 1 little-endian, then `AES.GCM.SealedBox.combined` over `K_db || K_audio` (64 bytes). CryptoKit's combined form is nonce (12) || ciphertext || tag (16).
- The raw 16-byte secret is also stored as the `recovery-pending` keychain item. A later screen reads it, shows it, and deletes the item after the user confirms. This change never deletes it and never shows it.

Until that screen exists, a lost login keychain loses the library. The docs must say that. They must not say the user already holds a recovery key.

Unlock takes the 16-byte secret, opens `recovery.bin`, and writes `K_db` and `K_audio` back to the key store. A tag failure throws `wrongRecoverySecret` and does not write keys. Unlock is the function the future screen will call.

First-run and failure rules:

| Files and keys | Result |
|---|---|
| No `halo.db` and no `recovery.bin` | Generate keys, create the database, seal `recovery.bin`, store the pending secret. Log `recovery sealed` with no secret |
| `halo.db` and both keys | Open |
| `halo.db` and a missing key | `recoveryRequired`. Do not generate a key and do not create a replacement database |
| No `halo.db`, `recovery.bin` present | `recoveryRequired`. Do not mint a new empty library over a deleted file |
| `halo.db` and keys, `recovery.bin` missing | Seal a new `recovery.bin` from the current keys and replace `recovery-pending`. Log `recovery sealed` once |
| Wrong `K_db` | `wrongKey`. File bytes unchanged |
| Header is `SQLite format 3` | `plaintextDatabase`. File unchanged |

`changePassphrase` and `sqlite3_rekey` are not used.

### D5. Opening the pool

`LocalStore` is an actor. It is not `@MainActor`. It owns one `DatabasePool`. GRDB 7's pool is `Sendable`. Public methods are async, so a call from `AppDelegate` (main actor) runs the body on the store actor.

`Configuration.maximumReaderCount = 1` (one writer and one reader). In `prepareDatabase`, in this order:

1. `useRawKey` with `K_db`.
2. Read `cipher_version`, `cipher_provider`, and `cipher_hmac_algorithm`. A mismatch throws `cipherMismatch` and closes.
3. `PRAGMA secure_delete = ON`, `PRAGMA temp_store = MEMORY`, `PRAGMA cache_size = -131072` (128 MB per connection), `PRAGMA mmap_size = 0`. Read them back. `secure_delete` must be 1, `temp_store` must be 2, and `mmap_size` must be 0, or the open throws `cipherMismatch`.

Two connections at 128 MB are the 256 MB cap. D15's figure is the cap for the pool, not an allocation of 256 MB on every connection. `prepareDatabase` sets `PRAGMA cache_size = -131072` and reads it back; a mismatch throws `cipherMismatch`. The open log builds `cacheCapKiB` from that read-back times the connection count (`readerCount + 1`), which is 262144 for this pool. It does not hardcode the cap. GRDB's own `validateSQLCipher` runs `PRAGMA cipher_version` before `prepareDatabase`; that pragma does not set keying parameters. `busyMode` stays `.immediateError`. A `SQLITE_BUSY` from `wal_checkpoint(TRUNCATE)` throws `checkpointIncomplete`, not `fileSystem`.

Public store methods take one exclusive turn. `close`, a second `open`, and a delete cannot run in the gap where the actor is suspended on `pool.write`, `pool.read`, or the key store. GRDB still serializes SQL on one pool. An outside pool can hold a reader, and that is the `SQLITE_BUSY` case above.

SQLCipher trace logs can include key material. The vendored SQLCipher build defines `SQLCIPHER_OMIT_DEFAULT_LOGGING`, so the process-wide log level starts at NONE. Each connection leaves that global alone because changing it can race with other connections reading it. The source guard rejects SQLCipher logging pragmas and GRDB logging methods under `Packages/HaloData/Sources`. OpenTests reads back NONE.

The vendored codec starts with HMAC_SHA256 before key attachment. SQLite reserves 48 bytes on each page for the IV and MAC. Changing the codec after attachment can leave SQLite's page reserve at 80 bytes even when the codec reports SHA256. OpenTests checks both the algorithm and the decrypted page-one reserve byte.

Before opening an existing file, read its first 16 bytes. If they are `SQLite format 3\0`, throw `plaintextDatabase` and do not create a pool. After migrate, read them again. A silent plaintext database fails even if SQLCipher returned success.

Journal mode is WAL, which `DatabasePool` requires. GRDB sets `synchronous = NORMAL` for WAL. Do not override it. Foreign keys stay at GRDB's default of on.

`DatabaseMigrator` registers one migration, `v1`, and does not set `eraseDatabaseOnSchemaChange`. Migrating an already-migrated database is a no-op.

On open, off the calling actor's caller: re-apply protection classes and backup exclusions, empty `Exports.tmp/`, delete `Staging/` files that have no recording row (ciphertext with no key), run retention, checkpoint the WAL with `TRUNCATE`, and log one `.notice` line on `HaloLog.store`:

```
store opened cipher=4.20.0 cacheCapKiB=262144 connections=2 root=~/Library/Application Support/<bundle id>/HaloData.noindex
```

The home directory is written as `~`. Every interpolation is `privacy: .public`. The line does not include a path under a user name other than that `~` form, and does not include row contents. Failures log `store open failed reason=<case>` with the case name only.

If `fdesetup status` reports FileVault off, log `filevault=off` once per open. On, log `filevault=on`. Any other result logs `filevault=unknown`. Do not log the raw `fdesetup` output. A FileVault warning does not fail the open. There is no dialog.

### D6. Schema v1

The v1 SQL lives in `Packages/HaloData/Sources/HaloData/Migrations/v1.sql` and is the only statement list of migration `v1`. Task 7.1 records its SHA-256 in the pin table and in `MigrationTests`. A later edit of that file fails the test. New tables and columns are a new migration file.

```sql
CREATE TABLE dictation (
  id TEXT PRIMARY KEY NOT NULL,
  created_at TEXT NOT NULL,
  expires_at TEXT NOT NULL,
  bundle_id TEXT,
  raw_text TEXT NOT NULL,
  cleaned_text TEXT
);

CREATE TABLE meeting (
  id TEXT PRIMARY KEY NOT NULL,
  created_at TEXT NOT NULL,
  title TEXT,
  started_at TEXT,
  ended_at TEXT
);

CREATE TABLE note (
  id TEXT PRIMARY KEY NOT NULL,
  created_at TEXT NOT NULL,
  title TEXT,
  body TEXT NOT NULL
);

CREATE TABLE recording (
  id TEXT PRIMARY KEY NOT NULL,
  subject_kind TEXT NOT NULL CHECK (subject_kind IN ('dictation', 'meeting')),
  subject_id TEXT NOT NULL,
  created_at TEXT NOT NULL,
  audio_expires_at TEXT,
  sample_rate INTEGER NOT NULL,
  channel_count INTEGER NOT NULL,
  frame_count INTEGER NOT NULL,
  byte_count INTEGER NOT NULL,
  relative_path TEXT NOT NULL,
  wrapped_file_key BLOB NOT NULL
);

CREATE INDEX dictation_expires_at ON dictation (expires_at);
CREATE INDEX recording_audio_expires_at ON recording (audio_expires_at);
CREATE INDEX recording_subject ON recording (subject_kind, subject_id);
```

`TEXT PRIMARY KEY` keeps SQLite's implicit `rowid`, which the FTS external-content tables use. Public ids are lowercase UUID strings. Timestamps are UTC `yyyy-MM-dd'T'HH:mm:ss'Z'`, which sort lexicographically. `expires_at` and `audio_expires_at` are `created_at` plus `30 * 86400` seconds.

FTS5, one table per text parent, `tokenize = 'unicode61'`, `content` pointing at the parent, `content_rowid = 'rowid'`:

- `dictation_fts` over `raw_text`, `cleaned_text`
- `meeting_fts` over `title`
- `note_fts` over `title`, `body`

After each virtual table:

```sql
INSERT INTO dictation_fts(dictation_fts, rank) VALUES('secure-delete', 1);
```

The same statement for `meeting_fts` and `note_fts`. Insert, delete, and update triggers keep each index in sync. The delete trigger uses the FTS5 delete command (`VALUES('delete', old.rowid, ...)`), which is what `secure-delete` overwrites.

No journal tables, no vector columns, no attachment table. Those are later migrations.

Search takes a scope (`dictation`, `meeting`, or `note`) and a string bound to `MATCH ?`. An FTS error becomes `invalidQuery`. Results are ids. The function may return the matched text to its caller. It does not log that text.

### D7. Secure-delete proof

Encryption alone hides tokens from `strings` on the file. A scan of the raw `halo.db`, WAL, and SHM bytes looks for plaintext inside ciphertext, so it passes whenever encryption is on, including when `secure_delete` is off. `sqlcipher_export` and a normal `SELECT` miss deleted bytes. `sqlite3_serialize` uses the backup API, which SQLCipher 4.20 rejects. The secure-delete test has to show that a holder of the key also cannot read the deleted token back out of the decrypted pages.

1. Insert a dictation whose raw text is a single token `halomarker` plus 16 hex digits. The token bytes are present in some decrypted page. FTS5's `dictation_fts_data.block` is not that raw UTF-8 sequence; the page walk is the proof.
2. Read `PRAGMA secure_delete`. The test fails unless it is 1.
3. Commit the delete. Then `wal_checkpoint(TRUNCATE)` outside that transaction. Both frame counts must be 0. SQLite will not checkpoint the pages of a write transaction that is still open, and GRDB's `checkpoint()` throws only when the SQLite result is not `SQLITE_OK`, so a partial checkpoint can look successful.
4. Reopen. Walk every decrypted page of `main` through `sqlite_dbpage`, which uses the pager and therefore includes freelist pages. The token is absent.

`PRAGMA secure_delete = ON` (not `FAST`) is what overwrites free space. FTS5 `secure-delete` only removes the token from live `dictation_fts_data` rows. A second database opened with `secure_delete` off, the same schema, the same delete, and a truncate checkpoint whose frame counts are both 0 still has the token on a decrypted page. That is what shows the page walk can see the leftover.

2026-12-04: the negative control above passes, and the production path's page walk finds the token before the delete and not after.

### D8. Audio frames and crypto-shredding

Samples are little-endian Float32, 16,000 Hz, one channel, matching `SpeechAudioFormat`. One sealed frame is 16,000 samples. The final frame may be shorter (1 to 15,999). An empty frame is rejected.

The file is created at `Staging/<uuid>.haloaudio` and renamed to `Audio/<uuid>.haloaudio` on finish. The row's `relative_path` is updated to the Audio path before protection and mode are set, so a throw from those calls does not leave the only ciphertext unreferenced. Open repairs a row whose file is already at `Audio/<id>.haloaudio` while `relative_path` still says `Staging/<id>.haloaudio`, and it does that before it deletes unreferenced files. `recording.relative_path` stores that relative path and rejects an absolute path or a `..` component.

File layout, little-endian:

| Offset | Contents |
|---|---|
| 0 | 8 bytes `HALOAF01` |
| 8 | `UInt16` version 1 |
| 10 | `UInt16` header length 40 |
| 12 | 16-byte recording id |
| 28 | `UInt32` sample rate 16000 |
| 32 | `UInt16` channel count 1 |
| 34 | `UInt16` format 1 (Float32) |
| 36 | 4-byte nonce prefix |
| 40 | frames |

Each frame: `UInt32` index, `UInt32` plaintext byte count, `UInt32` ciphertext byte count, then ciphertext including the 16-byte GCM tag. The nonce is the 4-byte prefix followed by the index as an 8-byte big-endian integer. AAD is the magic, the recording id, and the index as a little-endian `UInt32`. Frames are independent, so a reader can seek to an index.

The file key is 32 random bytes. `wrapped_file_key` is `AES.GCM.SealedBox.combined` of that key under `K_audio`, with a one-byte version `1` in front. The raw file key is not stored. After `useRawKey`-style sealing, the temporary key buffer is reset.

After each frame the writer `synchronize()`s the file handle and updates `frame_count` and `byte_count` in the same database transaction as the caller's await. Every tenth frame also calls `fcntl(F_FULLFSYNC)`. Callers await the actor. They do not call the writer from a Core Audio render callback. A crash loses at most the frame that had not returned.

Deleting a recording, a dictation, or an expired row commits the delete of the recording row (and the dictation row, when that is the subject), then checkpoints `TRUNCATE` with both frame counts at 0, and only then unlinks the file. A checkpoint inside the still-open write transaction does not cover that transaction's pages. The unlink waits for the zero frame counts; a partial checkpoint throws `checkpointIncomplete` and leaves the file. After that checkpoint the saved wrapped-key bytes are absent from every decrypted page, including freelist pages. A copy of the ciphertext cannot be opened from `K_db`, `K_audio`, or the recovery secret, because the file key existed only inside that blob. A live-row check is not enough: the row is gone as soon as the delete commits, while the wrapped key can still sit on a freed page or in the WAL.

2026-12-04: open also unlinks `Audio/` files that have no recording row, and only after the same zero-frame truncate, so a crash between the checkpoint and the unlink is finished on the next open.

`Exports.tmp/` is created and emptied at open so a later export change has the directory synthesis 2.7 names. This change writes nothing else there.

### D9. Retention

`RetentionPolicy.dictationSeconds` and `meetingAudioSeconds` are both `30 * 86400`. There is no settings read.

`runRetention(at:)`:

- Deletes each dictation with `expires_at <= instant`, including its FTS row (by the trigger) and its recording (D8).
- Deletes each meeting recording with `audio_expires_at <= instant`, and leaves the meeting row and `meeting_fts`.
- Does not delete notes.
- Checkpoints `TRUNCATE` once at the end.

Open calls `runRetention(at: Date())`. Tests pass a fixed instant. A dictation created at `2026-01-01T00:00:00Z` is removed at `2026-01-31T00:00:00Z` and kept at `2026-01-30T23:59:59Z`.

Retention expiry skips Trash because Trash does not exist yet (`add-change-journal`). The privacy-page wording about snapshots is not part of this change. The mechanism does not promise secure erase of the underlying SSD.

### D10. App wiring, logging, and the seed

`HaloLog.store` is a `Logger` with category `store`, next to the existing loggers in `HaloCore`.

In `AppDelegate.applicationDidFinishLaunching`, the snapshot and permission-probe returns stay first. The test-host return stays where it is and does not create a `LocalStore`. After that return, the existing coordinator and onboarding setup is unchanged. A new unstructured `Task` calls `localStore.open()`. The task is not awaited on the main actor. A thrown open logs `store open failed` and does not stop onboarding.

Debug only, and only when the arguments contain `-HaloSeedStore` immediately followed by `YES`: after a successful open, insert one dictation with `raw_text` exactly `halo-seed-marker` and `bundle_id` nil, and seal 16,000 samples of `0` as one frame. Log `store seeded` with no marker text. The trigger reads `ProcessInfo.processInfo.arguments`, not `UserDefaults`. Release compiles the trigger out (`#if DEBUG`).

The seed exists so the on-disk check does not wait for `add-dictation-history`. It is not a history feature.

### D11. Confinement guard and smoke check 15

Lint guard 9, `storeConfinement`, follows the shape of guard 6:

- No package manifest other than `Packages/HaloData/Package.swift`, `Packages/HaloData/Vendor/GRDB/Package.swift`, and `Packages/HaloData/Vendor/SQLCipher/Package.swift` names `GRDB` or `SQLCipher`. The SQLCipher manifest is the static library itself; the guard still rejects every other manifest.
- No Swift file outside `Packages/HaloData` imports `GRDB`. The import regex accepts an access level, like guards 1, 5, and 6.
- No Swift file under `Services/` imports `HaloData` or `GRDB`.
- No module map, Swift file, or package manifest under `App`, `Services`, `AppTests`, or `Packages` contains `link "sqlite3"` or `-lsqlite3`. The scan does not read `sqlite3.c`.
- No file under `Packages/HaloData/Sources` contains `usePassphrase`.

Smoke check 15, `sqlcipher-binding`, on the configuration under test:

- Resolve the app Mach-O the way check 12 does (`Halo.debug.dylib` when Debug emitted one, otherwise the executable).
- `nm -m` on that binary has a line for `_sqlite3_open_v2` that does not contain `undefined` and does not contain `libsqlite3`.
- `nm` on each service executable has no `_sqlite3_open_v2`.
- `otool -L` of the app binary and both service executables contains neither `libsqlite3` nor `SQLCipher.framework`.
- `find` of the app bundle finds no `SQLCipher.framework`.

The `nm` line is the binding check from the gap report, restated for a static library. A dynamic framework would have shown `(from SQLCipher)`. A static link shows a defined symbol in the app image. An undefined symbol, or one `from libsqlite3`, is a failure, because that is the silent-plaintext trap (synthesis R8).

2026-12-04: Debug app symbols, including `_sqlite3_open_v2`, live in `Halo.debug.dylib`. `ls` sorts the stub `Halo` first, so a `head -1` pipeline runs `nm` on the stub, which has no such symbol. The smoke check resolves the dylib the way check 12 does, requires a non-undefined `_sqlite3_open_v2` line, and fails the command if that line is missing. `otool -L` and `find` reject `libsqlite3` and `SQLCipher.framework`. Task 11.1's verify command follows that, with `&&` between the checks.

### D12. Tests

Swift Testing, in `Packages/HaloData/Tests`. Each suite uses a temporary directory it deletes and a `MemoryKeyStore`. No suite constructs `LoginKeychainStore`, opens a socket, or reads the real Application Support root.

| Suite | Covers |
|---|---|
| `StoreLocationTests` | path join for `.dev` and the unsuffixed id; `root(...)` creates nothing; sources do not call the app-group API |
| `KeyStoreTests` | attribute dictionary; Base32 vector of 16 zero bytes; HKDF wrap and unwrap; wrong secret fails |
| `OpenTests` | new database header and pragmas, including readback of `secure_delete` 1, `temp_store` 2, and `mmap_size` 0; a 67-byte raw-key reopen and rejection of a 66-byte buffer, the bare 32 bytes, and the hex text; second open reuses v1; wrong key leaves bytes unchanged; plaintext header fails; missing key on an existing file is `recoveryRequired`; no `halo.db` with `recovery.bin` present is `recoveryRequired` |
| `MigrationTests` | identifiers equal `["v1"]`; v1 SQL SHA-256 matches the pin; opening twice does not duplicate rows |
| `WriteSearchTests` | insert dictation, meeting, note; search finds the token; `"` is `invalidQuery`; a later search works |
| `SecureDeleteTests` | D7 decrypted-page walk, `secure_delete` is 1, truncate frame counts are both 0, and the `secure_delete` off control still finds the token |
| `AudioFrameTests` | round trip of one second and of a short final frame; raw file has no Float32 payload; Class A and backup flags; relative path rejection |
| `CryptoShredTests` | after a zero-frame truncate, the wrapped-key bytes are absent from decrypted pages; the copied ciphertext is not opened by the keys the store still holds |
| `RetentionTests` | the three D9 scenarios at the fixed instants |
| `RecoveryTests` | remove key items from the memory store, unlock with the secret, read the old row; wrong secret writes nothing |

`swift test --package-path Packages/HaloData` is allowed. `make test` is the gate. `make test-core` stays HaloCore only.

The manual acceptance (task 10.3) is the one launch. It uses the seed, checks the log, the header, and `strings`, relaunches to prove the keychain round trip, then runs `make test` and checks the real database inode is unchanged. It does not grant a permission, does not run `tccutil`, and does not read the keychain with `security`.

## Dependency pins

Checked on 2026-12-04. No SwiftPM URL dependency is added.

| Component | Pin | License | Notes |
|---|---|---|---|
| GRDB | tag `v7.12.1`, commit `ba709ef3c4976c5bde0eea7e997d6a7e31ac1c8d` | MIT (`LICENSE` in the vendor tree) | Latest release on that date. Fork diff is D2 |
| SQLCipher | tag `v4.20.0`, commit `355d4db92d3404e71faa8088d071a71d767807f4` | BSD-3-Clause (`LICENSE.txt` in the vendor tree) | Halo-patched amalgamation SHA-256 `6b597b10017c22d81c06541169d358cde8c3abf75caa99c42fcaa297b2e03e01` (2026-12-11). The upstream license text does not contain the letters BSD; the copy is prefixed with `BSD-3-Clause License` |
| SQLCipher 4.21.0 | not used | BSD-3-Clause | Maintenance release, 2026-12-01. Open question 1 |
| SQLCipher.swift | not used | BSD-style community license on the Swift package | Dynamic framework. Rejected in D1 |

About-window attribution for these licenses is `add-release-pipeline` (third-party notices). The license files travel in `Vendor/` now. Resolved 2026-12-07 by `add-license`: Settings › About now lists GRDB (MIT) and SQLCipher (BSD 3-Clause) and LICENSING.md lists them with their license files; bundled notice files stay with `add-release-pipeline`.

## Risks / Trade-offs

| # | Risk | Mitigation |
|---|---|---|
| K1 | The amalgamation fails to compile on Xcode 26.0.1, or `make sqlite3.c` wants OpenSSL | task 2.1 stops and records the compiler or configure error. Do not switch to `SQLCipher.swift` to get past it |
| K2 | GRDB's `import GRDBSQLite` does not see `sqlite3_key` because the header was parsed without `SQLITE_HAS_CODEC` | D1 puts the same flags on both C targets. `OpenTests` asserts `cipher_version` |
| K3 | A leftover `link "sqlite3"` binds the app to the system library and `PRAGMA key` silently does nothing | guard 9 and smoke check 15. `OpenTests` reads the file header |
| K4 | The interim root is readable by any same-user process. Encryption holds only while the login keychain item's ACL is not approved for that process | Accepted for the interim root (synthesis section 2.7). The shipping fix is the data protection keychain in `add-release-pipeline`. Do not log the key, which would skip the ACL entirely |
| K5 | `recovery-pending` means the recovery secret is still on this Mac. A lost login keychain loses the library, and a same-user process that can read the item and the host UUID can unwrap `recovery.bin` | The screen that moves the secret into the user's hands is an open owner decision. Docs say so. The item is sealed to the host UUID and is not synchronizable. The data protection keychain, which is what can store ThisDeviceOnly, stays in `add-release-pipeline` |
| K6 | 128 MB on two connections is less cache than the single 256 MB benchmark connection | The cap matches D15. The working set of v1 is small. A later change can remeasure before raising `maximumReaderCount` |
| K7 | Vendoring GRDB hides upstream fixes | The pin is a tag. The preflight records a newer tag and does not bump it inside this change. A security fix is a follow-up that re-vendors |
| K8 | Class A or backup exclusion fails on a volume that is not APFS | The store throws `fileSystem` instead of writing unprotected audio. Tests run on the local volume |
| K9 | The Debug `.dev` Application Support directory is new and could be mistaken for a moved model store | Docs and D3. Models stay under the unsuffixed path. The manual task checks the model root's inode is unchanged |
| K10 | FTS5 does not store the marker as raw UTF-8, so a naive block scan fails | D7 walks decrypted pages. The token is in a page before the delete and in none after. The shadow `block` column is not the raw token |

## Migration Plan

No user library exists. The interim root is new. Rollback of this change is to delete the Debug or Release `HaloData.noindex` directory. That deletes the only copy of the library. There is no model-store migration in this change.

`add-release-pipeline` moves this directory into the group container once, on the first Team-ID-signed launch, and switches the key items to the data protection keychain. The database file format does not change in that move. Schema changes between now and then are new migration identifiers, so the moved file still opens.

## Open Questions

None blocks the mechanism. The screen question is intentionally unresolved.

1. Adopt SQLCipher 4.21.0 before implementation? Default: no. D15 and the benchmark are 4.20.0, and 4.21.0 is three days old and unmeasured here. Its schema-rollback cache fix is real and rare. A follow-up can vendor 4.21.0 after a test that a 4.20.0 file still opens. Do not adopt 5.0, which is not file-compatible.
2. Recovery-key experience. Still open. What the sheet says, when it appears, and what happens if the user dismisses it are not decided. This change seals the secret and can unlock with it. It does not show it. Losing both the login keychain and the secret loses the library; until the screen ships, the user has not been given the secret, so losing the login keychain is enough.
3. Dictation audio shorter than 30 days (the gap report's "discard after a successful insert") is a setting. Default here is the section 11 history window of 30 days for the row and its audio. `add-dictation-history` owns the control.

## Review findings (2026-12-04)

All five findings were confirmed and applied. None was rejected.

1. **Secure delete (blocking).** D7 and `SecureDeleteTests` now walk every decrypted page, including freelist pages, after a truncate checkpoint whose frame counts are both 0, and fail unless `secure_delete` is 1. A second database with `secure_delete` off still contains the token, so the walk is not a ciphertext scan. `OpenTests` reads back `secure_delete`, `temp_store`, and `mmap_size`.
2. **Crypto-shred checkpoint (important).** The delete commits, then `TRUNCATE` must report both frame counts as 0, and only then is the audio file unlinked. `CryptoShredTests` searches decrypted pages for the wrapped-key bytes.
3. **Raw key length (important).** `useRawKey` builds a 67-byte buffer, passes it to `sqlite3_key`, and wipes it. `kdf_iter` stays 256000 either way, so the proof is the independent reopen described in D2.
4. **Cipher log level (nit).** D5 uses the build-time default and guards against per-connection setters.
5. **Smoke binding (blocking).** Check 15 and task 11.1 `nm` `Halo.debug.dylib`, require a non-undefined `_sqlite3_open_v2`, and reject `libsqlite3` and `SQLCipher.framework` with `otool -L` and `find`. A missing symbol fails the command.

Schema v1 SHA-256, recorded 2026-12-04: `f06dcfa3ff974a43a170288d74ac5f830a48e25d14e04e37ad8cf3565da554f7`. Pin re-check the same day: GRDB `v7.12.1` is still the latest tag; SQLCipher tags newer than `v4.20.0` are `v4.21.0` and the `v5.0.0` betas and rc, already listed above and not adopted. The recovery-key screen remains an open owner decision. This change does not build it.
