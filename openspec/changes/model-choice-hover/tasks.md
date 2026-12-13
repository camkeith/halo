## 1. Model checklist feedback

- [x] 1.1 Render neutral hover feedback on the shared model checklist row, using its existing hit area, button action and accessibility state.
- [ ] 1.2 Verify pointer entry and exit, checked and disabled states, a one-click toggle, and the separate Download action. Run the focused HaloUI tests and strict OpenSpec validation.

Verification (2026-12-11): source inspection confirms that the shared row preserves its plain button, full-width hit area, 44 pt minimum, checkbox glyph and accessible label/value. Enabled hover renders the command overlay's neutral selection token at 0.6 opacity; disabling the row hides it. The 41 focused ModelsSettingsViewStateTests and LanguageModelsViewStateTests passed with SwiftPM jobs limited to 3. Strict OpenSpec validation, Swift formatting and docs-check passed.

Task 1.2 remains open: two hidden native SwiftUI harness attempts did not dispatch pointer or press events, so they did not prove entry/exit, enabled/disabled interaction or the one-click/separate-Download behavior. The exploratory failing test was removed from the candidate and its source and failure logs retained under `.gstack/codex-artifacts/halo/2026-12-11-model-choice-hover-3fa15b35/`. No foreground window or provider action was used. Verify those interactions in a later foreground app session.
