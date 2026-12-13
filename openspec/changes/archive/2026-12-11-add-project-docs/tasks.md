# Tasks: add-project-docs

## 1. Documents

- [x] 1.1 Add README.md, CLAUDE.md and Packages/{HaloCore,HaloUI,HaloML}/CLAUDE.md. Verify: `make docs-check` prints `ok docs-check`.
- [x] 1.2 DESIGN.md window size tokens and status line fixes. Verify: the values match `Design/System/tokens.json` layout.mainWindowWidth and layout.mainWindowHeight.
- [x] 1.3 Fix the synthesis cross references. Verify: `grep -c 'section 2.11)' docs/research/00-synthesis.md` prints 0 for the insertion rows.

## 2. Guard

- [x] 2.1 Make `Scripts/docs-check.sh` fail on a missing README.md or CLAUDE.md. Verify: running it against an empty temp root with only `.xcode-version` prints two FAIL lines and exits 1; `make docs-check` on the repo exits 0.

## 3. Checks

- [x] 3.1 Verify: `make lint`, `make docs-check` and `openspec validate add-project-docs --strict` pass; no em dash in any changed file.
