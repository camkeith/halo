# Proposal: add-local-store

## Why

Halo's library has to be encrypted on the Mac, not merely stored there. Wispr Flow keeps a plaintext `flow.sqlite` (about 694 MB in the studied install) that any same-user process can open, and it uploads metadata. Any same-user process can also read `~/Library/Application Support`, so a file that starts with `SQLite format 3` is not a private library. Synthesis D15 and section 2.7 specify one SQLCipher database, a raw 256-bit key, FTS5 secure-delete, per-recording AES-256-GCM audio, and crypto-shredding. Row 9 of section 10 is this change. It depends only on the scaffold, which has merged.

The shipping layout (an app-group container and the data protection keychain) needs an Apple Developer Team ID. That membership does not exist yet (synthesis R1 and section 11). Section 2.7 allows an interim development root until it does. This change builds the encrypted store on that interim root. It does not build the Team ID migration, a history screen, a library browser, or the recovery-key screen. The recovery-key experience remains an open owner decision.

## What Changes

- **New package `HaloData`**, linked only by `Halo.app`. It owns the database pool, the schema, the key handling, the audio files, and retention. `HaloSpeech.xpc` and `HaloLLM.xpc` do not link it and do not import it. The database key is not a type in `HaloCore`, is not `Codable`, and is not part of any XPC contract.
- **SQLCipher 4.20.0, compiled from source and linked statically into `Halo.app`.** No `SQLCipher.framework`, and no dependency on `SQLCipher.swift`. The official Swift package is a dynamic framework. Debug launches that framework only because the app keeps a Debug-only library-validation exception, and Release is ad hoc until `add-release-pipeline`, so a non-system framework will not load (gap-swift-stack-parity-integration section 10.2). A static library removes that failure and removes a framework from the bundle.
- **A GRDB 7.12.1 fork** that uses the static library. The fork deletes GRDB's system-SQLite target (the one whose module map contains `link "sqlite3"`). It does not uncomment the upstream `SQLCipher.swift` lines, because those pull the dynamic framework back in.
- **Interim store root**, not the app group container. Debug: `~/Library/Application Support/io.github.camkeith.halo.dev/HaloData.noindex`. Release: `~/Library/Application Support/io.github.camkeith.halo/HaloData.noindex`. The directory is mode `0700` and named `.noindex`. `halo.db` and `recovery.bin` are mode `0600` and are eligible for backup as ciphertext. `Audio/`, `Staging/`, and `Exports.tmp/` are excluded from backup. `Audio/` and `Staging/` use Class A file protection (`NSURLFileProtectionComplete`). The model store stays at `~/Library/Application Support/io.github.camkeith.halo/Models` (add-model-store D3, add-dev-signing D6). This change does not move it.
- **Keys.** A raw 32-byte database key and a raw 32-byte audio key, generated with the system RNG. They are stored in the login keychain, not synchronizable, and without `kSecUseDataProtectionKeychain` (that flag needs a provisioning profile; on a file keychain `kSecAttrAccessible` is not stored). Each item is an AES-GCM envelope sealed to the host UUID, so a copy does not open on another Mac. SQLCipher is given the raw key in the `x'<64 hex>'` form so it does not run PBKDF2. HMAC is `HMAC_SHA256`. The page-cache configuration is capped at 256 MB for the pool. `PRAGMA secure_delete = ON` and `PRAGMA temp_store = MEMORY`.
- **Recovery material, with no screen.** A 128-bit recovery secret wraps both keys into `recovery.bin`. The secret is also held in the login keychain until a future screen can show it. This change never displays it, never logs it, and never builds the sheet. Losing the login keychain before that screen exists loses the library, because the user has not been shown the secret. The unlock function is implemented and tested. The wording and the moment the user must confirm they saved it stay an open owner decision (synthesis section 11, "Recovery key").
- **Schema v1, append-only.** Tables for dictations, meetings, notes, and audio recordings, plus an FTS5 index on each text table with the `secure-delete` option. GRDB migrations are registered so a later change adds `v2` and does not edit the `v1` text. There is no change journal, no vectors, and no graph.
- **Audio frames.** 16 kHz mono Float32, the same layout as `SpeechAudioFormat`, sealed as AES-256-GCM in one-second frames under a per-recording key wrapped by the audio key. Deleting the recording removes the wrapped key and the file. A copy of the ciphertext kept by a test cannot be decrypted afterward.
- **Retention.** Dictation rows, and their audio, expire 30 days after creation. Meeting audio expires 30 days after creation and the meeting text stays. Notes do not expire. These are the section 11 defaults. The settings UI belongs to `add-dictation-history`.
- **Launch.** The app opens the pool off the main actor. A test host (`XCTestConfigurationFilePath`) does not open it and does not touch the keychain or the real root. A Debug-only launch argument `-HaloSeedStore YES` writes one known row and one silent second of audio so the on-disk check does not need a live dictation. Release compiles that argument out.
- **Checks.** `make smoke` gains check 15: `sqlite3_open_v2` is defined inside the app binary, and neither the app nor either service links `libsqlite3` or `SQLCipher.framework`. Unit tests cover open, migrate, write, FTS search, a secure-delete page scan, crypto-shred, recovery unlock, and a wrong key. `make test` stays offline.

