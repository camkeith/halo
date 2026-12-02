# HaloCore

Pure Swift code shared by `Halo.app`, `HaloSpeech.xpc` and `HaloLLM.xpc`: the logging identity, the XPC contract, and the client and host sides of the service ping. It is the one package every process links, so it stays small and free of UI, ML and media code. The repository guide is the root [CLAUDE.md](../../CLAUDE.md); decisions come from [docs/research/00-synthesis.md](../../docs/research/00-synthesis.md).

## Manifest

- `Package.swift`: swift-tools 6.2, platform macOS 26.0, product `HaloCore`, targets `HaloCore` and `HaloCoreTests`. Warnings are errors in both targets.
- No package dependencies. Imports today: `Foundation` and `os` only.

## Public types that exist today

| Type | File | Role |
|---|---|---|
| `HaloLog` | `Sources/HaloCore/HaloLog.swift` | OSLog subsystem `io.github.camkeith.halo` and the loggers `app`, `xpc`, `ui`, `speech`, `llm` |
| `ServiceKind` | `Sources/HaloCore/ServiceContract.swift` | `.speech`, `.llm`; derives a service's bundle id from the app's (`<app id>.speech`, `<app id>.llm`) |
| `PingReply` | `Sources/HaloCore/ServiceContract.swift` | kind, version, build, process id; crosses XPC as JSON `Data` |
| `HaloServiceXPC` | `Sources/HaloCore/ServiceContract.swift` | the `@objc` protocol both services export (`ping(withReply:)`) |
| `ServiceClientError` | `Sources/HaloCore/ServiceContract.swift` | `connectionFailed`, `badReply` |
| `ServiceClient` | `Sources/HaloCore/ServiceClient.swift` | actor owning one lazily created `NSXPCConnection`; `embedded(_:)` for the app, `init(kind:endpoint:)` for tests |
| `ServiceHost` | `Sources/HaloCore/ServiceHost.swift` | `run(kind:)`, the entry point of each service's `main.swift` |
| `ServiceListenerDelegate`, `PingResponder` | `Sources/HaloCore/ServiceHost.swift` | export the responder on each accepted connection; answer a ping |
| `ServicePingCheck` | `Sources/HaloCore/ServicePingCheck.swift` | pings a list of clients concurrently and logs each round trip; the app's launch diagnostic |

Tests (Swift Testing) live in `Tests/HaloCoreTests/`: `ContractTests`, `ServiceClientTests`, `ServicePingCheckTests`, with anonymous-listener helpers in `TestListeners.swift`.

## Dependency rules

Enforced by `Scripts/lint-guards.sh`, which `make lint` runs:

- Guard 1 (`haloCoreImports`): no Swift file under `Sources/` imports AppKit, Cocoa, SwiftUI, UIKit, CoreML, any `MLX*`, FluidAudio, any `AV*`, any `CoreAudio*`, AudioToolbox, Speech, any `Metal*` or Carbon.
- Guard 2 (`haloCoreManifest`): `Package.swift` declares no `.package(` dependency.
- Guard 5 (`mlConfinement`): no file outside `Packages/HaloML` imports MLX or FluidAudio.

Further rules from the root CLAUDE.md:

- Never log transcript text, clipboard contents or keys.
- XPC contracts are typed and live here. PCM and results may cross XPC; the database key (planned, `add-local-store`) never does.
- `HaloAppTests` imports HaloCore without linking it (`link: false` in `project.yml`); its symbols come from the Halo test host. Do not add a `HaloCore.framework` (smoke check 11 fails on one).

## Build and test

| Command | Use |
|---|---|
| `make test-core` | `swift test --package-path Packages/HaloCore`; no Xcode project needed |
| `make test` | the full suite through `xcodebuild`, including `HaloCoreTests` |
| `make lint` | swift-format lint and the source guards above |
| `make format` | swift-format in place |

## Planned

- (planned) Shared models and the typed contracts for the speech and LLM engines (`add-speech-service`, `add-llm-service` in the synthesis, section 10). The ping is the only call today.
- (planned) Peer code-signing requirements on the XPC connections (`add-release-pipeline`).
