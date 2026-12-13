## 1. Model checklist feedback

- [x] 1.1 Render neutral hover feedback on the shared model checklist row, using its existing hit area, button action and accessibility state.
- [x] 1.2 Verify pointer entry and exit, checked and disabled states, a one-click toggle, and the separate Download action. Run the focused HaloUI tests and strict OpenSpec validation.

Verification (2026-12-11): source inspection confirms that the shared row preserves its plain button, full-width hit area, 44 pt minimum, checkbox glyph and accessible label/value. Enabled hover renders the command overlay's neutral selection token at 0.6 opacity; disabling the row hides it. The 41 focused ModelsSettingsViewStateTests and LanguageModelsViewStateTests passed with SwiftPM jobs limited to 3. Strict OpenSpec validation, Swift formatting and docs-check passed.

Verification (2026-12-12): native pointer runs on the exact row passed hover entry and exit, selection by one click, disabled-row refusal, and separate Download in both appearances. Stationary-pointer checks passed for checked and unchecked rows when disabled. The mounted Settings and Onboarding runs verified the named accessible states, one local row click and one separate synthetic Download in both appearances. All 405 HaloUI tests passed on the landed tree. PR [#99](https://github.com/camkeith/halo/pull/99) merged as `f841c15e`. The [issue receipt](https://github.com/camkeith/halo/issues/98) records the native evidence.
