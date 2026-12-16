# Spec Delta: model-store

## Purpose

Defines how Halo knows which model files it needs, where it keeps them on the Mac, how it downloads and resumes them from Hugging Face, how it proves their integrity at download and before use, and how the app reports each model's readiness to the rest of Halo.

## ADDED Requirements

### Requirement: Pinned model registry
Halo SHALL know every model it can install from a registry compiled into the app. Each entry SHALL name a Hugging Face repository, a full 40-character commit, every file Halo needs from that repository with its size in bytes and SHA-256 digest, and its license and attribution text. Halo SHALL never resolve a branch or tag name when installing a registry model.

#### Scenario: Entry is fully pinned
- **WHEN** any registry entry is inspected
- **THEN** its revision is 40 lowercase hexadecimal characters, every file has a positive size and a 64-character lowercase hexadecimal SHA-256, and no file path is absolute or contains `..`

#### Scenario: Upstream branch moves
- **WHEN** the repository's `main` branch gains a new commit after the registry was written
- **THEN** an install still requests every file at the registry's commit and installs the same bytes as before

### Requirement: Onboarding model set
The registry SHALL contain an onboarding set of two models, in this order: Parakeet Ultra Core ML (`FluidInference/parakeet-ultra-coreml` at `95eaa59a39d4394f047a4dc5cce480388a60d1b6`, 18 files, 632,162,964 bytes, CC-BY-4.0) and s1-mini Q4_K_M (`superwhisper/s1-mini-GGUF` at `34add00a48a2e5d24e5a4ee5405a99620a3a240c`, 3 files including `LICENSE` and `NOTICE`, 484,232,348 bytes).

#### Scenario: Onboarding set contents
- **WHEN** the onboarding set is read
- **THEN** it lists Parakeet Ultra first and s1-mini second, with the repositories, commits, file counts and byte totals above

#### Scenario: s1-mini license travels with the weights
- **WHEN** s1-mini is installed
- **THEN** its install directory contains `s1-mini-q4_k_m.gguf`, `LICENSE` and `NOTICE`, and its registry attribution names "S1-mini" by "Superwhisper"

### Requirement: Store root
All model files SHALL live under one store root returned by one function. Until the app group container exists, the root SHALL be `~/Library/Application Support/io.github.camkeith.halo/Models` for the app, both services, and Debug and Release builds alike. The root SHALL be excluded from Time Machine backups, and SHALL never be inside the source repository, inside `~/.cache/huggingface`, or inside a `Caches` folder.

#### Scenario: Same root in every process
- **WHEN** the app and a service each ask for the store root
- **THEN** both receive the same path, ending in `Library/Application Support/io.github.camkeith.halo/Models`

#### Scenario: Root excluded from backup
- **WHEN** the first install creates the store root
- **THEN** the root's `isExcludedFromBackup` resource value is true

#### Scenario: Launch does not create the root
- **WHEN** Halo launches and no model has ever been installed
- **THEN** the store root does not exist afterwards

#### Scenario: App launched as a test host
- **WHEN** `make test` launches `Halo.app` as the host of its unit tests
- **THEN** the app does not create a readiness coordinator and does not read, verify or change anything under the store root

### Requirement: Install layout by repository and revision
An installed model SHALL live at `<root>/<org>/<name>@<revision>/`, with each file at its repository-relative path inside that directory. Different revisions of one repository SHALL live in different directories.

#### Scenario: Ultra install path
- **WHEN** Parakeet Ultra is installed
- **THEN** its encoder weights are at `<root>/FluidInference/parakeet-ultra-coreml@95eaa59a39d4394f047a4dc5cce480388a60d1b6/Encoder.mlmodelc/weights/weight.bin`

### Requirement: Downloads only on request
Halo SHALL make no network request for models unless an install was requested. Launching Halo, checking readiness and verifying installed models SHALL be local operations.

#### Scenario: Launch without a request
- **WHEN** Halo launches with no install requested, whether or not models are installed
- **THEN** no request is made to Hugging Face or any other host for models

