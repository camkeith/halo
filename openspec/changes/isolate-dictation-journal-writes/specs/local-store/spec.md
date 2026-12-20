# Local store delta

## ADDED Requirements

### Requirement: The independent dictation journal uses the library key hierarchy

Only `Halo.app` SHALL open the independent journal. It SHALL reside under the same private library root and be encrypted with SQLCipher using a domain-separated key derived from the library database key. It SHALL provide the same protections for temporary data, freed pages and invalid keys as the primary SQLCipher database.

#### Scenario: Opening a library from an older build

- **WHEN** a supported library lacks the independent journal
- **THEN** Halo opens all existing data and can write a new dictation without changing the keys or rewriting prior audio

#### Scenario: The journal is invalid

- **WHEN** the journal has a plaintext header or cannot authenticate with the library key
- **THEN** opening fails without overwriting it or sweeping its referenced audio

### Requirement: Maintenance accounts for pending dictations

Library open and recovery SHALL reconcile journal ownership before maintenance can delete pending audio. A verified library relocation SHALL preserve pending sessions or verify that they have all been published and retired before copying.

#### Scenario: A restored library has a pending journal

- **WHEN** the correct recovery secret unlocks a library with a pending journal and the machine has no existing Keychain copy of its keys
- **THEN** the independent journal opens under the restored key hierarchy and its sessions reconcile before the audio sweep

#### Scenario: Relocating a library with pending sessions

- **WHEN** relocation is requested while a retained session is still pending
- **THEN** the verified destination contains that session after opening or the relocation fails with the source intact
