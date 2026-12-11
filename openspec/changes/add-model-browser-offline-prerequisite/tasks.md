## 1. Model download policy

- [x] 1.1 Port the Model Browser settings owner and admission policy into the existing HaloModels download path. Verify the policy and Hub redirect behavior with recording and held responses.
- [x] 1.2 Verify saved Offline, cancellation, persisted pause, staged resume, and zero automatic replay. Exercise interrupted promotion, legacy Install, and explicit Re-download across a revoked grant. Verify installed model selection, verification, and local Remove.
  - Package and App regressions covered the saved preference, staged resume, promotion, legacy install, local Remove, and selection and verification of an installed model while Offline. Revocation during final directory preparation preserved the paused queue entry and verified bytes. A competing install was preserved. Held removal cases covered revocation and an explicit Re-download after returning Online.
- [x] 1.3 Run the complete HaloModels suite with outbound network opt-ins off.
  - All 74 enabled tests passed with the App's dependency pins. The two live network suites remained opted out.

## 2. App ownership and Privacy

- [x] 2.1 Load one policy at app startup and share it with all existing model download routes. Verify onboarding relaunch, Settings, diagnostics, and Debug producers with recording transport.
  - App regressions exercised onboarding relaunch, Settings, both Debug flags, and the live Diagnostics action callback. Diagnostics made zero requests while Offline or after returning Online, then made one model request after a new action.
- [x] 2.2 Wire the Privacy control to the same owner. Mount the pane, change the switch by pointer and keyboard, and verify the saved setting after relaunch in light and dark.
  - A signed fixture mounted the actual Settings controller in both appearances. A click changed the switch and policy to Offline, a fresh process read that preference, and Space on the accessibility-focused switch changed both to Online. Another fresh process read the Online preference. The pointer-only run also verified both changes in each appearance.
- [ ] 2.3 Verify the bundled and website policy wording against the shipped scope. Run strict OpenSpec, docs, lint, and hosted app tests. Record release evidence before archiving.
