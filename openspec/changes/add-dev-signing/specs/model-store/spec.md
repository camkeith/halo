# Spec Delta: model-store

## Purpose

Defines how Halo knows which model files it needs, where it keeps them on the Mac, how it downloads and resumes them from Hugging Face, how it proves their integrity at download and before use, and how the app reports each model's readiness to the rest of Halo.

## MODIFIED Requirements

### Requirement: Debug install trigger
Debug builds SHALL install the onboarding set when launched with the argument `-HaloInstallOnboardingModels YES`. Release builds SHALL not contain this trigger. No other trigger SHALL start a download in this change.

#### Scenario: Debug launch with the argument
- **WHEN** a Debug build launches with `-HaloInstallOnboardingModels YES` and the models are missing
- **THEN** Parakeet Ultra is installed and then s1-mini, and the `models` log shows each reach ready

#### Scenario: Normal launch
- **WHEN** a Debug or Release build launches without the argument
- **THEN** no install starts

#### Scenario: Stored preference with the same name
- **WHEN** the app's own user defaults domain (`io.github.camkeith.halo.dev` in Debug) contains `HaloInstallOnboardingModels` set to true and a Debug build launches without the argument
- **THEN** no install starts
