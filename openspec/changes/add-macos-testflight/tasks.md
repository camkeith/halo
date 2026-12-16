# Tasks

## 1. Sandbox and signing

- [ ] 1.1 Verify Apple team access, the macOS app record and its identifiers, and whether the beta must coexist with direct Halo. Record the selected identity and first available build number.
- [ ] 1.2 Generate the TestFlight archive configuration with explicit app and service profiles and entitlements. Inspect the resolved build settings and archive, including each embedded service’s identifier and sandbox grants.
- [ ] 1.3 Give the app and services access to their verified shared models, and test the beta’s XPC identity checks, encrypted library, keychain access and model access under development signing. Verify denial of wrong-team, wrong-ID and unsigned peers.

## 2. Dictation scope and behavior

- [ ] 2.1 Probe capture, transcription, hotkeys, accessibility reads and insertion under the intended sandbox. Record results by capability. Hold TestFlight upload until a locally signed sandbox build demonstrates the global hotkey and insertion into supported apps.
- [ ] 2.2 Verify system-wide dictation and match onboarding, menus, permissions, privacy text and beta notes to the verified flows. Verify that the direct build still exposes its existing system-wide dictation flows.

## 3. Upload and acceptance

- [ ] 3.1 Sign, archive and validate a candidate. Record source SHA, version, build number and archive digest. Resolve App Store Connect compliance questions, upload the exact candidate and confirm processing for the intended TestFlight group.
- [ ] 3.2 Install the processed beta on supported Apple silicon through TestFlight. Verify microphone permissions, both XPC services and their models, system-wide hotkeys and insertion, encrypted history, replay and Copy. Update from an earlier beta and verify retained library and models. Invite testers after acceptance.
