# Spec Delta: app-settings

## Purpose

Keeps the storage details of this build in the Privacy Policy and lets the Terms of Service describe this build in plain words that point to it (legal audit round 2, finding 17). It also drops the statement that dictation text is not written into the library, which `add-dictation-history` made false.

## MODIFIED Requirements

### Requirement: Legal text matches this build
The Privacy Policy SHALL state that this build stores dictation settings in Halo's preferences on the Mac (naming UserDefaults once), keeps the last transcript in memory, and keeps dictations and their audio in an encrypted library on the Mac, and that the recovery key is verified in Settings › Privacy. The Terms of Service SHALL say in plain words, without developer API names, that this build keeps dictations and their audio (by default for a shorter time) in an encrypted library on the Mac, SHALL link to the Privacy Policy for the details, and SHALL say to keep the verified recovery key apart from the encrypted backup. Neither document SHALL say that setup shows a recovery key or that this build has no recovery-key screen. Both SHALL say that Offline in Settings › Privacy pauses managed model downloads, and neither SHALL say that it blocks all of Halo's network.

#### Scenario: This build's storage
- **WHEN** the Privacy Policy is opened from Settings
- **THEN** it states that dictation settings are in preferences (UserDefaults), the last transcript is in memory, dictations and their audio are in an encrypted library, that the recovery key is verified in Settings › Privacy, and that Offline in Settings › Privacy pauses managed model downloads

#### Scenario: Terms in plain words
- **WHEN** the Terms of Service are opened from Settings
- **THEN** What Halo is names the encrypted library and links to the Privacy Policy, the document does not contain "UserDefaults", and it says to keep the verified recovery key apart from the encrypted backup
