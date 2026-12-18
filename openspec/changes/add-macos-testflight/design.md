# Design

## Context

Synthesis D23 defines Developer ID distribution. `project.yml` disables App Sandbox and defines the direct Release and protected Distribution configurations. `HaloSpeech` and `HaloLLM` run as embedded XPC services and open installed models from a path shared with the app. The Developer ID peer policy identifies a particular team, certificate chain and bundle ID. `App/Halo.entitlements` covers the direct builds; `AppStore/` holds the store edition's entitlements and privacy manifest.

## Goals

- Use Xcode’s App Store Connect export route for a macOS beta with signed app and service bundles.
- Verify the release’s declared features on the build installed through TestFlight, including local data behavior across updates.

## Decisions

### D1. One edition, two configurations, one condition

`project.yml` adds the `HaloAppStore` target and scheme with `AppStoreDebug` (id `io.github.camkeith.halo.storedev`, Debug launch arguments) and `AppStore` (the archive, id `io.github.camkeith.halo`). `HALO_BUNDLE_ID` and `HALO_APP_GROUP` are the only places to change the identity. The development id has its own container, defaults, keychain items and library, so testing never touches an installed Halo.

`HALO_APP_STORE` is the compilation condition. The make targets pass it through `OTHER_SWIFT_FLAGS`, because a project setting does not reach local packages. `#if HALO_APP_STORE` appears only where code must not be linked. Everything else reads `HaloEdition.isAppStore`.

The entitlements are the fewest that work. App: sandbox, the group, audio input, network client (model downloads), user-selected files, calendars and contacts (both features are in the build). Services: sandbox and the group. Neither service has network access.

### D2. Models in a team-prefixed app group, fail closed

The app and both services read models from the container of `<team>.<bundle id>`. A team-prefixed group needs no registration and raises no prompt for the team's own apps. `ModelStoreLocation` reads the group from the process's signed entitlements. If the group or its container is missing, the root is a path that cannot exist, so no process falls back to a private copy. The encrypted library stays in the app's own container.

### D3. Dictation without Accessibility

App Sandbox does not support the Accessibility API, so this edition links none of it: no field reads, read-back, screen names, caret context or learning from fields. `make store-check` fails if a symbol or name returns.

- The hold key is the same listen-only tap and needs Input Monitoring. Recorded chords are Carbon hotkeys and need no permission.
- The words go on the clipboard first and stay there. Halo then posts one Command-V only if posting is allowed, secure input is off and the target app is still in front. Otherwise the notice says "Copied. Press ⌘V to paste."
- Nothing confirms a paste here, so the result is always `unverified` and the previous clipboard is not restored. Losing the previous clipboard is the price of never losing the words.
- `CGPreflightPostEventAccess` answers for pasting. macOS fixes that answer at launch, so onboarding offers Quit and Reopen.
- Teach Halo uses the copied word instead of the selection.
- Onboarding, Settings, Diagnostics, notices and menus in this edition name only what it has. Pasting is optional, so its missing permission is information and not a problem.

### D4. FileVault state

The sandbox blocks `fdesetup`. Its answer only feeds one log line, so this edition logs `unknown`.

### D5. Terms are a link

Guideline 2.4.5(vi) does not allow a license screen at launch. The first-run Agree or Quit step is gone from this edition, and Welcome links the Terms and the Privacy Policy. No Apple text that allows the gate was found.

### D6. Order of work and the upload gate

Hold TestFlight upload until a locally signed sandbox build demonstrates the global hotkey and insertion into supported apps. Verify the whole flow again after installation through TestFlight before inviting testers. Archive once per reserved build number, upload the exact validated archive, and record its commit and processing result. The Developer ID DMG ships independently.

### D7. Store metadata

The bundle carries the display name, category, copyright and `PrivacyInfo.xcprivacy` (no tracking, no collected data, and only the required-reason APIs that the code uses). `ITSAppUsesNonExemptEncryption` is left out because the owner must answer it. The evidence: the library is SQLCipher built on CommonCrypto, audio and key sealing use CryptoKit, and downloads use HTTPS through URLSession.

## Risks / Trade-offs

- Xcode archive validation accepts signing and packaging. Microphone access, interprocess access, local key persistence and system-wide dictation require runtime evidence from a TestFlight install.
- A separate bundle identity gives the beta separate local preferences and permissions. Reusing an identifier requires testing conflict behavior with an installed direct build before inviting testers.
- App Review applies 2.4.5 to pasting inconsistently. Some apps that post Command-V are on the store and others were rejected. This edition stays useful if pasting must be removed, because copying does not depend on it.
- macOS 27.3 files event posting under System & App Protection Override. Whether a sandboxed app appears there, and which option it needs, is unproven until a person grants it.
- `docs/legal/privacy.md` and `terms.md` describe the direct edition, Accessibility reads included. The owner needs store wording before submission.
- The services do not check who connects to them in this edition. An embedded XPC service is private to its app, but wrong-team and unsigned refusal tests still have not run.
- Apple account permissions, provisioning, compliance questions and beta review can affect availability. Verify actual account access and processing before promising a testing date.
