# Spec Delta: project-docs

## Purpose

Defines the documents every contributor and agent starts from, and how they stay truthful.

## ADDED Requirements

### Requirement: Root documents describe the real repository
The repository SHALL have `README.md` and `CLAUDE.md` at its root. Every statement that a feature, command, file or package exists SHALL be true of the repository at that commit; features that do not exist yet SHALL be labelled planned.

#### Scenario: Planned feature
- **WHEN** a feature from the synthesis has not shipped
- **THEN** README.md and CLAUDE.md describe it only as planned

### Requirement: Package guides
Each package under `Packages/` SHALL have a `CLAUDE.md` that states its purpose, its public types that exist today, the dependency rules that apply to it and how to build and test it.

#### Scenario: New package
- **WHEN** a change adds a package under `Packages/`
- **THEN** the same change adds that package's `CLAUDE.md` and names the package in the root `CLAUDE.md`

### Requirement: Docs change with features
Every change that merges a feature SHALL update README.md and CLAUDE.md (and the affected package guides) in the same pull request.

#### Scenario: Feature ships
- **WHEN** a change moves a feature from planned to available
- **THEN** its pull request edits README.md and CLAUDE.md to say so
