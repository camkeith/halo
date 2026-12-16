# Spec Delta: build-system

## Purpose

Defines the reproducible way Halo is generated, built, signed, tested, linted and checked, on the dev machine and in CI, including the toolchain and dependency pins and the module boundaries every later change must keep.

## ADDED Requirements

### Requirement: Static SQLCipher in the app
SQLCipher SHALL be compiled from the pinned 4.20.0 sources and linked statically into `Halo.app`. The app and both XPC services SHALL NOT link `libsqlite3` or embed `SQLCipher.framework`. `sqlite3_open_v2` SHALL be a defined symbol in the app binary and SHALL NOT be a defined symbol in either service. No package manifest SHALL depend on `SQLCipher.swift`.

#### Scenario: App binary defines the SQLCipher symbols
- **WHEN** `make smoke` inspects a Debug or Release build
- **THEN** check 15 passes: the app binary defines `_sqlite3_open_v2` as a non-undefined symbol, and `otool -L` of the app and both services lists neither `libsqlite3` nor `SQLCipher.framework`

#### Scenario: No dynamic SQLCipher framework
- **WHEN** the built `Halo.app` bundle is searched for frameworks
- **THEN** no `SQLCipher.framework` is present

### Requirement: Store package confinement
`make lint` SHALL fail when a package manifest other than the `HaloData` manifest and its vendored GRDB fork names GRDB or SQLCipher, when a Swift file outside `Packages/HaloData` imports GRDB, when a Swift file under `Services/` imports `HaloData` or GRDB, or when a source file links the system SQLite library (`link "sqlite3"` or `-lsqlite3`). Each failure SHALL name the file and line. The store sources SHALL NOT call `usePassphrase`.

#### Scenario: Service imports the store
- **WHEN** a Swift file under `Services/` contains `import HaloData`
- **THEN** `make lint` exits non-zero and prints `FAIL storeConfinement` with that file

#### Scenario: System SQLite link
- **WHEN** a module map under `Packages/` contains `link "sqlite3"`
- **THEN** `make lint` exits non-zero and prints `FAIL storeConfinement` with that file

#### Scenario: Clean tree
- **WHEN** only `Halo.app` links `HaloData` and the vendored fork links the static SQLCipher target
- **THEN** the guard prints `ok storeConfinement`

### Requirement: Store tests stay offline
`make test` and CI SHALL exercise the store without network access and without the login keychain, the real Application Support root, or a permission prompt. Tests SHALL pass an explicit temporary root and an in-memory key store.

#### Scenario: Default test run
- **WHEN** `make test` runs
- **THEN** the store suites pass without opening a network connection and without creating `HaloData.noindex` under the user Application Support directory
