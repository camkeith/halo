# Hand-off notes: add-app-scaffold

For the lead's PR description. Task numbers refer to `tasks.md`. A check is "open" when its task is still unticked.

## Scenario-to-check map (task 11.2)

Every line printed by `grep -h '^#### Scenario:' openspec/changes/add-app-scaffold/specs/*/spec.md` (67 since the code review added "ML package outside HaloML").

### app-shell

| Scenario | Check | Status |
|---|---|---|
| Launch shows a regular app | 8.1 (a) app menu items; 13.1 Dock and Command-Tab icon | partial: icon open (13.1) |
| Closing the window keeps Halo running | 8.3 (a) | covered |
| Reopen from the Dock | 8.3 (b) | covered |
| Quit | 8.1 (a) Quit Halo item; 8.3 (d) Command-Q | covered |
| Edit menu commands | 8.1 (b) | covered |
| Toggle the sidebar from the View menu | 8.1 (c), through Accessibility | covered (manual, no automated test) |
| Full screen from the View menu | 8.1 (c) | covered (manual) |
| Item is visible and adapts to the menu bar | 8.2 item and menu; 13.3 template tint | partial: tint open (13.3) |
| Open Halo from the menu bar | 8.3 (c); 13.5 real-click activation | partial: activation open (13.5) |
| Quit from the menu bar | 8.3 (e) | covered |
| Sidebar width limits | 8.1 (g) | covered (manual) |
| Window frame is remembered | 8.3 (d) | covered |
| Nothing to show | 8.1 (e), (f); 13.2 faces and ground | partial: visual check open (13.2) |
| Switch to dark while running | 13.4 | uncovered: human check open |
| A service cannot be reached | 8.5 | covered (manual) |
| Clean launch on a fresh user account | 8.4 (c), (d), (e) on the dev account | partial: never run on a fresh account |
| Filter all Halo logs | 8.4 (a) | covered |
| Metadata is readable outside a debugger | 8.4 (a), no `<private>` in ping lines | covered |

### build-system

| Scenario | Check | Status |
|---|---|---|
| Every target exists | 9.6 | covered |
| CI uses make | 10.1, 10.2 | covered |
| Wrong Xcode selected | 1.4 | covered |
| Explicit override | `make bootstrap XCODE_VERSION=26.0.1` (every bootstrap run); canary `XCODE_VERSION=27.2` (10.2) | partial: a differing override only runs in the canary, not yet run |
| Fresh clone | 11.1 | uncovered: 11.1 open (lead-gated) |
| Tampered tool download | 1.3 (c) | covered |
| Tampered cached archive | 1.3 (b) | covered |
| Resolved file out of date | 5.6 | covered |
| Build the app | 5.3 | covered |
| A warning fails the build | 2.1 warnings probe; 5.5 | covered |
| Forbidden import in HaloCore | 9.2 | covered |
| Package dependency in HaloCore | 9.2 | covered |
| ML package outside HaloML | 9.2 (ML confinement probes) | covered |
| Core tests on a clean checkout | 2.6 | covered |
| Run the suite | 7.1 | covered |
| Runtime flag on all three bundles | 6.1 (smoke checks 5 and 6) | covered |
| Release entitlements stay strict | 9.4 | covered |
| Smoke check passes on a correct build | 6.1 | covered |
| Smoke check catches a missing service | 6.1 | covered |
| Smoke check catches an embedded framework | 6.1 | covered |
| Unformatted source | 9.1 | covered |
| Stale make target in docs | 9.5 | covered |
| Docs not written yet | 9.5 | covered |
| Pull request | 11.5 | uncovered: 11.5 open (lead-gated) |
| Pull request workflows stay on hosted runners | 10.1, 10.2 (`self-hosted` count 0) | covered |

### design-system

| Scenario | Check | Status |
|---|---|---|
| Regenerate after a token change | 3.2 | covered |
| Drift fails lint | 3.2 (e); 9.4 | covered |
| Literal color fails lint | 9.3 (single-line, two-line, other initializers, underscored hex, resolver canary) | covered |
| Literal color in a test | 9.3 test exemption | covered |
| Ground in light and dark | 3.3 (`ColorTokenTests`), run again in 7.1 | covered |
| High-contrast value | 3.3 | covered |
| Token without high-contrast values | 3.3 | covered |
| Bundled face style | 3.4 (`HaloFontsTests`) | covered |
| System face style | 3.4 | covered |
| Accent color asset | 5.4 | covered |
| Fonts available after launch | 3.4; 6.1 (smoke check 8); 13.2 faces on screen | covered (on-screen faces open in 13.2) |
| Licenses ship with the fonts | 3.1; 6.1 (smoke check 8) | covered |
| App icon source | 5.4; 6.1 (smoke check 9) | covered |
| Menu bar image source | 6.1 (smoke check 10) | covered |
| Off-palette brand color | 9.4 | covered |

### xpc-services

| Scenario | Check | Status |
|---|---|---|
| Built bundle layout | 5.3; 6.1 (smoke checks 1 and 2) | covered |
| Reply comes from another process | 7.1 (`HaloAppTests`); 8.4 (b) | covered |
| Service starts on demand | 8.4 (b) | covered |
| Ping the speech service | 7.1 (`HaloAppTests`); 8.4 (a) | covered |
| Ping the LLM service | 7.1 (`HaloAppTests`); 8.4 (a) | covered |
| Connection rejected | 2.4 (`rejectedConnectionThrowsConnectionFailed`) | covered |
| Connection lost mid-request | 2.4 (`serverInvalidationInterruptsAndThrowsInsteadOfHanging` for interruption, `missingServiceInvalidatesAndDropsTheConnection` for client-side invalidation) | covered |
| Metal library location | 5.3; 6.1 (smoke check 7) | covered |
| FluidAudio location | 6.1 (smoke check 12); 9.2 (ML confinement lint) | covered |

## Uncovered or partly covered scenarios (for the PR description)

- Switch to dark while running: human check 13.4, open.
- Fresh clone: 11.1, open (lead-gated).
- Pull request: 11.5, open (lead-gated, after the PR exists).
- Clean launch on a fresh user account: checked on the dev account only (8.4); no fresh-account run.
- Explicit override: a differing `XCODE_VERSION` override runs only in the Xcode 27 canary, which has not run yet.
- Launch shows a regular app, Item is visible and adapts to the menu bar, Open Halo from the menu bar, Nothing to show: the scripted parts pass; the visual or real-click parts wait on human checks 13.1, 13.3, 13.5 and 13.2.
- Toggle the sidebar, Full screen, Sidebar width limits and A service cannot be reached are covered only by the manual Accessibility checks in 8.1 and 8.5, not by an automated test.
