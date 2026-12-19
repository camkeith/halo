## ADDED Requirements

### Requirement: Signed sandboxed beta archive

Halo SHALL produce a macOS App Store Connect archive with App Sandbox enabled in the app and its embedded services. Archive identities SHALL match the provisioned App Store Connect app. The beta SHALL receive updates through TestFlight.

#### Scenario: Validate the archive before upload

- **WHEN** the metadata and signatures of a candidate archive are verified
- **THEN** the app and embedded services carry their provisioned identities and intended sandbox entitlements, and the archive passes App Store Connect validation

### Requirement: Store edition contents

The store edition SHALL link no Accessibility API and no updater and SHALL use no undocumented system name, and its interface SHALL not mention features that it lacks. It SHALL show the Terms as a link and SHALL not require agreement at launch. The direct edition SHALL keep its behavior.

#### Scenario: Check a built app

- **WHEN** `make store-check` inspects a store build
- **THEN** it passes only if the app and both services are sandboxed with exactly the declared entitlements, no Accessibility code, Sparkle code or undocumented name is present, the usage texts, minimum system version and privacy reasons are set, and no file is quarantined

#### Scenario: First launch

- **WHEN** a person opens the store edition for the first time
- **THEN** Welcome links the Terms and the Privacy Policy, and setup continues without an agreement

### Requirement: Editions share no keys

The store edition SHALL keep its login keychain items under names that the direct edition does not use, and SHALL NOT read or change the direct edition's items. The direct edition's names SHALL stay as they are.

#### Scenario: First store launch beside the direct edition

- **WHEN** the store edition opens its library for the first time on a Mac that holds the direct edition's keychain items
- **THEN** it creates its own keys and recovery key, and the direct edition's items are unchanged

### Requirement: Import and export in a picked folder

The store edition SHALL import Markdown from, and export to, a folder that the person picks. It SHALL accept the sandbox's refusal to open a parent folder only after the picked folder and its boundary were both checked, and SHALL refuse Halo's own storage. The direct edition SHALL treat that refusal as an error.

#### Scenario: Export to a picked folder

- **WHEN** a person picks a folder for either export and later exports there again
- **THEN** both exports finish, and the second replaces the first

#### Scenario: Pick Halo's own storage

- **WHEN** the picked folder is the library's folder or lies inside it
- **THEN** Halo refuses it

### Requirement: Shared models fail closed

The app and its services SHALL read models from the app group named in their signature. If the group or its container is unavailable, each process SHALL report its models as missing and SHALL NOT use another location.

#### Scenario: The group is missing

- **WHEN** a process has no usable app group container
- **THEN** no model loads from any other path

### Requirement: Dictation keeps the words

The store edition SHALL put each dictation on the clipboard before it tries to paste, and SHALL leave it there. It SHALL send one Command-V only when macOS allows event posting, secure input is off and the target app is in front.

#### Scenario: Pasting is not allowed

- **WHEN** a dictation finishes and event posting is not allowed or secure input is on
- **THEN** Halo sends no keys, the words are on the clipboard, and the notice says to press Command-V

#### Scenario: Pasting is allowed

- **WHEN** a dictation finishes with event posting allowed, secure input off and the target app in front
- **THEN** Halo sends one Command-V, and the words stay on the clipboard and available to Paste Last Transcript

#### Scenario: Learn where the words are

- **WHEN** one of the first three pastes on a Mac is sent, and the dictation was saved or history is off
- **THEN** a notice says where the words are if they did not arrive, naming Dictations only when the dictation was saved there

#### Scenario: Later pastes

- **WHEN** a later paste is sent
- **THEN** Halo shows and announces nothing, also with history off

#### Scenario: Saving fails

- **WHEN** a paste is sent and the dictation could not be saved although history is on
- **THEN** Halo shows and announces one notice that says so, every time

### Requirement: Verified local beta behavior

The beta SHALL provide verified microphone capture, local speech transcription, history, playback and Copy. Global hotkeys and text insertion into supported apps SHALL work in the signed sandbox build before upload and in the TestFlight-installed build before inviting testers. The beta SHALL limit shared model access to its provisioned app and services and SHALL preserve encrypted library access across an update.

#### Scenario: Install and use a processed build

- **WHEN** an internal tester installs the processed build, grants the required permissions, downloads a supported model and dictates using the global hotkey in another supported app
- **THEN** Halo transcribes locally, inserts the text into the focused field, stores the dictation in its encrypted library and lets the tester replay and copy it

#### Scenario: Install a successor build

- **WHEN** a tester updates a beta installation with an existing encrypted library and verified model
- **THEN** Halo can reopen the library and both intended services can use their installed models
