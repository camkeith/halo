# Spec Delta: build-system

## Purpose

Defines the reproducible way Halo is generated, built, signed, tested, linted and checked, on the dev machine and in CI, including the toolchain and dependency pins and the module boundaries every later change must keep.

## MODIFIED Requirements

### Requirement: Make is the command interface
Every developer and CI action SHALL be a `make` target: `bootstrap`, `generate`, `resolve`, `build`, `test`, `test-core`, `lint`, `format`, `design`, `docs-check`, `smoke`, `run`, `clean`, `dev-signing` and `dev-signing-remove`. CI SHALL invoke `make` targets rather than raw build commands, so a flag changes in one place.

#### Scenario: Every target exists
- **WHEN** `make -n <target>` is run for each target listed above
- **THEN** each exits zero

#### Scenario: CI uses make
- **WHEN** the CI workflow files are read
- **THEN** every build, test, lint and check step runs a `make` target

### Requirement: Signing posture
The app and both services SHALL be signed with the Hardened Runtime enabled and the App Sandbox off. Debug builds SHALL be signed with the local development identity when one is installed (capability `dev-signing`) and ad hoc otherwise. Release builds SHALL be signed ad hoc until `add-release-pipeline` introduces Developer ID signing. Release entitlements SHALL NOT disable library validation. Nested code SHALL be signed by Xcode, never with `codesign --deep`.

#### Scenario: Runtime flag on all three bundles
- **WHEN** `codesign -d --verbose=2` is run on `Halo.app`, `HaloSpeech.xpc` and `HaloLLM.xpc` after `make build`
- **THEN** each reports the `runtime` flag and `codesign --verify --strict --deep Halo.app` succeeds

#### Scenario: Release entitlements stay strict
- **WHEN** the Release entitlements file contains `com.apple.security.cs.disable-library-validation`
- **THEN** `make lint` exits non-zero and names that file

#### Scenario: Debug signer follows the installed identity
- **WHEN** `make build` runs for Debug on a Mac with the development identity, and again on a Mac without it
- **THEN** the first build's bundles carry `certificate leaf = H"<sha1>"` in their designated requirements and the second build's bundles report `Signature=adhoc`

## ADDED Requirements

### Requirement: Separate Debug bundle identifiers
Debug builds SHALL use the bundle ids `io.github.camkeith.halo.dev` (app), `io.github.camkeith.halo.dev.speech`, `io.github.camkeith.halo.dev.llm` and `io.github.camkeith.halo.dev.tests`, whether or not a development identity is installed. Release builds SHALL keep `io.github.camkeith.halo`, `io.github.camkeith.halo.speech` and `io.github.camkeith.halo.llm`, which are permanent.

#### Scenario: Debug product ids
- **WHEN** `make build` finishes
- **THEN** the `CFBundleIdentifier` values of `Halo.app`, `HaloSpeech.xpc` and `HaloLLM.xpc` are `io.github.camkeith.halo.dev`, `io.github.camkeith.halo.dev.speech` and `io.github.camkeith.halo.dev.llm`

### Requirement: Debug-only library-validation exception
The Debug app SHALL keep the entitlement `com.apple.security.cs.disable-library-validation`. Debug builds signed with the self-signed development identity have no Team ID, and without that entitlement dyld rejects `Halo.debug.dylib` and the frameworks copied into the test host. The services SHALL have no entitlements file as long as they load no non-system library.

#### Scenario: Signed Debug app runs and hosts tests
- **WHEN** the Debug app signed with the development identity is launched and `make test` runs
- **THEN** the app loads `Halo.debug.dylib`, both services answer their pings, and the hosted `HaloAppTests` pass

#### Scenario: Exception removed
- **WHEN** a Debug build with the development identity is signed with `App/Halo.entitlements` instead
- **THEN** launching its executable fails in dyld with "different Team IDs"

### Requirement: Smoke check verifies one signer
`make smoke` SHALL pass the build configuration to the smoke check. The check SHALL expect the bundle ids of that configuration, and SHALL fail unless the app and both services have the same signer: all ad hoc, or all signed with the same certificate leaf, each with the designated requirement `identifier "<its bundle id>" and certificate leaf = H"<sha1>"`. In Release, all three SHALL be ad hoc until `add-release-pipeline` introduces Developer ID signing.

#### Scenario: Mixed signers
- **WHEN** a copy of a Debug app signed with the development identity has `HaloLLM.xpc` re-signed ad hoc and the smoke check runs on the copy
- **THEN** it prints `FAIL 13 signing-identity` naming the differing bundle and exits non-zero

#### Scenario: Release smoke
- **WHEN** `make build CONFIG=Release` and `make smoke CONFIG=Release` run
- **THEN** check 2 accepts the Release ids and check 13 passes only because all three bundles are ad hoc
