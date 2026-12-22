# Tasks

## 1. Behavior

- [x] 1.1 Remove the registration at the end of onboarding; add the Complete checkbox (D2). Verify: `LoginItemTests`, `OnboardingModelTests.openAtLoginIsTheUsersChoice`.
- [x] 1.2 Start without a window on a login launch (D3). Verify: `LoginItemTests` event and route tests.
- [x] 1.3 Show a refused change and the sleep and wake footer (D4). Verify: `GeneralSettingsViewStateTests`.
- [x] 1.4 Cover the rows macOS can report and the setting's survival of a relaunch: `LoginItem.state` for every
  `SMAppService.Status`, Settings recording a refusal and clearing it when the window becomes key again, and a Mac
  already registered keeping its choice through setup run again. Verify: `LoginItemTests.everyServiceStatusHasARow`,
  `settingsReportsARefusalUntilTheWindowComesBack`, `anAlreadyRegisteredMacKeepsItsSettingThroughSetupAgain`.

## 2. Docs

- [x] 2.1 Update README.md and CLAUDE.md. Verify: `make docs-check`.

## 3. Acceptance

- [ ] 3.1 `make lint`, `make build`, `make smoke`, `make test`, `make docs-check`. `make lint` and `make docs-check`
  pass on this branch, and `make build` and `make smoke` passed in GitHub CI run 50971418498 (at 28eee3ef5). Open
  until the `make test` step of that run passes: whoever reads the finished run (the lead) ticks it.
- [x] 3.2 Review `onboarding-complete*` and `settings-general*` snapshots in light and dark.
- [ ] 3.3 **Owner acceptance, nobody else can close it:** needs a signed build and a real logout. Turn the setting on
  in a signed build, log out and in, and check that Halo starts without a window and that dictation works after login
  and after sleep. The login flag can only be proven that way (design.md, Risks).