## Capabilities

### New Capabilities

- `local-store`: where Halo keeps the library, how the database and audio are encrypted, how keys and the recovery secret are handled, what schema v1 contains, how deletion and retention remove text and audio, and which process is allowed to open the database.

### Modified Capabilities

None in `openspec/specs/` (empty until earlier changes are archived). This change adds requirements to the `build-system` capability (static SQLCipher, the store confinement guard, smoke check 15) as ADDED requirements.

## Out of scope (deferred, with the change that owns each)

- The recovery-key screen, its wording, and the confirmation that the user saved the secret. The owner decision is still open. This change only seals and unlocks the secret.
- History UI: the Dictations section, playback, retry, and retention settings (`add-dictation-history`, synthesis row 10).
- Library views, folders, search UI, and Trash (`add-library-views`, row 15, and `add-change-journal`, row 9a).
- The Team ID migration: the app group container, `kSecUseDataProtectionKeychain`, the embedded provisioning profile, and the one-time move off the interim root (`add-release-pipeline`, row 24). That change also owns moving `ModelStoreLocation.defaultRoot()` into the container (add-model-store D3). This change does not call the app-group API and does not add an app-group entitlement.
- The change journal, Undo, and note versions (`add-change-journal`).
- Attachment files, vectors, the graph, `mcp.json`, and Touch ID lock.
- Wiring live dictation or meeting capture into the store. Those changes write rows through this package once they exist. The seed argument is the only writer in this change.
- SQLCipher 5, and SQLCipher 4.21.0. The pin stays 4.20.0, which is what D15 and the benchmark measured. 4.21.0 (2026-12-01) is recorded in design.md and is not adopted here.

## Dependencies

- `add-app-scaffold` (merged): app target, `HaloCore`, `project.yml`, Makefile, lint guards, smoke checks, CI.
- No Team ID and no Apple Developer Program membership. The interim root is the point of that choice.
- The branch already contains the model store, speech service, dev signing, window chrome, and permissions onboarding. This change does not alter their behavior except the shared launch path in `AppDelegate` and the docs. It does not depend on `add-dictation`.

## Impact

- New: `Packages/HaloData/` (package, sources, tests, CLAUDE.md, and `Vendor/` containing the GRDB fork and the SQLCipher amalgamation). The amalgamation is a large generated C file and is committed so CI does not download or configure SQLCipher.
- Modified: `project.yml` (package, app dependency, scheme test target; not the services), `Scripts/lint-guards.sh` (guard 9), `Scripts/smoke-check.sh` (check 15), `App/AppDelegate.swift`, `Packages/HaloCore/Sources/HaloCore/HaloLog.swift` (the `store` logger), README.md, CLAUDE.md, `Packages/HaloCore/CLAUDE.md`.
- New third-party source in the app process: GRDB 7.12.1 (MIT) forked locally, and SQLCipher 4.20.0 (BSD-3-Clause) compiled in. No new Swift package from GitHub. `Package.resolved` does not gain a SQLCipher or GRDB pin, because both are path dependencies.
- Network: none in `make test`. The pin check and the one-time vendor download are manual preflight steps.
- Disk: a new `HaloData.noindex` directory under Application Support. Debug uses the `.dev` bundle id, so this is the first Halo feature that creates `~/Library/Application Support/io.github.camkeith.halo.dev/`. Models stay in the shared, unsuffixed folder.
- Privacy: transcript text and audio exist on disk only as ciphertext. Logs name cipher version, cache cap, and error cases. They do not contain the key, the recovery secret, transcript text, or audio.
