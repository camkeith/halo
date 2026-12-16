# Proposal

## Why

Halo needs a macOS TestFlight build so testers can install it and receive betas through Apple. The Developer ID DMG remains the direct distribution path for system-wide dictation.

## What Changes

- Build and verify a sandboxed macOS archive for App Store Connect, including both embedded XPC services. Use TestFlight for beta installs and updates.
- Verify microphone capture, on-device transcription, history, replay, Copy and encrypted storage across an update. Probe system-wide hotkeys and insertion in a locally signed sandbox build. Resolve beta feature scope before upload if system-wide dictation fails, then repeat the advertised flows on the TestFlight-installed build.
- Verify the actual App Store Connect identity, Apple signing, processing and installation on Apple silicon. Keep both builds traceable to their source commits and version and build numbers.
- This change covers TestFlight beta testing. Public Mac App Store submission and migration of direct-install libraries are outside its scope.

## Capabilities

### New Capabilities

- `macos-testflight`: A separately signed, sandboxed macOS beta distributed and verified through App Store Connect and TestFlight.

### Modified Capabilities

## Impact

XcodeGen configuration, app and service entitlements, XPC admission, verified model storage, encrypted library placement, onboarding and distribution documentation. App Store Connect access and an installed beta are required to finish verification.
