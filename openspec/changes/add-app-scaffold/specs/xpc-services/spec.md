# Spec Delta: xpc-services

## Purpose

Defines Halo's embedded helper processes, HaloSpeech.xpc (speech and Core ML work) and HaloLLM.xpc (MLX work): their identities, which ML runtime each may contain, and the typed request and reply contract the app uses to reach them.

## ADDED Requirements

### Requirement: Two embedded services
Halo.app SHALL embed exactly two XPC services in `Contents/XPCServices/`: `HaloSpeech.xpc` and `HaloLLM.xpc`. Their bundle identifiers SHALL be the app's bundle identifier followed by `.speech` and `.llm`, and they SHALL carry the same marketing version and build number as the app.

#### Scenario: Built bundle layout
- **WHEN** the app is built
- **THEN** `Halo.app/Contents/XPCServices/` contains exactly `HaloSpeech.xpc` and `HaloLLM.xpc`, with bundle identifiers `io.github.camkeith.halo.speech` and `io.github.camkeith.halo.llm`, and the same `CFBundleShortVersionString` and `CFBundleVersion` as `Halo.app`

### Requirement: Out-of-process execution
Each service SHALL run in its own process, started by the system when the app first connects to it, and SHALL never run inside the app's process.

#### Scenario: Reply comes from another process
- **WHEN** the app pings a service
- **THEN** the reply's process id differs from the app's process id

#### Scenario: Service starts on demand
- **WHEN** no service process is running and the app sends its first ping to the LLM service
- **THEN** the system starts `HaloLLM.xpc` and the ping succeeds

### Requirement: Typed ping contract
Each service SHALL answer a ping with a typed reply that contains its service kind (`speech` or `llm`), its marketing version, its build number and its process id. The contract SHALL be shared by the app and both services from one definition, so the two sides cannot disagree on its shape.

#### Scenario: Ping the speech service
- **WHEN** the app pings the speech service
- **THEN** the reply's kind is `speech`, its version and build equal the app's, and its process id is that of the running `HaloSpeech` process

#### Scenario: Ping the LLM service
- **WHEN** the app pings the LLM service
- **THEN** the reply's kind is `llm`, its version and build equal the app's, and its process id is that of the running `HaloLLM` process

### Requirement: Connection failures surface once
When a service cannot be reached, rejects the connection, or the connection is interrupted or invalidated before a reply arrives, the caller SHALL receive exactly one failure result for that request. A ping SHALL never complete twice and SHALL never wait forever on a dead connection.

#### Scenario: Connection rejected
- **WHEN** a ping is sent over a connection that the listener refuses
- **THEN** the caller receives a connection-failure error once, and no reply is delivered afterwards

#### Scenario: Connection lost mid-request
- **WHEN** the connection is interrupted or invalidated after the service receives a ping but before it replies
- **THEN** the caller receives a connection-failure error once instead of hanging

### Requirement: ML runtime confinement
MLX and its Metal library SHALL be linked only into `HaloLLM.xpc`, and FluidAudio only into `HaloSpeech.xpc`. The app process SHALL link neither, so a GPU or Core ML fault cannot take down the UI and only one copy of MLX exists per process.

#### Scenario: Metal library location
- **WHEN** the built app bundle is inspected
- **THEN** MLX's `default.metallib` is found inside `HaloLLM.xpc` and nowhere else in `Halo.app`, including `HaloSpeech.xpc` and the app's own `Contents/Resources`

#### Scenario: FluidAudio location
- **WHEN** the symbols of the built `Halo` and `HaloLLM` executables are listed
- **THEN** none of them belongs to FluidAudio