#### Scenario: Interrupted install after relaunch
- **WHEN** an install was interrupted and Halo is relaunched without a new install request
- **THEN** the model reports missing and no download resumes until an install is requested

### Requirement: Download scope
An install SHALL request only the files its registry entry lists, at the registry commit, from `https://huggingface.co` and the hosts it redirects to. It SHALL send no Hugging Face token and SHALL ignore `HF_ENDPOINT`, `HF_TOKEN` and token files on disk.

#### Scenario: Unlisted files are not fetched
- **WHEN** Parakeet Ultra is installed
- **THEN** no request is made for `README.md`, `config.json`, `.gitattributes` or `parakeet_v3_vocab.json`

#### Scenario: Token present in the environment
- **WHEN** `HF_TOKEN` is set in Halo's environment and an install runs
- **THEN** no request carries an `Authorization` header

#### Scenario: Endpoint override in the environment
- **WHEN** `HF_ENDPOINT` names another host and an install runs
- **THEN** every request, including metadata requests, goes to `https://huggingface.co` at the registry commit

### Requirement: Resumable downloads
A file transfer that stops part way, because of a network error, a cancellation or Halo quitting, SHALL keep the bytes received. The next install of that model SHALL continue each unfinished file from the bytes already on disk with an HTTP range request, and SHALL not download again a file that is already complete and verified.

#### Scenario: Connection drops mid-file
- **WHEN** a file transfer fails after 256 KiB of a 1 MiB file and the install is requested again
- **THEN** the next request for that file asks for `bytes=262144-` and the completed file's SHA-256 matches the registry

#### Scenario: Completed files are kept
- **WHEN** an install fails on its third file and is requested again
- **THEN** the first two files are verified from disk and not requested again

### Requirement: Verification at download
Every downloaded file SHALL be checked against its registry size and SHA-256 before it counts as complete. A file that fails SHALL be deleted together with its partial download data, and the install SHALL fail naming that file.

#### Scenario: Wrong bytes from the network
- **WHEN** a download delivers a file whose size matches but whose SHA-256 differs from the registry
- **THEN** the install fails with a checksum failure naming that file, the file is not in the install directory, and the next install requests that file again with no partial data kept

### Requirement: Atomic install
A model's install directory SHALL appear only when every file of the model is present and verified, in one step that other processes can never observe half done.

#### Scenario: Install fails part way
- **WHEN** an install fails after some files are verified
- **THEN** no install directory exists for that model and the model reports a failure

#### Scenario: Install succeeds
- **WHEN** the last file verifies
- **THEN** the install directory appears with every file, and the temporary download data for that repository is removed

### Requirement: Installed models are never modified in place
Once a model's install directory exists, Halo SHALL never write, truncate or replace a file inside it.

#### Scenario: Install requested again
- **WHEN** an install is requested for a model whose install directory exists and verifies
- **THEN** no file inside the directory changes and no network request is made

### Requirement: Verification before use
Halo SHALL report a model as ready only after every one of its files has passed the size and SHA-256 check in the current launch, and the same check SHALL be available to any Halo process before it loads a model. A file that is missing, not a regular file, a symbolic link, or unreadable SHALL fail the check, and a read error SHALL be reported as unreadable, not as a checksum failure.

#### Scenario: File altered after install
- **WHEN** one byte of an installed model file changes and Halo checks readiness
- **THEN** the model reports a checksum failure naming that file and is not reported as ready

#### Scenario: File replaced by a symbolic link
- **WHEN** an installed model file is replaced by a symbolic link to a file with the right contents
- **THEN** the check fails for that file

#### Scenario: Folder replaced by a symbolic link
- **WHEN** a folder inside an installed model is replaced by a symbolic link to a folder with the right files
- **THEN** the check fails for the files under that folder

#### Scenario: Folder that cannot be searched
- **WHEN** a folder inside an installed model loses its search permission
- **THEN** the check reports the files under it as unreadable, not missing

### Requirement: Repair of a failed install
When an installed model fails verification, Halo SHALL move its directory out of the install location before reporting the failure, and the next install SHALL download only the files that fail verification. The repaired install SHALL contain only the files the manifest lists. When the directory cannot be moved, the next install SHALL fail with a file system failure before any download.

