# Spec Delta: xpc-services

## Purpose

Defines Halo's embedded helper processes, HaloSpeech.xpc (speech and Core ML work) and HaloLLM.xpc (MLX work): their identities, which ML runtime each may contain, and the typed request and reply contract the app uses to reach them.

## MODIFIED Requirements

### Requirement: Two embedded services
Halo.app SHALL embed exactly two XPC services in `Contents/XPCServices/`: `HaloSpeech.xpc` and `HaloLLM.xpc`. Their bundle identifiers SHALL be the app's bundle identifier followed by `.speech` and `.llm`, and they SHALL carry the same marketing version and build number as the app. The app SHALL reach each service by the name derived from its own bundle identifier at run time, so Debug and Release builds each reach their own embedded services.

#### Scenario: Built bundle layout
- **WHEN** the app is built
- **THEN** `Halo.app/Contents/XPCServices/` contains exactly `HaloSpeech.xpc` and `HaloLLM.xpc`, with bundle identifiers `io.github.camkeith.halo.dev.speech` and `io.github.camkeith.halo.dev.llm` in Debug and `io.github.camkeith.halo.speech` and `io.github.camkeith.halo.llm` in Release, and the same `CFBundleShortVersionString` and `CFBundleVersion` as `Halo.app`

#### Scenario: Debug app reaches its services
- **WHEN** the Debug app (`io.github.camkeith.halo.dev`) launches
- **THEN** both services answer the launch ping under the names `io.github.camkeith.halo.dev.speech` and `io.github.camkeith.halo.dev.llm`
