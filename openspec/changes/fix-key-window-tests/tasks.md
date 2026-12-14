# Tasks: fix-key-window-tests

## 1. Xcode 27 canary

- [x] 1.1 Isolate `FullScreenReads` to the main actor and check every other test class in `AppTests` that has async methods. Verify: the list in design.md D4; the app test target builds with Xcode 26.0.1.
- [x] 1.2 Run the Xcode 27 canary on the branch. Verify: run 49354630112 compiles the app test target with Xcode 27.2.
- [x] 1.3 Fix the failures the compile error hid: `TimelineRailWindowTests` on macOS 27 and `AsrCleanupReportTests` (D5, D6). Verify: the canary passes on the branch (run 49381568388).

## 2. Key window

- [x] 2.1 Find why windows never become key on the runner. Verify: the table in design.md.
- [x] 2.2 Add `TestHostFocus` as the test bundle's principal class. Verify: `TestHostFocusTests` pass while another app is frontmost, and fail without the principal class.
- [x] 2.3 Run every `HaloAppTests` suite on a Mac in use. Verify: no failure and no off-Space known issue.
- [x] 2.4 Run the Date Picker and Calendar suites from pull request #52 with this change on a Mac in use. Verify: no key-window failure. Of the 496 tests, the only ones that still missed the key window were `CalendarSidebarTests`, which wait for `NSWorkspace.frontmostApplication` to be Halo; without that wait they pass. The other failures had a key window and are reported on #52.
- [x] 2.5 Remove the frontmost-app wait from the opt-in `SettingsWindowTests.mountedModelsChecklistTracksOffline`. Verify: it passes with `TEST_RUNNER_HALO_SKIP_CAPTURE_TESTS=0` while another app is frontmost.

## 3. Finish

- [x] 3.1 Update README.md and CLAUDE.md. Verify: `make docs-check`.
- [x] 3.2 Verify: `make lint`, `openspec validate fix-key-window-tests --strict`.
- [x] 3.3 Pull request check on the self-hosted runner, and the same commit on a hosted Mac. Verify: both green (3e5f3355: runs 49361096108 and 49365804255; da6bff11, after the timeline fix: run 49381572441).
