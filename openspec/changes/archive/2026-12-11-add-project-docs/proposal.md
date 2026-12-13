# Change: add-project-docs

## Why

The scaffold (`add-app-scaffold`) landed without root docs by design: its tasks section 12 hands README.md, CLAUDE.md and the per-package CLAUDE.md files to a separate change, and the synthesis (docs/research/00-synthesis.md, section 10, change 1) names that change `add-project-docs`. The owner's standing rule is that README.md and CLAUDE.md are always current. Without them, contributors and agents have no entry point, and `make docs-check` can only warn.

## What Changes

- Add `README.md`: what Halo is, what exists today versus what is planned, privacy model, system requirements, build from source, project documents and research index.
- Add `CLAUDE.md`: decided architecture, repository layout, build and check commands, git flow, OpenSpec workflow, conventions, a Design System section and the documentation rule.
- Add `Packages/HaloCore/CLAUDE.md`, `Packages/HaloUI/CLAUDE.md` and `Packages/HaloML/CLAUDE.md`.
- DESIGN.md: record the main window size tokens (720 x 480 minimum, 1050 x 680 ideal) that the scaffold added to `Design/System/tokens.json`, and correct two stale status lines (CI exists; brand assets are on `develop`).
- docs/research/00-synthesis.md: fix two cross references (insertion order is section 2.8, not 2.11).
- **BREAKING (dev workflow only):** `make docs-check` fails, instead of warning, when `README.md` or `CLAUDE.md` is missing.

## Impact

- Affected specs: `build-system` (Documentation guard, modified), `project-docs` (new).
- Affected files: README.md, CLAUDE.md, Packages/*/CLAUDE.md, DESIGN.md, Scripts/docs-check.sh, docs/research/00-synthesis.md.
- No code or build output changes.
