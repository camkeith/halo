# Tasks

## 1. Reflect Offline in Settings > Models

- [x] 1.1 Carry Offline through the checklist state. Extend `ModelsSettingsViewStateTests` alongside `defaultChecksNameTheRecommendationAndAnUncheckedModelDropsOut` to verify checked speech and cleanup rows, an empty selection, and a checklist with no missing models. Assert the button state, preserved checkmarks, and presence or absence of the shared explanation.
- [ ] 1.2 Read the observable preference in the Models host and show the explanation beside its Download button. Exercise the Settings path with the same selection across online, Offline, and online again. Verify the pane updates in place, both checkboxes can still change while Offline, and the final button state matches the edited selection.
- [x] 1.3 Run the existing `ModelNetworkActivityTests.offlineChecklistClickKeepsRemovalMarks` regression to verify that an action racing with Offline is refused and returning online waits for a fresh request. Run the focused Settings checks and strict OpenSpec validation.
