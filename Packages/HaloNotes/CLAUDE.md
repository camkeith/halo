# HaloNotes

The Halo Markdown profile in pure Swift: parsing notes into plain `Sendable` values, link and tag extraction, templates and text-to-text edits. No AppKit, no SwiftUI and no store access. Built by `add-notes-editor`; this guide grows with that change. The repository guide is the root [CLAUDE.md](../../CLAUDE.md).

## Manifest

- `Package.swift`: swift-tools 6.2, platform macOS 26.0, product `HaloNotes`, targets `HaloNotes` and `HaloNotesTests`. Warnings are errors in both.
- Depends on `HaloCore`, swift-markdown 0.9.0 (exact, product `Markdown`) and swift-cmark 0.9.0 (exact, declared directly so the transitive pin is exact). SwiftPM prunes swift-markdown's plugin-only swift-docc-plugin and SymbolKit, so neither is in `Package.resolved`.
- `Tests/HaloNotesTests/Fixtures/` is a test resource (`.copy("Fixtures")`), so `Bundle.module` resolves under SwiftPM and xcodebuild.

## Public types that exist today

| Type | File | Role |
|---|---|---|
| `HaloNotes` | `Sources/HaloNotes/HaloNotes.swift` | `profileVersion` (1), the Halo Markdown profile version |

## Rules

- Confinement: only files under `Packages/HaloNotes/` (its sources and its own tests) import `Markdown`, and only this manifest names swift-markdown or swift-cmark (lint guard `notesConfinement`). Only `Halo.app` links HaloNotes, directly and through `HaloUI`; no XPC service imports it (smoke check `notesConfinement`). `HaloAppTests` imports it without linking it (`link: false`).
- Never log a title, body, link target, tag, property name or value, alias, attachment name or host. `HaloLog.notes` lines carry codes, counts and durations only (the guard rejects interpolations of `title`, `body`, `text`, `name`, `path`, `host` and `alias`).

## Build and test

- `swift test --package-path Packages/HaloNotes` runs the package suites without Xcode.
- `make test` runs every HaloNotes suite through the Halo scheme (`HaloNotes/HaloNotesTests`), as CI does.
