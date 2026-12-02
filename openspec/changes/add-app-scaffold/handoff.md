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
| Fresh clone | 11.1 | covered |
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
- Pull request: 11.5, open (lead-gated, after the PR exists).
- Clean launch on a fresh user account: checked on the dev account only (8.4); no fresh-account run.
- Explicit override: a differing `XCODE_VERSION` override runs only in the Xcode 27 canary, which has not run yet.
- Launch shows a regular app, Item is visible and adapts to the menu bar, Open Halo from the menu bar, Nothing to show: the scripted parts pass; the visual or real-click parts wait on human checks 13.1, 13.3, 13.5 and 13.2.
- Toggle the sidebar, Full screen, Sidebar width limits and A service cannot be reached are covered only by the manual Accessibility checks in 8.1 and 8.5, not by an automated test.

## Manual check results (task 8.6)

Source: the section 8 agent runs recorded in the workflow journals (commit 43b9775 and the follow-up run for commit 7dc3608). All of section 8 was read through Accessibility (System Events), unified logs, pgrep, lsof and lldb; the session could not capture the screen, so nothing was judged by eye. Items marked pass are therefore pass as far as those readings go; what needs eyes moved to section 13.

### 8.1 to 8.5

- [x] 8.1 (a) pass: app menu has About Halo, Hide Halo (Cmd-H), Hide Others (Opt-Cmd-H), Show All and Quit Halo.
- [x] 8.1 (b) pass: Undo, Redo, Cut, Copy, Paste and Select All each once, with Cmd-Z, Shift-Cmd-Z, Cmd-X, Cmd-C, Cmd-V and Cmd-A.
- [x] 8.1 (c) pass: View sidebar item hides and restores the sidebar, so R14 was not needed (earlier enabled=false readings came from the window not being key); exactly one Enter Full Screen item, window went to the screen origin at 1728 pt wide and the item became Exit Full Screen. Its shortcut is Globe-F (AppKit on macOS 26), not Control-Command-F.
- [x] 8.1 (d) pass: Window menu has Close, Minimize and Zoom and lists "Home".
- [x] 8.1 (e) pass: first launch 1050 x 680 pt (System Events and lldb) after deleting the saved frame; Home row selected; title "Home"; sidebar toggle in the toolbar; traffic lights inside the sidebar frame.
- [x] 8.1 (f) pass: headline and sentence start 20 pt right of the splitter and 20 pt below the 52 pt toolbar (the type faces were read through Accessibility; the visual check is 13.2).
- [x] 8.1 (g) pass: sidebar clamps to 200 and 280 pt via the splitter AXValue; below about 190 pt it collapses (standard split-view behavior).
- [x] 8.2 pass: `menu bar item 1 of menu bar 2` exists with description "Halo"; menu has Open Halo and Quit Halo (the template tint is 13.3).
- [x] 8.3 (a) pass: after closing the window a Halo pid remains and the menu bar item is present.
- [x] 8.3 (b) pass: AXPress on the Dock item reopens the window in front.
- [x] 8.3 (c) pass: Open Halo from the menu bar item shows the window. Whether a real click makes Halo the active app is not proven by scripted clicks (see 13.5).
- [x] 8.3 (d) pass: frame restored exactly after move, resize, Command-Q and relaunch.
- [x] 8.3 (e) pass: Quit Halo from the menu bar item leaves no Halo, HaloSpeech or HaloLLM process.
- [x] 8.4 (a) pass: log shows start notices in `speech` and `llm` and two `ping ok` lines (speech rtt_ms=15.52, llm rtt_ms=39.21, version=0.1.0, build=1), no `<private>`.
- [x] 8.4 (b) pass: Halo, HaloSpeech and HaloLLM run as three distinct pids.
- [x] 8.4 (c) pass: lsof prints nothing for all three.
- [x] 8.4 (d) pass: no permission prompt (tccd logged none).
- [x] 8.4 (e) pass: Application Support and Hugging Face cache listings identical before and after (empty diff).
- [x] 8.5 pass: with HaloLLM.xpc removed from a re-signed copy, the window and menu bar item appear, the log has the error "ping failed service=llm", and Halo still ran after 30 s; copy quit and deleted.

Counts: 8.1 to 8.5 have 19 entries (a to g of 8.1, 8.2, a to e of 8.3, a to e of 8.4, 8.5): 19 pass, 0 fail, 0 no recorded result.

### 13.1 to 13.5 (human checks at the Mac)

- [ ] 13.1 Dock and Command-Tab icon: pending: owner check at the Mac (an agent proxy rendered the running app's icon to PNG and saw the Halo icon, not the generic one; nobody saw it on screen).
- [ ] 13.2 Glass, toolbar ground and type: pending: owner check at the Mac (Accessibility shows the detail spanning the full window height under the toolbar, headline Archivo SemiBold 24 pt, sentence system Regular 13 pt; glass and the absence of a title-bar band were not seen).
- [ ] 13.3 Menu bar template tint: pending: owner check at the Mac (the glyph is monochrome with isTemplate set; the tint was not seen).
- [ ] 13.4 Live appearance colors: pending: owner check at the Mac (not run; colors are dynamic NSColor providers with 0xe9edeb and 0x101412 and the ink pair).
- [ ] 13.5 Activation on a real status item click: pending: owner check at the Mac. Scripted and synthetic clicks left Finder frontmost after Open Halo, and only the deprecated `activate(ignoringOtherApps:)` activated in a prototype; design.md D4 explains why Halo uses `NSApp.activate()`. If a real click fails to activate, the lead must choose between accepting it, a narrowly isolated deprecated call, or changing the spec scenario.

### Known deviations

- D4: the sidebar fill is system-drawn (stock glass) instead of DESIGN.md's sunken-under-glass treatment; left to the first sidebar change.
- D4: the empty-state action is omitted.
- R17 (fixed, not a deviation): first launch was 268 x 152 pt before the window-size tokens (`layout.mainWindowWidth` and `layout.mainWindowHeight`); DESIGN.md prose does not yet list those sizes, for the design-system owner.
- Enter Full Screen carries Globe-F rather than Control-Command-F (AppKit on macOS 26), and AppKit adds Show Tab Bar and Show All Tabs to the View menu (recorded in D4).
- R13 to R16 fallbacks: none taken. FluidAudio still declares `traits: []` (R13), the sidebar toggle worked through `toggleSidebar:` (R14), `HaloAppTests` keeps `link: false` and no `DISABLE_DIAMOND_PROBLEM_DIAGNOSTIC` setting exists (R15), and design.md R16 carries no note that Xcode ignored `treatAllWarnings` (5.5 probes passed per the recorded task state).
