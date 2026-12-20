# Tasks: support-macos-27-3

- [x] 1. Move the Xcode pin to 27.3 in `.xcode-version`, the workflows, README.md and CLAUDE.md (D6). Verify: `make bootstrap` and `make docs-check` pass.
- [x] 2. Add the notch tracking areas at creation (D1). Verify: `NotchRestCostTests` passes.
- [x] 3. Capture the key window in `toolbarRegionMatchesDetail` on macOS 27 (D2). Verify: `MainWindowChromeTests` passes.
- [x] 4. Lay out before the synthetic clicks (D3). Verify: `CalendarDayLedgerTests` passes.
- [x] 5. Make the Year month title focusable (D4). Verify: `CalendarMonthYearViewTests` passes.
- [x] 6. Follow the field in the date picker redraw test (D5). Verify: `DatePickerPopoverTests` passes.
- [x] 7. Fix the display and migration fixtures (D7). Verify: `NotchPresentingTests` and `RetrievalMigrationTests` pass.
- [ ] 8. Run `make lint`, `make build`, `make smoke`, `make test` and `make docs-check` on macOS 27.3.
- [ ] 9. After the push: one hosted `ci.yml` run passes on `xcode-27`.
- [x] 10. Test on macOS 26 what Xcode 27.3 built (D8). Verify: a run of `xcode-27-canary.yml` passes the smoke check and all nine test bundles. Run 50538787419: 19 of 19 smoke checks, 6,974 tests passed, none failed, 156 skipped.
- [x] 11. Start Halo once on macOS 26 (D8). Verify: `Scripts/launch-check.sh` passes for an ad hoc Release build and refuses its unsigned disk image (run 50545660153).
- [ ] 12. After publishing 0.0.2: `gh workflow run xcode-27-canary.yml --ref main -f tag=v0.0.2` passes.
