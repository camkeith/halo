# Spec Delta: build-system

## ADDED Requirements

### Requirement: Hosted Xcode selection
GitHub-hosted jobs that build Halo SHALL run on an image that offers the major Xcode version in `.xcode-version`. The CI workflow SHALL warn and use Xcode 27.2 when the image lacks the pinned version. The release workflow SHALL fail instead.

#### Scenario: Pinned version present
- **WHEN** a hosted CI run starts on an image with the pinned Xcode
- **THEN** the run builds with it

#### Scenario: Pinned version withdrawn
- **WHEN** a hosted CI run starts on an image without the pinned Xcode
- **THEN** the run prints a warning and builds with Xcode 27.2
