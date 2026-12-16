# Design

## Context

Synthesis D23 defines Developer ID distribution. `project.yml` disables App Sandbox and defines the direct Release and protected Distribution configurations. `HaloSpeech` and `HaloLLM` run as embedded XPC services and open installed models from a path shared with the app. The Developer ID peer policy identifies a particular team, certificate chain and bundle ID. `App/Halo.entitlements` currently declares audio input and calendars.

## Goals

- Use Xcode’s App Store Connect export route for a macOS beta with signed app and service bundles.
- Verify the release’s declared features on the build installed through TestFlight, including local data behavior across updates.

## Decisions

1. Add a TestFlight archive configuration and explicit app and service entitlement files. Enable App Sandbox. Give the app microphone access and outbound network access for model downloads. Grant calendar access only if the beta exposes its calendar integration. Configure app and service identifiers from the registered App Store Connect record. Use TestFlight updates for this build.
2. Put downloaded models in a signed app group accessible to the app and the two XPC services. Keep the encrypted library app-owned. Verify the signed identities used by each party with requirements for the App Store signing path. Cover wrong-team, wrong-ID and unsigned peers with refusal tests.
3. Probe global shortcuts, accessibility reads and text insertion under development signing and the candidate entitlements. A capability that fails the probe requires an explicit scope decision. If the owner selects a reduced beta, omit unavailable commands and permission prompts from that build and describe its supported flows in onboarding and TestFlight notes. The direct route continues to ship the full flows.
4. Verify the App Store Connect app record and identifiers before choosing an install identity. Verify whether the TestFlight app should coexist with an installed direct build. Test storage updates within the selected beta identity. Archive once per reserved build number, validate and upload the exact signed archive, and record its commit and App Store Connect processing result.

## Risks / Trade-offs

- Xcode archive validation accepts signing and packaging. Microphone access, interprocess access, local key persistence and system-wide dictation require runtime evidence from a TestFlight install.
- A separate bundle identity gives the beta separate local preferences and permissions. Reusing an identifier requires testing conflict behavior with an installed direct build before inviting testers.
- Apple account permissions, provisioning, compliance questions and beta review can affect availability. Verify actual account access and processing before promising a testing date.
