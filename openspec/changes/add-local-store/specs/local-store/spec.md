# Spec Delta: local-store

## Purpose

Defines how Halo stores the library on this Mac: one SQLCipher database and per-recording encrypted audio under an interim Application Support root, who may open that database, how keys and the recovery secret are handled, what schema v1 contains, and how deletion and retention remove text and audio.

## ADDED Requirements

### Requirement: Only the app opens the database
Only `Halo.app` SHALL open the library database. The database key SHALL NOT cross XPC, SHALL NOT be `Codable`, and SHALL NOT be logged. A service process SHALL NOT link the store package and SHALL NOT import it.

#### Scenario: Service process
- **WHEN** the speech service or the LLM service is built
- **THEN** its binary does not define `sqlite3_open_v2` and it does not import the store package

#### Scenario: Key handling
- **WHEN** the store opens, fails, or writes a log line
- **THEN** the log line does not contain the database key, the audio key, or the recovery secret

### Requirement: Interim store root
The library SHALL live under one store root: `~/Library/Application Support/<bundle identifier>/HaloData.noindex`. Debug and Release SHALL use different bundle identifiers in that path. The root SHALL be created mode `0700`. The store SHALL NOT resolve an app group container and SHALL NOT add an app-group entitlement. Model files SHALL stay in the existing model store.

#### Scenario: Debug and Release roots differ
- **WHEN** a Debug build and a Release build each resolve the store root
- **THEN** the Debug path ends in `io.github.camkeith.halo.dev/HaloData.noindex` and the Release path ends in `io.github.camkeith.halo/HaloData.noindex`

#### Scenario: Root is created privately
- **WHEN** the store creates the root
- **THEN** the directory mode is `0700`, the name ends in `HaloData.noindex`, and `halo.db` and `recovery.bin` are mode `0600`

#### Scenario: App launched as a test host
- **WHEN** `make test` launches `Halo.app` as the host of its unit tests
- **THEN** the app does not create the store root, does not open a database, and does not write a keychain item

### Requirement: Database encryption
`halo.db` SHALL be a SQLCipher 4.20 database opened with a raw 256-bit key and `HMAC_SHA256`. The pool page-cache cap SHALL be 256 MB. The open SHALL set `secure_delete` on, `temp_store` to memory, and `mmap_size` to 0. The file header SHALL NOT be `SQLite format 3`. A wrong key, a missing key, or a plaintext file SHALL fail the open and SHALL leave existing files unchanged. The key SHALL be a 67-byte raw literal, not the 256000-iteration passphrase KDF.

#### Scenario: Raw key literal
- **WHEN** a database created with the 32-byte key is opened again
- **THEN** the 67-byte `x'<64 hex>'` form of that key opens it, and a 66-byte buffer, the bare 32 bytes, and the hex text alone do not

#### Scenario: New database is ciphertext
- **WHEN** the store creates a database and writes a row
- **THEN** `PRAGMA cipher_version` reports a version beginning with `4.20.0`, `PRAGMA cipher_provider` is `commoncrypto`, `PRAGMA cipher_hmac_algorithm` is `HMAC_SHA256`, `PRAGMA secure_delete` is 1, `PRAGMA temp_store` is 2, `PRAGMA mmap_size` is 0, and the first 16 bytes of `halo.db` are not `SQLite format 3`

#### Scenario: Wrong key
- **WHEN** an existing database is opened with a different 32-byte key
- **THEN** the open fails, and the database file bytes are unchanged

#### Scenario: Plaintext file
- **WHEN** the database path exists and begins with `SQLite format 3`
- **THEN** the open fails and the file is not overwritten

#### Scenario: Existing database without a key
- **WHEN** `halo.db` exists and the keychain has no database key
- **THEN** the open fails with a recovery-required error and no new key is generated

### Requirement: Login-keychain keys
The database key and the audio key SHALL be stored in the login keychain. The item SHALL NOT be synchronizable and SHALL NOT use the data protection keychain. The query SHALL omit `kSecAttrAccessible`, because a file keychain does not store that attribute unless the item is synchronizable or the data protection keychain is on, and ThisDeviceOnly cannot be synchronizable. The stored bytes SHALL be an envelope sealed to the host UUID, so those bytes do not open with a different device id. Debug and Release SHALL use different keychain service names so one build cannot read the other's keys.

#### Scenario: Key attributes
- **WHEN** the store builds a key item query
- **THEN** the query omits `kSecAttrAccessible` and `kSecUseDataProtectionKeychain`, and is not synchronizable

#### Scenario: Device binding
- **WHEN** a key is sealed for one device id and opened with another device id
- **THEN** the open fails and the envelope does not contain the raw key

### Requirement: Recovery secret without a screen
On first creation the store SHALL generate a 128-bit recovery secret, wrap the database key and the audio key into `recovery.bin`, and retain the secret in the login keychain. The store SHALL be able to unlock an existing database from that secret after the keychain copies of the two keys are removed. A wrong secret SHALL fail and SHALL NOT replace the keys or the database. This change SHALL NOT display the secret and SHALL NOT present a recovery-key screen.

#### Scenario: Unlock after the key items are removed
- **WHEN** the database and `recovery.bin` exist, the keychain key items are removed, and the correct recovery secret is supplied
- **THEN** the store opens the same database and can read the rows written before the key items were removed

