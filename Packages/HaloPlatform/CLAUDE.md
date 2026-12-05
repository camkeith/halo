# HaloPlatform

macOS integration for `Halo.app`: the permission regimes, control scope detection, System Settings deep links and requests, the health report, microphone capture and the microphone check (`add-permissions-onboarding` design.md D3 to D6, D10, D11). Hotkeys, insertion and AX context are planned here (`add-dictation`). The repository guide is the root [CLAUDE.md](../../CLAUDE.md); decisions come from [docs/research/00-synthesis.md](../../docs/research/00-synthesis.md) and `openspec/changes/add-permissions-onboarding/design.md`.

## Manifest

- `Package.swift`: swift-tools 6.2, platform macOS 26.0, product `HaloPlatform`, targets `HaloPlatform` and `HaloPlatformTests`. Warnings are errors in both targets.
- Dependencies: `HaloCore` (local path) only. Apple frameworks only otherwise; no third-party package.

`DictationSettings.speechPin` (`dictation.speechPin`) is nil for Automatic or a `SpeechEngineID`. `resetDictation()` restores the dictation defaults and leaves the login item registration alone (`add-app-settings`).

## Public types that exist today

| Type | File | Role |
|---|---|---|
| `PermissionRegime` | `Sources/HaloPlatform/PermissionRegime.swift` | `.accessibility` (26.x), `.deviceControl` (27.0 to 27.2), `.protectionOverride` (27.3 and later, and any major above 27); `init(osVersion:)`, `current`, `typingListName` (the list as macOS names it), `logCode` (D4) |
| `ControlScope` | `Sources/HaloPlatform/ControlPermission.swift` | `notGranted`, `chosenAppsOnly` (27.3 Choose Apps), `full` (D6) |
| `ControlPermission` | `Sources/HaloPlatform/ControlPermission.swift` | `targetKey` and `allApplications` (the 27.3 constants through `dlsym`, nil before 27.3), pure `scope(trusted:allAppsTrusted:)`, `liveScope()`, `allAppsTrusted()` (shared with `PermissionProbes.live`) |
| `SystemSettingsPane` | `Sources/HaloPlatform/SystemSettingsPane.swift` | `microphone`, `typing`, `inputMonitoring`, `keyboard`, `sound`: the deep link `url`, the Privacy & Security `root` fallback, `guideLines(regime:appName:)` (the D13 written path ending with "If Settings shows another page, close any open sheet."; empty for Sound), `allAppsGuideLines(appName:)`, `open()` (main actor) |
| `PermissionRequests` | `Sources/HaloPlatform/SystemSettingsPane.swift` | `@MainActor`: `microphone()` (`AVCaptureDevice.requestAccess`), `promptTyping()` (`AXIsProcessTrustedWithOptions` with prompt), `requestPostEvent()`, `requestListen()`; called only from the app's injected effects, never from a test |
| `Relaunch` | `Sources/HaloPlatform/SystemSettingsPane.swift` | `quitAndReopen()`: opens a new instance with `NSWorkspace.openApplication` (`createsNewApplicationInstance`) and terminates only after it launched (D5, K16) |
| `PermissionProbes` | `Sources/HaloPlatform/PermissionProbes.swift` | `Sendable` struct of `@MainActor` closures: microphone, input device, AX trusted, all-apps trusted, IOHID listen access, listen preflight, post preflight (launch-cached), Fn usage, secure input, pasteboard behavior; `.live`, and fakes in tests (D11) |
| `MicrophoneAccess`, `GlobeKeyAction`, `PasteboardAccess`, `SignatureKind` | `Sources/HaloPlatform/HealthReport.swift` | the health values: `granted`, `notDetermined`, `denied`, `restricted`; the Globe key action from `AppleFnUsageType` (absent is `systemDefault`); `NSPasteboard.AccessBehavior`; `certificate` or `adHoc` |
| `SystemFacts` | `Sources/HaloPlatform/HealthReport.swift` | OS version, regime and signature kind, `read()` once per process (`SecCodeCopySigningInformation`) |
| `HealthReport` | `Sources/HaloPlatform/HealthReport.swift` | `Sendable`, `Equatable`, `Codable`; `check(_:facts:)` (main actor) runs the probes once; `hotkeyReady(regime:scope:inputMonitoring:)` (the D5 rule); `logLine` (codes only: `health regime= mic= typing= hotkey= globe= secureInput= clipboard= signature=`) |
| `InputDevice` | `Sources/HaloPlatform/InputDevice.swift` | the default input's name and `isBluetooth` from CoreAudio; `current()` (nil without a device), `isBluetooth(transportType:)` (D10) |
| `MicrophoneCapture`, `MicrophoneCaptureError`, `MicrophoneCaptureEvent` | `Sources/HaloPlatform/MicrophoneCapture.swift` | `final class ... Sendable` with one `Mutex` state: `start()` (throws `noInputDevice`), `stop()`, the smoothed `level` in dBFS, `beginRecording()` (100 ms chunks of 16 kHz mono Float32, `chunkSize` 1,600) and `endRecording()`, `events` (`deviceChanged`, `noInputDevice`); pure helpers `validate(sampleRate:channelCount:)`, `rms`, `dBFS(rms:)`, `smooth`, `speechFormat`, `makeConverter(from:)`, `convert`, `flush` (D10) |
| `MicrophoneCheck` | `Sources/HaloPlatform/MicrophoneCheck.swift` | pure proof: `update(level:at:)` gives `listening`, `heard` (above -40 dBFS for 300 ms, then held) or `noSound` (5 s without a level above -60 dBFS) |

