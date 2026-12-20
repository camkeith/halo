# Proposal

## Why

Halo needs a macOS TestFlight build so testers can install it and receive betas through Apple. The Developer ID DMG remains the direct distribution path for system-wide dictation.

## What Changes

- Build and verify a sandboxed macOS archive for App Store Connect, including both embedded XPC services. Use TestFlight for beta installs and updates.
- Add the store edition: a `HaloAppStore` target with the `AppStoreDebug` and `AppStore` configurations, App Sandbox on for the app and both services, no Sparkle and no Accessibility API. It dictates with Input Monitoring, leaves the words on the clipboard, and presses Command-V only when macOS allows event posting. The direct edition is unchanged.
- Verify microphone capture, on-device transcription, history, replay, Copy and encrypted storage across an update. Require working system-wide hotkeys and text insertion in a locally signed sandbox build before upload. Repeat those flows on the TestFlight-installed build before inviting testers.
- Verify the actual App Store Connect identity, Apple signing, processing and installation on Apple silicon. Keep both builds traceable to their source commits and version and build numbers.
- This change covers TestFlight beta testing. The same archive can later go to the Mac App Store, but public submission and migration of direct-install libraries are outside its scope.

## Capabilities

### New Capabilities

- `macos-testflight`: A separately signed, sandboxed macOS beta distributed and verified through App Store Connect and TestFlight.

### Modified Capabilities

## Impact

XcodeGen configuration, app and service entitlements, verified model storage, text insertion, permissions, onboarding, Settings, Diagnostics, the `store-*` make targets and distribution documentation. App Store Connect access and an installed beta are required to finish verification.
