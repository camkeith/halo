# Tasks

## 1. Sandbox and signing

- [ ] 1.1 Verify Apple team access, the macOS app record and its identifiers, and whether the beta must coexist with direct Halo. Record the selected identity and first available build number.
  - The local macOS 26.1 machine with Xcode 26.0.1 has one Apple Development identity and one Developer ID Application identity. No Apple Distribution identity or locally cached provisioning profiles were found. App Store Connect access, the registered identifiers and app group, coexistence and the next build number still need verification.
- [ ] 1.2 Generate the TestFlight archive configuration with explicit app and service profiles and entitlements. Inspect the resolved build settings and archive, including each embedded service’s identifier and sandbox grants.
- [ ] 1.3 Give the app and services access to their verified shared models, and test the beta’s XPC identity checks, encrypted library, keychain access and model access under development signing. Verify denial of wrong-team, wrong-ID and unsigned peers.

## 2. Dictation scope and behavior

- [ ] 2.1 Probe capture, transcription, hotkeys, accessibility reads and insertion under the intended sandbox. Record results by capability. Hold TestFlight upload until a locally signed sandbox build demonstrates the global hotkey and insertion into supported apps.
  - On macOS 26.1 with Xcode 26.0.1, run `/usr/bin/python3 Scripts/testflight-sandbox-probe.py` with an Apple Development identity. The driver verified the signed entitlements and launched both variants through LaunchServices. The control wrote its new scratch marker. App Sandbox denied the same write with microphone and network-client entitlements enabled.
  - Both variants identified a live synthetic text fixture within one second, created a listen-only modifier tap and registered the Carbon chord (`0`). Physical key delivery did not run. Accessibility trust, Input Monitoring and event-posting preflight were false in both variants. The focused-element read returned `kAXErrorAPIDisabled` for the control and `kAXErrorCannotComplete` for the sandbox. No fixture insertion occurred. Microphone permission was undetermined. Capture and transcription did not run. Repeat with explicit macOS privacy grants in a locally signed Halo sandbox build, then verify physical hotkey delivery and insertion into supported apps.
  - A separately identified Halo 0.0.2 (2) Debug diagnostic was signed locally with Apple Development. Verified the app and both embedded XPC signatures with App Sandbox enabled. LaunchServices opened Halo’s private encrypted test library and logged its health report. The permission probe reported `microphone=notDetermined`, `accessibilityTrusted=false`, `listenEventPreflight=false` and `postEventPreflight=false`.
  - In a 15-second comparison from identical app executables, both XPC services answered in the Apple Development-signed control. The sandbox diagnostic captured no replies. `launchd` initialized both embedded service stubs, and `secinitd` reported container ownership check failures (`-67050`) for the sandboxed service bundle IDs. Use the intended development provisioning and service entitlements for the next run, then verify model access, a physical hotkey and text insertion.
  - A second Apple Development-signed diagnostic added `com.apple.security.inherit` to the sandboxed XPC services and used a fresh identity for the app and services. The app and both services passed static signature validation. The 30-second LaunchServices run produced neither a Halo health report nor service ping receipts. Sandbox inheritance remains unqualified for this layout.
- [ ] 2.2 Verify system-wide dictation and match onboarding, menus, permissions, privacy text and beta notes to the verified flows. Verify that the direct build still exposes its existing system-wide dictation flows.

## 3. Upload and acceptance

- [ ] 3.1 Sign, archive and validate a candidate. Record source SHA, version, build number and archive digest. Resolve App Store Connect compliance questions, upload the exact candidate and confirm processing for the intended TestFlight group.
- [ ] 3.2 Install the processed beta on supported Apple silicon through TestFlight. Verify microphone permissions, both XPC services and their models, system-wide hotkeys and insertion, encrypted history, replay and Copy. Update from an earlier beta and verify retained library and models. Invite testers after acceptance.
