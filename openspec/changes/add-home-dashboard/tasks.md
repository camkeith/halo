# Tasks: add-home-dashboard (slice 1)

A task is ticked when its code is written and its verify step has run.

- [x] 1.1 Overview view mode, chord ⌥⌘0, Home's default; ⌥⌘6 reserved for Insights. Verify: `ViewModeTests`, `LibraryShortcutsTests`, `CommandOverlayTests`.
- [x] 1.2 `HomeFigures` and `HomeOverviewState`. Verify: `HomeOverviewStateTests`.
- [x] 1.3 `HomeOverviewView` and the window state (subtitle, no selectable rows, search as a timeline, root under a pushed item, the empty library's copy and action). Verify: `LibraryWindowStateTests`, `HomeOverviewViewTests`.
- [x] 1.4 One list of problems (`attentionItems`) pushed to Home. Verify: `AttentionTests`.
- [x] 1.5 Live owner view, due items, calendar visibility and line, the jump into Calendar, scroll offset. Verify: `HomeOverviewRootTests`, `HomeOverviewModelTests`, `CalendarHeaderTests`.
- [x] 1.6 One-time reset to Overview. Verify: `HomeOverviewIntroductionTests`, `HomeCalendarModeMigrationTests`.
- [x] 1.7 Seam for organize work and always-on. Verify: `HomeOverviewStateTests`.
- [ ] 1.8 Snapshot entries `home-overview-*`. Verify: `make snapshots ONLY=home-overview,library-`; review every PNG in light and dark.
- [x] 1.9 Privacy Policy, Terms and the Calendar settings footer name the Overview. Verify: `make lint`.
- [x] 1.10 VoiceOver tests for the parts and rows. Verify: `HomeOverviewViewTests` covers order, labels, headings and pressing each control through the accessibility tree; `HomeOverviewRootTests` covers tick, Undo and no calendar prompt. Tab with Space or Return depends on the system Keyboard navigation setting and is part of 1.12.
- [x] 1.11 Synthetic load: the state of 10,000 items under 10 ms at p95. Verify: `HALO_PERF_TESTS=1 swift test --package-path Packages/HaloUI --filter HomeOverviewPerformanceTests`: p95 7.9 ms on the development Mac on 2026-12-22, with other builds running.
- [ ] 1.12 A person checks in the real app: land on Overview; switch modes; see a live meeting in Now; Tab to each control and press it with Space; tick a due item and undo; open an item and go Back; with calendar access not allowed, nothing asks.
- [x] 1.13 First audit: Due after a launch where Home is drawn before meetings open; a microphone macOS never asked about (row, H1 toast, hotkey notice B1); Hide Until Tomorrow over a quit; the way to the whole Timeline; "due" in the due row; the website's Home line. Verify: `HomeOverviewRootTests`, `HomeOverviewModelTests`, `AttentionTests`, `NoticeCenterTests`, `HomeOverviewViewTests`, `make site-check`. The question macOS shows after Allow Microphone is part of 1.12, on a Mac where Halo was never asked about.