#### Scenario: Wrong recovery secret
- **WHEN** a recovery secret other than the one that sealed `recovery.bin` is supplied
- **THEN** the unlock fails, the keychain gains no new key, and the database file is unchanged

#### Scenario: No recovery screen
- **WHEN** Halo launches and creates a store
- **THEN** no window or sheet asks the user to save a recovery key

### Requirement: Schema v1 is append-only
The first migration SHALL create the dictation, meeting, note, and recording tables described in design.md, and an FTS5 table for dictation text, meeting title, and note title and body. A later change SHALL add a new migration identifier and SHALL leave the v1 migration text unchanged.

#### Scenario: Migrate twice
- **WHEN** a new store is opened and then opened again
- **THEN** the registered migration identifiers are exactly `v1` and the second open does not rewrite user rows

#### Scenario: v1 text is frozen
- **WHEN** the v1 migration text is compared with the SHA-256 recorded when it was added
- **THEN** the digest matches

### Requirement: Full-text search
A search SHALL return the rows whose indexed text matches the query. The query SHALL be passed as a bound parameter. A query FTS5 rejects SHALL fail as an invalid query and SHALL leave the database open.

#### Scenario: Search finds the row
- **WHEN** a dictation whose raw text contains a unique token is saved and that token is searched
- **THEN** the dictation's id is in the results

#### Scenario: Rejected query
- **WHEN** a search query is a single double quote
- **THEN** the search fails as an invalid query and a later valid search still runs

### Requirement: Secure delete of indexed text
Every FTS5 table SHALL have the `secure-delete` option set. The open SHALL set `PRAGMA secure_delete = ON` and SHALL read it back as 1. After a dictation delete is committed and a `TRUNCATE` checkpoint reports both frame counts as zero, the deleted token SHALL NOT be recoverable from any decrypted database page, including freelist pages.

#### Scenario: Decrypted pages are overwritten
- **WHEN** a dictation containing a unique token is saved, the token is visible in a decrypted page, `PRAGMA secure_delete` is 1, and the dictation is then deleted and checkpointed with both WAL frame counts at zero
- **THEN** the token is absent from every decrypted page of the database

### Requirement: Encrypted audio frames
Audio SHALL be stored as AES-256-GCM frames of 16 kHz mono Float32, one second per frame except a shorter final frame. Each recording SHALL have its own 256-bit file key, wrapped by the audio key and stored in the database. Plaintext audio SHALL NOT be written to disk. `Audio/` and `Staging/` SHALL use Class A protection and SHALL be excluded from backup. `halo.db` and `recovery.bin` SHALL NOT be excluded from backup.

#### Scenario: Round trip
- **WHEN** one second of samples is sealed and then read back
- **THEN** the samples match, and the audio file bytes do not contain those samples as raw Float32

#### Scenario: Backup and protection classes
- **WHEN** the store creates `Audio/` and `halo.db`
- **THEN** `Audio/` is excluded from backup and has Class A protection, and `halo.db` is not excluded from backup

### Requirement: Crypto-shredding
Deleting a recording SHALL commit the removal of its wrapped file key, checkpoint the WAL with `TRUNCATE` until both frame counts are zero, and only then unlink the audio file. The wrapped key bytes SHALL NOT remain on any decrypted page. A copy of the ciphertext taken before the delete SHALL NOT be decryptable from anything the store still holds.

#### Scenario: Deleted recording cannot be decrypted
- **WHEN** a recording is sealed, its ciphertext is copied aside, and the recording is deleted
- **THEN** the recording row is gone, the audio file is gone, the wrapped key bytes are absent from every decrypted page, and the copied ciphertext cannot be decrypted with the keys the store still has

### Requirement: Retention defaults
Dictation rows and their audio SHALL expire 30 days after creation. Meeting audio SHALL expire 30 days after creation, and the meeting row SHALL remain. Notes SHALL NOT expire by retention. Retention SHALL run when the store opens and SHALL be callable at a supplied instant for tests.

#### Scenario: Dictation expiry removes text and audio
- **WHEN** a dictation and its recording are 30 days old and retention runs at that instant
- **THEN** the dictation, its FTS entry, and its recording are gone

#### Scenario: Meeting audio expiry keeps the text
- **WHEN** a meeting and its recording are 30 days old and retention runs
- **THEN** the meeting row remains and the recording and audio file are gone

#### Scenario: A note is kept
- **WHEN** a note older than 30 days exists and retention runs
- **THEN** the note remains

### Requirement: Launch and the debug seed
The app SHALL open the store off the main actor. Opening SHALL log one line containing `store opened`, the cipher version, and the page-cache cap, and SHALL NOT log user text. In Debug builds, the adjacent launch arguments `-HaloSeedStore` and `YES` SHALL write one dictation whose text is `halo-seed-marker` and one silent second of audio. Release builds SHALL NOT contain that argument. The seed SHALL read process arguments, not `UserDefaults`.

#### Scenario: Seeded file has no plaintext marker
- **WHEN** a Debug app is launched with `-HaloSeedStore YES`
- **THEN** the store log reports `store opened` with cipher `4.20.0` and cache cap `262144`, and `halo-seed-marker` is absent from `halo.db`, its WAL and SHM files, and the audio file

#### Scenario: Release has no seed
- **WHEN** the Release app binary is searched for the seed argument
- **THEN** the string `HaloSeedStore` is absent
