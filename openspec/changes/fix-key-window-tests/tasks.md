# Tasks: fix-key-window-tests

## 1. Xcode 27 canary

- [x] 1.1 Isolate `FullScreenReads` to the main actor and check every other test class in `AppTests` that has async methods. Verify: the list in design.md D4; the app test target builds with Xcode 26.0.1.
- [ ] 1.2 Run the Xcode 27 canary on the branch. Verify: `gh workflow run xcode-27-canary.yml --ref fix/ci-canary-and-key-window`; the app test target compiles with Xcode 27.2.

## 2. Key window

- [x] 2.1 Find why windows never become key on the runner. Verify: the table in design.md.
- [ ] 2.2 Add `TestHostFocus` as the test bundle's principal class. Verify: `TestHostFocusTests` pass while another app is frontmost, and fail without the principal class.
- [x] 2.3 Run every `HaloAppTests` suite on a Mac in use. Verify: no failure and no off-Space known issue.
- [ ] 2.4 Run the Date Picker and Calendar suites from pull request #52 with this change on a Mac in use. Verify: no key-window failure.

## 3. Finish

- [ ] 3.1 Update README.md and CLAUDE.md. Verify: `make docs-check`.
- [ ] 3.2 Verify: `make lint`, `openspec validate fix-key-window-tests --strict`.
- [ ] 3.3 Pull request check on the self-hosted runner, and the same commit on a hosted Mac. Verify: both green.