#### Scenario: One corrupt file
- **WHEN** an installed model fails verification on one file and an install is requested
- **THEN** only that file is downloaded and the model becomes ready

#### Scenario: Unlisted files in a corrupt install
- **WHEN** a corrupt install also holds files the manifest does not list and an install is requested
- **THEN** the model becomes ready and its install directory holds none of the unlisted files

#### Scenario: Corrupt install that cannot be moved
- **WHEN** an installed model fails verification and its directory cannot be moved out of the install location
- **THEN** an install fails with a file system failure and makes no download request

#### Scenario: Install requested during a readiness check
- **WHEN** an install of a model with one corrupt file is requested while a readiness check of that model is running, or two readiness checks of it overlap before an install
- **THEN** the checks and the install never change the model's files at the same time, only the corrupt file is downloaded, and the model becomes ready

### Requirement: Disk space check
Before any download request, an install SHALL compare the bytes it still needs plus a 1 GiB margin with the space available for important use on the store's volume, and SHALL fail without downloading when the space is short.

#### Scenario: Not enough space
- **WHEN** an install needs 1.1 GB, 1 GiB of margin, and the volume has 1.5 GB available
- **THEN** the install fails with an insufficient-space failure stating both numbers and no request is made

### Requirement: Readiness state per model
The app SHALL keep, on its main actor, the readiness of every registry model: missing, downloading (bytes completed and total), verifying, ready (with the verified install directory) or failed (with the reason). Each change of state SHALL be logged under Halo's `models` log category with the model id and state, at a level that `log show` reports without extra flags and with the id, state and any failure reason readable rather than redacted, and never with secrets.

#### Scenario: Install from nothing
- **WHEN** an install of a missing model is requested and succeeds
- **THEN** its readiness goes from missing through downloading, with completed bytes rising to the total, to ready with the install directory

#### Scenario: Launch with installed models
- **WHEN** Halo launches with both onboarding models installed and intact
- **THEN** each reports verifying from the start of the check and then ready, without any network request

#### Scenario: Duplicate request
- **WHEN** an install is requested twice for the same model before the first finishes
- **THEN** only one install runs

### Requirement: Cancellation
A running install SHALL be cancellable. Cancelling SHALL keep the bytes already received and return the model's readiness to missing.

#### Scenario: Cancel mid-download
- **WHEN** an install is cancelled while a file is downloading and an install is requested later
- **THEN** readiness becomes missing at cancellation, and the later install continues from the bytes already on disk

#### Scenario: Install requested right after cancelling
- **WHEN** an install is cancelled and another install of the same model is requested before the cancelled one has stopped
- **THEN** the new install starts once the cancelled one stops, requests only the unfinished files, and the model becomes ready

### Requirement: Only the app downloads models
Model downloads SHALL run only in the `Halo.app` process. The speech and LLM services SHALL not download models, SHALL not import `HaloModels` or a `HuggingFace` module, and SHALL load models only from install directories that the store produced.

#### Scenario: Service code imports the Hub client
- **WHEN** a Swift file under `Services/` imports the Hugging Face client or the model store package
- **THEN** `make lint` fails and names the file

### Requirement: Debug install trigger
Debug builds SHALL install the onboarding set when launched with the argument `-HaloInstallOnboardingModels YES`. Release builds SHALL not contain this trigger. No other trigger SHALL start a download in this change.

#### Scenario: Debug launch with the argument
- **WHEN** a Debug build launches with `-HaloInstallOnboardingModels YES` and the models are missing
- **THEN** Parakeet Ultra is installed and then s1-mini, and the `models` log shows each reach ready

#### Scenario: Normal launch
- **WHEN** a Debug or Release build launches without the argument
- **THEN** no install starts

#### Scenario: Stored preference with the same name
- **WHEN** the user defaults of `io.github.camkeith.halo` contain `HaloInstallOnboardingModels` set to true and a Debug build launches without the argument
- **THEN** no install starts
