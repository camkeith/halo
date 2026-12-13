# Spec Delta: build-system

## MODIFIED Requirements

### Requirement: Documentation guard
`make docs-check` SHALL fail when `README.md` or `CLAUDE.md` is missing, when `README.md`, `CLAUDE.md` or a `Packages/*/CLAUDE.md` mentions a `make` target that does not exist, when `CLAUDE.md` omits a package under `Packages/` or a package lacks its own `CLAUDE.md`, or when `README.md` omits the Xcode version in `.xcode-version`.

#### Scenario: Stale make target in docs
- **WHEN** `README.md` mentions `make test-unit` and the Makefile has no such target
- **THEN** `make docs-check` exits non-zero and names `test-unit`

#### Scenario: Root docs missing
- **WHEN** neither `README.md` nor `CLAUDE.md` exists
- **THEN** `make docs-check` prints a failure for each and exits non-zero