Tests (Swift Testing) in `Tests/HaloPlatformTests/`: `PermissionRegimeTests`, `ControlPermissionTests`, `SystemSettingsPaneTests`, `HealthReportTests`, `InputDeviceTests`, `MicrophoneCaptureTests`, `MicrophoneCheckTests`. They use fake probes, synthetic buffers and fixed instants; none requests a permission, opens System Settings or starts the microphone.

## Rules

- Only `Halo.app` links `HaloPlatform` (`project.yml`); the services never import it. `HaloAppTests` imports it without linking it (`link: false`), like `HaloCore` and `HaloUI`.
- Lint guard 8 (`platformConfinement`, `Scripts/lint-guards.sh`, run by `make lint`): no `Packages/*/Package.swift` other than this package's names `HaloPlatform`, and no Swift file under `Services/` imports it.
- Nonisolated by default; API that must run on the main thread is marked `@MainActor`. `NSPasteboard.accessBehavior` and `NSWorkspace` calls run on the main thread only.
- No hotkey tap and no text insertion yet: this change reads permissions, it does not use them (`add-dictation` adds both).
- Never use `CGPreflightPostEventAccess()` for a live check: macOS keeps its launch-time answer. It appears only in Diagnostics' Copy Report, labelled launch-cached (code review C12); typing capability comes from `ControlScope`.
- `MicrophoneCapture.validate(sampleRate:channelCount:)` runs before every `installTap` (a 0 Hz or 0-channel format raises an exception Swift cannot catch).
- No `@unchecked Sendable`: shared mutable state lives in a `Mutex` (D3 "Swift 6 shapes").
- No test requests a permission, opens System Settings, starts the real microphone or uses the network.
- No log line carries user content, device names, paths, bundle ids, transcript text or audio.
- Never run or suggest `tccutil`; a stale grant is handled with Quit and Reopen (D5).

## Build and test

| Command | Use |
|---|---|
| `swift test --package-path Packages/HaloPlatform` | the package tests with SwiftPM; no Xcode project needed |
| `make test` | the full suite through `xcodebuild`, including `HaloPlatformTests` |
| `make lint` | swift-format lint and the source guards |

## Planned

- (planned) The listen-only event tap, recorded shortcuts, text insertion, the per-target scope check and the microphone picker (`add-dictation`).
