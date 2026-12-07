# Spec Delta: legal-pages

## Purpose

Keeps the Privacy Policy true once dictation cleanup ships.

## ADDED Requirements

### Requirement: Privacy Policy describes cleanup
The Privacy Policy in `docs/legal/privacy.md` and its app copy SHALL say that cleanup runs on the Mac with S1-mini by Superwhisper or language rules, that the raw words are kept, and that with Match the text around the cursor on Halo reads up to 16 characters before and 8 after the cursor at the start of a dictation, keeps them in memory for that dictation only, and never saves or sends them.

#### Scenario: Policy text
- **WHEN** a reader opens the Privacy Policy in Halo or on the website after this change
- **THEN** it describes on-device cleanup and the context read as above, and the app copy is byte-identical to `docs/legal/privacy.md`
