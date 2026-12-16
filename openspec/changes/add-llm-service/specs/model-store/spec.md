# Spec Delta: model-store

## Purpose

Defines how Halo knows which model files it needs, where it keeps them on the Mac, how it downloads and resumes them from Hugging Face, how it proves their integrity at download and before use, and how the app reports each model's readiness to the rest of Halo.

## ADDED Requirements

### Requirement: Language model tier defaults are pinned
The registry SHALL pin the three synthesis D10 tier defaults (`mlx-community/Qwen3.5-4B-MLX-4bit` at `32f3e8ecf65426fc3306969496342d504bfa13f3`, `mlx-community/Qwen3.5-9B-4bit` at `8b2b98c00a6b4d291155e4890773ca8f769aee53`, `mlx-community/Qwen3.6-35B-A3B-4bit` at `38740b847e4cb78f352aba30aa41c76e08e6eb46`) with every text-path file's size and SHA-256, in a language model list that is separate from the speech and cleanup list and from the onboarding set.

#### Scenario: Onboarding unchanged
- **WHEN** the registry is read
- **THEN** the onboarding set still lists only Parakeet Ultra and s1-mini, and the language model list holds the three tier defaults with 6, 7 and 10 files totalling 3,054,404,243, 5,970,346,233 and 20,422,442,065 bytes

### Requirement: Specs cross processes as values
`ModelSpec` and `ModelFile` SHALL be `Codable`, and a service SHALL receive a model as its spec and compute the install path itself.

#### Scenario: Round trip
- **WHEN** a registry spec is encoded to JSON and decoded
- **THEN** the decoded spec equals the original

### Requirement: Runtime registration and download queue
The resource coordinator SHALL accept model specs registered at run time, SHALL run at most one download at a time, SHALL report `queued` with a position and `paused` with kept and total bytes, and SHALL persist the queue so that every queued or running download reads `paused` after a relaunch.

#### Scenario: Second download queues
- **WHEN** the owner starts two language model downloads
- **THEN** the first reads downloading and the second reads queued at position 1, and the second starts when the first finishes

### Requirement: Verified stamps
After every full SHA-256 verification the store SHALL write a stamp of each file's size, inode and modification time outside the install directory. At launch and before a service loads a model, a matching stamp SHALL stand in for the full hash; a missing or mismatched stamp SHALL trigger the full verification. Install directories SHALL still never be written.

#### Scenario: Launch uses the stamp
- **WHEN** Halo launches with a 20.4 GB model installed and its stamp matching
- **THEN** the model reads ready without its weights being hashed

#### Scenario: Edited file
- **WHEN** a weight file's size or modification time differs from its stamp at launch
- **THEN** the full verification runs and a digest mismatch reports the model as failed

### Requirement: Hashing yields to dictation
The verifier SHALL check a pause condition between 4 MiB reads and wait while it holds. The resource coordinator SHALL hold the app's one dictation guard (fed by the app from dictation keyDown and settled events, held until 1 s after settled) and SHALL pause its own hashing while the guard is held.

#### Scenario: Key-down during install verification
- **WHEN** keyDown arrives while a downloaded model's files are being hashed
- **THEN** hashing stops within one 4 MiB read and continues after the guard is released

#### Scenario: One guard for background work
- **WHEN** the language model coordinator and the store's verification both ask whether to pause
- **THEN** both read the resource coordinator's guard
