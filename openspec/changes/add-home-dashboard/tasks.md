# Tasks: add-home-dashboard (slice 1)

App tests run only on CI (`make test`); a task is ticked when its code is written and what can run locally has run.

- [x] 1.1 Overview view mode, chord ⌥⌘0, Home's default. Verify: `ViewModeTests`, shortcut tests in `HaloUI`.
- [x] 1.2 `HomeFigures` and `HomeOverviewState`. Verify: `HomeOverviewStateTests`.
- [x] 1.3 `HomeOverviewView` and the window state (subtitle, no selectable rows, search as a timeline, root under a pushed item). Verify: `LibraryWindowStateTests`.
- [ ] 1.4 One list of problems (`attentionItems`) pushed to Home. Verify: `AttentionTests` on CI.
- [ ] 1.5 Live owner view, due items, calendar visibility, scroll offset. Verify: App tests on CI.
- [ ] 1.6 One-time reset to Overview. Verify: `HomeOverviewIntroductionTests` on CI.
- [x] 1.7 Seam for organize work and always-on. Verify: `HomeOverviewStateTests`.
- [ ] 1.8 Snapshot entries `home-overview-*`. Verify: `make snapshots ONLY=home-overview,library-`; review every PNG in light and dark.
- [x] 1.9 Privacy Policy and Calendar settings footer name the Overview. Verify: `make lint`.
- [ ] 1.10 VoiceOver and keyboard tests for the parts and rows (order, labels, headings, Tab with Space or Return). Verify: `HomeOverviewViewTests` covers order, labels, headings and pressing each control through the accessibility tree; `HomeOverviewRootTests` (CI) covers tick, Undo and no calendar prompt. Tab with Space or Return depends on the system Keyboard navigation setting and is part of 1.11.
- [ ] 1.11 A person checks in the real app: land on Overview; switch modes; see a live meeting in Now; Tab to each control and press it with Space; tick a due item and undo; open an item and go Back; with calendar access not allowed, nothing asks.
