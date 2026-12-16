# Spec Delta: dev-signing

## Purpose

Defines how a developer Mac gets, uses and removes a stable local code-signing identity for Halo's Debug builds, so TCC grants survive rebuilds, how its secrets are handled, and how every other build stays ad hoc.

## ADDED Requirements

### Requirement: Local development identity setup
`make dev-signing` SHALL create, or reuse when present, a self-signed code-signing identity with the common name "Halo Local Development". The identity SHALL be kept in a dedicated keychain at `~/Library/Developer/HaloDevSigning/halo-dev.keychain-db`, or under `$HALO_DEV_SIGNING_DIR` when that variable is set. Setup SHALL need no Apple account, no admin rights and no GUI interaction.

#### Scenario: First run on a Mac without the identity
- **WHEN** `make dev-signing` runs and the keychain does not exist
- **THEN** it creates the folder and the keychain holding one code-signing identity named "Halo Local Development", and prints the identity's SHA-1

#### Scenario: Second run
- **WHEN** `make dev-signing` runs again
- **THEN** it creates nothing new and prints the same SHA-1

#### Scenario: Password file lost
- **WHEN** the keychain exists but its password file does not
- **THEN** `make dev-signing` exits non-zero and tells the developer to run `make dev-signing-remove` and then `make dev-signing`, adding that this creates a new certificate and resets Debug TCC grants once

### Requirement: Keychain search list and login keychain preserved
`make dev-signing` SHALL append the development keychain to the user keychain search list, keep every existing entry in its order, add the keychain at most once, and print the list before and after. It SHALL NOT modify the login keychain's contents, the default keychain or any trust settings.

#### Scenario: Append without losing entries
- **WHEN** `make dev-signing` runs
- **THEN** the search list afterwards is the list from before with the development keychain appended once at the end, and both lists are printed

#### Scenario: Read-back check fails
- **WHEN** the user search list read back after the update lacks an entry that was present before, or holds the keychain more than once
- **THEN** `make dev-signing` exits non-zero and says so; the same comparison, given a list with a dropped, duplicated or reordered entry through `Scripts/dev-signing.sh check-list`, exits 1

#### Scenario: Login and default keychains untouched
- **WHEN** `make dev-signing` has run
- **THEN** the default keychain and the code-signing identities and certificate count of the login keychain equal their values from before the run

### Requirement: Identity removal
`make dev-signing-remove` SHALL remove the development keychain from the user search list while keeping every other entry in its order, delete the keychain and its folder, print the search list before and after, and exit successfully when nothing is installed. It SHALL NOT run `tccutil` or change anything else.

#### Scenario: Remove an installed identity
- **WHEN** `make dev-signing-remove` runs after `make dev-signing`
- **THEN** the search list equals the list from before `make dev-signing`, and the keychain file and the folder no longer exist

#### Scenario: Nothing installed
- **WHEN** `make dev-signing-remove` runs and no development keychain exists
- **THEN** it prints `no Halo development identity installed` and exits 0

### Requirement: Debug builds use the identity when it is installed
For the Debug configuration, `make build` and `make test` SHALL unlock the development keychain and pass the identity's SHA-1 to xcodebuild as `CODE_SIGN_IDENTITY`, so the app, both services and all nested code carry the designated requirement `identifier "<bundle id>" and certificate leaf = H"<sha1>"`, with the Hardened Runtime. The make output SHALL name the signer as `signing: <sha1>` or `signing: ad hoc`.

#### Scenario: Rebuild after a source change keeps the requirement
- **WHEN** a Debug app built with the identity is rebuilt after a code change that alters `Halo.debug.dylib`
- **THEN** `codesign -d -r-` prints the same designated requirement for `Halo.app`, `HaloSpeech.xpc` and `HaloLLM.xpc` as before, the app's cdhash differs, and `codesign --verify -R="<first build's requirement>"` (the requirement text with no leading `=`) exits 0 on the second build

#### Scenario: Locked keychain after a restart
- **WHEN** the development keychain is locked and `make build` runs for Debug
- **THEN** the build unlocks it with the password file before signing and shows no prompt

### Requirement: A broken identity fails the build
When the development keychain exists but cannot be used (missing password file, failed unlock, keychain not in the search list, no identity in it), a Debug `make build` or `make test` SHALL fail before xcodebuild starts, with a message naming the problem and `make dev-signing`, and SHALL NOT fall back to ad hoc signing.

#### Scenario: Keychain missing from the search list
- **WHEN** the development keychain exists but is not in the user search list and `make build` runs for Debug
- **THEN** the build exits non-zero before xcodebuild starts, and the message tells the developer to run `make dev-signing`

#### Scenario: Password file missing through make
- **WHEN** `make build` or `make test` runs for Debug with `HALO_DEV_SIGNING_DIR` pointing at a folder that holds a keychain file but no password file
- **THEN** it exits non-zero, prints no `signing:` line, never starts xcodebuild, and the message names `make dev-signing`

### Requirement: Ad hoc fallback and Release isolation
When no development keychain exists (GitHub-hosted CI runners, any other Mac), `make build`, `make smoke` and `make test` SHALL work unchanged with ad hoc signing and without any flag. Release builds SHALL always be signed ad hoc until `add-release-pipeline` provides Developer ID, whether or not the identity is installed. No CI workflow SHALL run `make dev-signing`.

#### Scenario: CI runner
- **WHEN** CI runs `make build`, `make smoke` and `make test` on a runner without the development keychain
- **THEN** the make output says `signing: ad hoc` and every step passes

#### Scenario: Release on the dev Mac
- **WHEN** `make build CONFIG=Release` runs on a Mac where `make dev-signing` has run
- **THEN** the make output says `signing: ad hoc` and `codesign -dv` reports `Signature=adhoc` for the app and both services

#### Scenario: Grants would be lost without the identity
- **WHEN** the Debug app is rebuilt ad hoc (`HALO_DEV_SIGNING_DIR` set to a missing folder) after a signed build
- **THEN** `codesign --verify -R="<signed build's requirement>"` on the ad hoc build exits 3 with `failed to satisfy specified code requirement`, not with a requirement syntax error

### Requirement: Development identity secrets stay local
The keychain password SHALL be random, kept only in a mode 0600 file inside the mode 0700 identity folder outside the repository, and never printed or logged. The private key and the pkcs12 export SHALL exist only in a temporary folder of mode 0700 that is deleted when setup ends, whether it succeeds or fails. None of them SHALL be written inside the repository or `build/`.

#### Scenario: File modes
- **WHEN** `make dev-signing` has created the identity
- **THEN** the identity folder has mode 0700 and the password file has mode 0600

#### Scenario: Repository after setup
- **WHEN** `make dev-signing` has run and `git status --short` and `git grep` are run for the password's value
- **THEN** no new file appears in `git status` and the value is found nowhere in the repository
