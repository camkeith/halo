# Tasks

## 1. Behavior

- [x] 1.1 Remove the registration at the end of onboarding; add the Complete checkbox (D2). Verify: `LoginItemTests`, `OnboardingModelTests.openAtLoginIsTheUsersChoice`.
- [x] 1.2 Start without a window on a login launch (D3). Verify: `LoginItemTests` event and route tests.
- [x] 1.3 Show a refused change and the sleep and wake footer (D4). Verify: `GeneralSettingsViewStateTests`.

## 2. Docs

- [x] 2.1 Update README.md and CLAUDE.md. Verify: `make docs-check`.

## 3. Acceptance

- [ ] 3.1 `make lint`, `make build`, `make smoke`, `make test`, `make docs-check`.
- [x] 3.2 Review `onboarding-complete*` and `settings-general*` snapshots in light and dark.
- [ ] 3.3 Owner: turn the setting on in a signed build, log out and in, and check that Halo starts without a window and that dictation works after login and after sleep.
