# Spec: app-settings

## Purpose

Settings panes for what Halo can show today, the speech engine pin, in-app Privacy Policy and Terms, and the thick hourglass at 24 pt or larger.

## ADDED Requirements

### Requirement: Settings panes that exist

The Settings window SHALL show General, Dictation, Models, Privacy, Advanced and About, in that order, and SHALL open on Dictation. It SHALL NOT show a Meetings, Notes or Ask pane. Each pane SHALL be one grouped form that fills the window and paints `ground` under the toolbar. Gold SHALL appear only as a verified model's SHA-256 hallmark or as the brand mark.

#### Scenario: Tab order

- **WHEN** the Settings window is created
- **THEN** the toolbar tabs are General, Dictation, Models, Privacy, Advanced and About, and Dictation is selected

#### Scenario: No placeholder pane

- **WHEN** the window's tabs are listed
- **THEN** none is named Meetings, Notes or Ask

### Requirement: General pane

General SHALL keep "Open Halo at login". It SHALL state that appearance follows the system and that Halo keeps a menu bar item, without a control that overrides either. Run Setup Again SHALL open onboarding at Welcome and SHALL leave downloaded models and dictation settings in place.

#### Scenario: Run setup again

- **WHEN** the user confirms Run Setup Again
- **THEN** onboarding opens at Welcome and the dictation language is unchanged

### Requirement: Installed model rows

Models SHALL list the speech and cleanup models from `ModelRegistry` with size, revision and verify state. A verified row SHALL show the SHA-256 hallmark. Each row SHALL offer Verify Now, Download or Re-download, Show in Finder and Remove where that action applies.

#### Scenario: Required model

- **WHEN** Parakeet Ultra is installed
- **THEN** its row shows the SHA-256 hallmark and the sentence that says why Halo needs it, and offers no Remove or Discard button

#### Scenario: Optional model

- **WHEN** Parakeet TDT v2 is not installed
- **THEN** its row offers Download and says the download leaves this Mac

### Requirement: Model choice and fit

Models SHALL show which engine the current language uses, a choice of Automatic or one installed engine, fit in words, and the storage total and free space. A download SHALL be labelled as leaving this Mac for huggingface.co. The pane SHALL NOT offer search, a leaderboard or a language-model browser.

#### Scenario: Engine pin falls back

- **WHEN** the user pins Parakeet TDT v2 and the dictation language is German
- **THEN** the pane says that Parakeet TDT v2 covers English only and German uses the engine the automatic table chooses

### Requirement: Speech pin is honored

A session and its key-down prewarm SHALL send the stored pin. The speech service SHALL use that engine only when it can serve the session language, and SHALL otherwise use the automatic routing table.

#### Scenario: English pin

- **WHEN** Parakeet TDT v2 is ready and the pin is Parakeet TDT v2 and the language is English
- **THEN** the session starts on Parakeet TDT v2

#### Scenario: Pin cannot serve

- **WHEN** the pin is Parakeet TDT v2 and the language is German and Parakeet Ultra is ready
- **THEN** the session starts on Parakeet Ultra

### Requirement: Privacy pane

Privacy SHALL state that everything stays on this Mac. It SHALL list Microphone, the typing permission named for the running regime, and Input Monitoring, each with words and a System Settings link from the health report. It SHALL list model downloads from huggingface.co as what leaves this Mac, and SHALL NOT list updates or MCP until those features exist. Delete Downloaded Models and Reset Settings SHALL ask for confirmation. Privacy Policy and Terms SHALL open inside Halo.

#### Scenario: Leaves this Mac

- **WHEN** the Privacy pane is shown
- **THEN** the only leaving item is model downloads from huggingface.co

### Requirement: Reset question

The Reset Settings question SHALL name only settings this build has.

#### Scenario: Reset names shipped settings

- **WHEN** Reset Settings asks for confirmation in a build without Always-on recording
- **THEN** the question does not mention Always-on

### Requirement: Legible destructive confirmations

Every confirmation whose button deletes something that cannot be undone SHALL use Halo's own confirmation sheet, whose destructive label has a contrast of at least 4.5:1 in light and dark. Cancel SHALL have the default focus. Escape and Cancel SHALL change nothing, and the destructive button SHALL act once. A check SHALL fail when a system alert or confirmation dialog has a destructive button.

#### Scenario: Remove a model

- **WHEN** the user chooses Remove on an installed speech, cleanup or language model, or Discard on a stopped download
- **THEN** Halo's sheet asks, and Escape closes it with the model and its files unchanged

### Requirement: Advanced and About

Advanced SHALL open Diagnostics, copy the diagnostics report and state that logs stay on this Mac and contain no dictated or written text. About SHALL show the version and build, the thick mark at 64 pt, each registry model's license and attribution including the S1-mini naming clause, and the licenses of Archivo, Martian Mono, KeyboardShortcuts, FluidAudio, mlx-swift and swift-huggingface. Source and issues SHALL open in the browser and SHALL say so.

#### Scenario: Browser control

- **WHEN** the user looks at View source on GitHub
- **THEN** the control shows an arrow and its accessibility hint says it opens in the browser

### Requirement: Copy Report confirmation

After Advanced's Copy Report copies the report, its button SHALL read "Copied" for the same moment as the Diagnostics window's, then "Copy Report" again.

#### Scenario: Copy Report confirms

- **WHEN** the user clicks Copy Report in Advanced
- **THEN** the button reads "Copied" for 2 seconds, then "Copy Report"

### Requirement: In-app legal documents

The app SHALL bundle the same `docs/legal/privacy.md` and `terms.md` the website uses, and a check SHALL fail when the bundle differs. Help, Welcome, Privacy and About SHALL open them inside Halo. A link to the other document SHALL stay in Halo. An http or https link SHALL open in the browser and SHALL be marked with an arrow.

#### Scenario: Welcome

- **WHEN** onboarding is on Welcome
- **THEN** it shows "By continuing you agree to the Terms. Privacy Policy." and both open inside Halo

### Requirement: Legal text matches this build

The Privacy Policy and Terms SHALL state that this build stores dictation settings in UserDefaults and keeps the last transcript in memory. They SHALL state that Halo opens an encrypted library, that dictation text is not written into that library, and that there is no recovery-key screen and no Offline switch. They SHALL NOT say that setup shows a recovery key, or that an Offline switch blocks the network.

#### Scenario: This build's storage

- **WHEN** the Privacy Policy or the Terms are opened from Settings
- **THEN** each states that dictation settings are in UserDefaults and the last transcript is in memory, that Halo opens an encrypted library, and that there is no recovery-key screen and no Offline switch

### Requirement: Thick mark

A mark drawn at 24 pt or larger SHALL use the thick hourglass. The 14 pt hallmark and the menu bar templates SHALL keep their existing small artwork.

#### Scenario: Plate

- **WHEN** the onboarding plate draws its mark
- **THEN** the image is `halo-mark-thick`
