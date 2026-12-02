# Spec Delta: model-store

## Purpose

Defines how Halo knows which model files it needs, where it keeps them on the Mac, how it downloads and resumes them from Hugging Face, how it proves their integrity at download and before use, and how the app reports each model's readiness to the rest of Halo.

## ADDED Requirements

### Requirement: English fallback model entry
The registry SHALL contain Parakeet TDT v2 Core ML (`FluidInference/parakeet-tdt-0.6b-v2-coreml` at `ee09c569f73759e6d44c9bd16766f477b2b36d39`, 21 files, 464,413,247 bytes, CC-BY-4.0, attributed to NVIDIA with the Core ML conversion by FluidInference). It SHALL be tracked for readiness like every registry model and SHALL NOT be part of the onboarding set, which stays Parakeet Ultra then s1-mini.

#### Scenario: v2 is pinned but not onboarded
- **WHEN** the registry is read
- **THEN** the full model list ends with the v2 entry with the repository, commit, file count and byte total above, and the onboarding set still lists only Parakeet Ultra and s1-mini

#### Scenario: Readiness for v2
- **WHEN** the app refreshes readiness on a Mac where v2 was never installed
- **THEN** v2 reads `missing` and no download starts

### Requirement: Services verify before loading
A service that loads a registry model SHALL compute the model's install directory from the shared store location and verify every manifest file with the shared verifier in its own process before loading it, and SHALL never load a model from a path it received from another process.

#### Scenario: Verification in the service
- **WHEN** the speech service loads Parakeet Ultra
- **THEN** it verifies the install directory's files against the registry first, and a verification failure leaves the model unloaded
