# Design: add-project-docs

## Context

The research synthesis drafted README.md and CLAUDE.md. Before this change, an independent workflow (halo-docs-and-notch-finish, 2026-12-02) checked every repo fact in them against the Makefile, Scripts/, project.yml, .xcode-version, CI workflows and package manifests, and three read-only reviewers (README facts, CLAUDE.md facts, cross-document consistency) reported findings that a fixer applied or rejected with reasons.

## Decisions

- D1. Docs describe only what exists as available; everything else is labelled planned, and moves to available only in the change that ships it.
- D2. The synthesis is the source of truth for decisions; when CLAUDE.md and the synthesis disagree, the synthesis wins and CLAUDE.md is fixed in the same change.
- D3. The docs guard becomes strict in this change, not in the scaffold, because the scaffold spec deliberately allowed missing root docs until they were written (build-system "Documentation guard").
- D4. Per-package CLAUDE.md files list only public types that exist, by file, plus dependency rules enforced by `make lint` and the smoke checks.

## Risks

- Docs drift as features land. Mitigation: the documentation rule in CLAUDE.md and `make docs-check` in CI.
