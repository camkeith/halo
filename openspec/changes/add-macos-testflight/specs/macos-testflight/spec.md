## ADDED Requirements

### Requirement: Signed sandboxed beta archive

Halo SHALL produce a macOS App Store Connect archive with App Sandbox enabled in the app and its embedded services. Archive identities SHALL match the provisioned App Store Connect app. The beta SHALL receive updates through TestFlight.

#### Scenario: Validate the archive before upload

- **WHEN** the metadata and signatures of a candidate archive are verified
- **THEN** the app and embedded services carry their provisioned identities and intended sandbox entitlements, and the archive passes App Store Connect validation

### Requirement: Verified local beta behavior

The beta SHALL provide verified microphone capture, local speech transcription, history, playback and Copy. Global hotkeys and text insertion into supported apps SHALL work in the signed sandbox build before upload and in the TestFlight-installed build before inviting testers. The beta SHALL limit shared model access to its provisioned app and services and SHALL preserve encrypted library access across an update.

#### Scenario: Install and use a processed build

- **WHEN** an internal tester installs the processed build, grants the required permissions, downloads a supported model and dictates using the global hotkey in another supported app
- **THEN** Halo transcribes locally, inserts the text into the focused field, stores the dictation in its encrypted library and lets the tester replay and copy it

#### Scenario: Install a successor build

- **WHEN** a tester updates a beta installation with an existing encrypted library and verified model
- **THEN** Halo can reopen the library and both intended services can use their installed models
