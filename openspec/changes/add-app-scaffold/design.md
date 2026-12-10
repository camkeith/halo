# Design: add-app-scaffold

## Context

See `proposal.md` (Why). The repo today holds research (`docs/research/`, which the lead commits before this change merges; until then it is untracked), the Touchstone design system (`DESIGN.md`, `Design/System/tokens.json`) and the brand assets (`Design/Brand/`, lint passing 28/28 SVGs and `icon.json` 1/1, re-run 2026-12-01 with `/usr/bin/python3` 3.9.6). There is no code, no CI, no LICENSE (open question 4), and `openspec/specs/` is empty.

Decisions this design takes as given (from the lead; not reopened here):

| Decision | Source |
|---|---|
| Native Swift, Swift 6 language mode, strict concurrency; AppKit owns the lifecycle, SwiftUI views hosted in `NSHostingView`/`NSHostingController`; no Rust in v1 | `docs/research/10-architecture-language.md` section 8.1 |
| One `.regular` `Halo.app` plus two embedded XPC services: `HaloSpeech.xpc` (all Core ML / ANE models), `HaloLLM.xpc` (MLX). Stubs here answer a typed ping over `NSXPCConnection`; no models | `docs/research/gap-runtime-process-topology.md` TL;DR 1 and section 1 |
| Minimum macOS 26.0, arm64 only, macOS 27 first-class via `#available`. Dev machine macOS 26.1, Xcode 26.0.1 (Swift 6.2); the macOS 26.7.3+/27 + Xcode 27.2 path must work without restructuring | lead; `08-build-ship.md` sections 1 and 15 |
| Pins proven by a local build spike on 2026-11-30 (not part of the repo; this table is the record). Used here, exact: mlx-swift 0.31.4, FluidAudio 0.18.5. Built and ran with them in that spike and recorded as the future pins for `add-llm-service`: mlx-swift-lm 3.31.4, swift-huggingface 0.13.0, swift-transformers 1.4.0. XcodeGen 2.49.0. Build with `xcodebuild` only. Commit `xcshareddata/swiftpm/Package.resolved` | lead |
| Developer ID direct download, Hardened Runtime, no App Sandbox; ad hoc signing until a Developer ID certificate exists; bundle id `io.github.camkeith.halo` | `08-build-ship.md` section 8 |
| Touchstone: Archivo (display), SF Pro (UI), New York (machine words), Martian Mono (mono); gold only for listening and provenance | `DESIGN.md` |

Facts verified for this design on 2026-12-01 (generation, file and SDK inspection only; no `xcodebuild` or `swift build` was run, by instruction):

- XcodeGen 2.49.0 release zip `https://github.com/yonaskolb/XcodeGen/releases/download/2.49.0/xcodegen.zip` has SHA-256 `ae5598b33a19ad1e23e775d6648f97375c3529c970905f489358a21055b65e53` and unpacks to `xcodegen/bin/xcodegen` (universal binary) plus `xcodegen/share/xcodegen/SettingPresets`. A throwaway project generated from a `project.yml` shaped like the one below showed: `type: xpc-service` targets listed as app dependencies are embedded by a Copy Files phase at `$(CONTENTS_FOLDER_PATH)/XPCServices`; `- package: HaloCore/HaloCoreTests` in a scheme's test targets produces a testable reference to the package test target; a package dependency with `link: false` produces a target dependency and no Frameworks entry; a hand-placed `project.xcworkspace/xcshareddata/swiftpm/Package.resolved` survives regeneration; the `.gitignore` block in D2 tracks only that file.
- XcodeGen writes `lastKnownFileType = wrapper.icon` for `Halo.icon`. Xcode 26.0.1 defines only `folder.iconcomposer.icon` (`StandardFileTypes.xcspec`), actool's input types list only that identifier, and Swift Build resolves a file type by identifier with no extension fallback, so without a fix actool never sees the icon (build review, 2026-12-01). D2 makes the fix part of `make generate`.
- XcodeGen emits `COMBINE_HIDPI_IMAGES = YES` for every target; with it, Xcode's tiffutil step merges `halo-menubar-18.png` and `halo-menubar-18@2x.png` into one `halo-menubar-18.tiff` (build review). D9 turns it off.
- macOS 26.0 SDK: `NSXPCConnection` is not Sendable; the blocks of `remoteObjectProxyWithErrorHandler:`, `interruptionHandler` and `invalidationHandler` are not `NS_SWIFT_SENDABLE` (only the `NSXPCProxyCreating` protocol requirement is); `-activate` is preferred; `-resume` on the service listener never returns; `NSAppearance(named:)` returns nil for the four high-contrast names (they exist only for `bestMatch(from:)`); `NSBundle -imageForResource:` combines `name.png` and `name@2x.png`.
- SwiftUI in the macOS 26.0 SDK: `NSHostingController.sceneBridgingOptions` (`.title`, `.toolbars`, `.all`); `View.lineHeight(_:)` taking `AttributedString.LineHeight` (`.exact(points:)`); `Font.resolve(in:)` returning `Font.Resolved` (`ctFont`, `pointSize`, `weight`) with `EnvironmentValues.fontResolutionContext`; `Font.Weight` and `Font.TextStyle` are `Sendable`. PackageDescription 6.2 (Xcode 26.0.1): `SwiftSetting.treatAllWarnings(as:)` and `.package(url:exact:traits:)`.
- mlx-swift 0.31.4 depends only on `swift-numerics` (`from: "1.0.0"`; `swift-docc-plugin` only when an environment variable asks for docs). FluidAudio 0.18.5's `Package@swift-6.2.swift` has no dependencies and declares the traits `NemoTextProcessing` (a prebuilt Rust static library from a binary target), `TTS` and `Diarizer`, all enabled by default, and documents `traits: []` for ASR/VAD-only apps.
- Google Fonts files at `google/fonts` commit `3be84ecb1cb6f259e6766badc72d86fcb28f5232` (all four URLs in tasks 3.1 return HTTP 200 on 2026-12-01): `ofl/archivo/Archivo[wdth,wght].ttf` SHA-256 `0e094a7d3c7c4c25cf1310c4b30014f1dae9332220b1c2c88f4fa996f0b05053` (658,596 bytes), `ofl/martianmono/MartianMono[wdth,wght].ttf` SHA-256 `c3467843ec1c2574b05fbcfd7147c7bfbcf63ddca8fc2bcb9d117f1bfb1b22e7` (148,460 bytes), `ofl/archivo/OFL.txt` SHA-256 `108b4e57c9c796d3d38d0428ca7ee39de47ad93187302718d9b2d8864b9b716b`, `ofl/martianmono/OFL.txt` SHA-256 `ddafd2c3f37ef1d83ef284ca63e159befd3820850c5e9eded14ca52eee92c256`. Their `name` tables give typographic family names (ID 16) "Archivo" and "Martian Mono"; the default instances are `Archivo-SemiBold` and `MartianMono-SemiExpandedRegular`, so axes must always be set explicitly. CoreText lookup by these family names is **unverified** until the HaloUI font test runs.
- `Design/Brand/MenuBar/halo-menubar-18.png` is 18 px and `halo-menubar-18@2x.png` 36 px, both at 72 dpi, so the combined image is 18 pt without an explicit size.
- The lint patterns in D11 were run with `/usr/bin/grep -E` against probe files: each listed forbidden form matched, and `import Foundation`, `import os`, `import Synchronization`, token references, `0xff` masks and 8-digit font axis tags did not.
- GitHub's `macos-26` image (20261123.0526.1) has `/Applications/Xcode_26.0.1.app`; report 08 lists `/Applications/Xcode_27.2.app` on `xcode-27`. `xcrun swift-format --version` prints 6.2.0 on the dev machine. The Metal Toolchain component is installed on the dev machine (build 17A324).

## Goals / Non-Goals

**Goals:**
- Every structural choice a feature change would otherwise have to make (targets, packages, signing, logging, IPC contract shape, token pipeline, commands, CI) is made once here, in its smallest working form.
- The toolchain upgrade to Xcode 27.2 is a two-file change (`.xcode-version` and the `build-test` job's runner image) plus a pin-bump change, exercised ahead of time by a canary workflow.
- Nothing in the skeleton requires a model, a GPU, a network connection at run time, or a TCC grant, so CI on hosted runners covers all of it.

**Non-Goals:**
- No product behavior: no dictation, audio, hotkeys, floating bar, models, store, agent, onboarding, settings, About/Acknowledgements UI.
- The stub services only answer pings: they download, compile or load no model, read or write no model cache and open no network connection. This is a property of this change, not a spec requirement, because `add-speech-service` and `add-llm-service` change it; tasks 8.4 checks it.
- No LLM stack: mlx-swift-lm, swift-huggingface, swift-transformers and the Hugging Face bridge code arrive with `add-llm-service` (D3).
- No user data (D14).
- No release engineering: no Developer ID, notarization, DMG, Sparkle, `release.yml`, version-from-tag logic, stable dev signing (`add-dev-signing`, Migration Plan).
- No `README.md` or `CLAUDE.md` (created by the lead later; the docs guard tolerates their absence) and no `LICENSE` (open question 4).
- No abstractions for future engines (no `ASREngine`/`LLMEngine` protocols, no `ResourceCoordinator`); those arrive with the first implementation that needs them.

## Decisions

### D1. Toolchain baseline, compiler settings and the upgrade path

- `.xcode-version` = `26.0.1`. Package manifests use `// swift-tools-version: 6.2` (the highest Xcode 26.0.1 accepts; Xcode 27.x reads it unchanged). Project-wide `SWIFT_VERSION = 6.0` (Swift 6 language mode, which already implies complete concurrency checking, so `SWIFT_STRICT_CONCURRENCY` is not set). `ARCHS = arm64`, `MACOSX_DEPLOYMENT_TARGET = 26.0`.
- Warnings are errors in Halo's own code: `SWIFT_TREAT_WARNINGS_AS_ERRORS = YES` in the target settings of `Halo`, `HaloSpeech`, `HaloLLM` and `HaloAppTests`, and `swiftSettings: [.treatAllWarnings(as: .error)]` on every target (including test targets) of `HaloCore`, `HaloUI` and `HaloML`. Third-party packages keep their own settings. A warning count that starts at zero stays there only if a warning fails the build; the tasks prove it with warning probes in `HaloCore` and `HaloUI` under `swift build` and in the app target and `HaloUI` under `xcodebuild`, and check that the generated project carries the setting for all four Xcode targets (R16).
- Why not upgrade first (report 08 TL;DR 1 recommends it): the lead decided to keep the dev machine on Xcode 26.0.1 for now, and the 2026-11-30 spike proved mlx-swift 0.31.4 builds and runs on it. mlx-swift 0.31.5 and later declare tools 6.3 and cannot be resolved by Swift 6.2 (08 section 1.2, verified there), so moving the MLX pin is a separate change after the Xcode upgrade.
- Upgrade path: change `.xcode-version` to `27.2` and the `build-test` job's `runs-on` to `xcode-27`, then run `make bootstrap build smoke test`. Nothing in `project.yml` or the manifests depends on Xcode 26-only behavior. The `xcode-27-canary` workflow (D13) runs that path on pushes to `develop`, weekly and on demand, so breakage shows up before the upgrade, not during it.
- Alternatives considered: Xcode 26.4 to 26.6 (Swift 6.3) as an interim step; rejected for now because it would also force an MLX pin change and gain nothing the 27.2 move does not.

### D2. Project generation: XcodeGen, generated project not committed

- `project.yml` is the only project definition. `Halo.xcodeproj` is gitignored except its `Package.resolved`:

  ```gitignore
  Halo.xcodeproj/*
  !Halo.xcodeproj/project.xcworkspace/
  Halo.xcodeproj/project.xcworkspace/*
  !Halo.xcodeproj/project.xcworkspace/xcshareddata/
  Halo.xcodeproj/project.xcworkspace/xcshareddata/*
  !Halo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/
  Halo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/*
  !Halo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
  .spm/
  .tools/
  ```
- XcodeGen is installed by `Scripts/install-xcodegen.sh`, verified on every run so no unverified binary ever runs (scope review I7):
  - The script finds the repo with `git rev-parse --show-toplevel`, never from its own path, so a copy run from elsewhere (the tampering test in tasks 1.3) still acts on the repo.
  - It keeps the release archive at `.tools/xcodegen-2.49.0.zip`, downloading it with `curl -fsSL` (to a `.part` file, then renamed) only when absent.
  - On every run it compares the archive's SHA-256 with the constant `ae5598b3...5e53` at the top of the script. On a mismatch it prints both values, deletes the archive and `.tools/xcodegen`, and exits 1.
  - On a match it deletes `.tools/xcodegen`, re-extracts it from the verified archive, and fails unless `.tools/xcodegen/bin/xcodegen` is executable and `.tools/xcodegen/share/xcodegen/SettingPresets` is a directory. A changed archive or a changed extracted binary is therefore caught or replaced on the next run.
  - CI does not cache `.tools` (the zip is small), so a cache entry can never carry a binary into a later run. The same binary runs locally and in CI; a newer Homebrew XcodeGen cannot drift the output.
- `make generate` runs XcodeGen and then fixes the icon file type: `sed -i '' 's/lastKnownFileType = wrapper.icon;/lastKnownFileType = folder.iconcomposer.icon;/' Halo.xcodeproj/project.pbxproj`, followed by a guard that fails unless the file then contains `folder.iconcomposer.icon` and no `wrapper.icon`. This is the default from the first generation, not a fallback (build review I1); a `project.yml` comment explains it, and the XcodeGen issue is a workflow follow-up.
- Project file format stays `.pbxproj`. XcodeGen's `options.projectFileFormat: xcproj` is experimental and needs Xcode 27 (08 section 3.1); revisit after the upgrade.
- Sources use synced folders (`type: syncedFolder`) for `App/`, `Services/*/`, `AppTests/`, so adding a Swift file needs no `project.yml` edit.
- Why not commit the generated project (report 08 section 3.2 lists it as the fallback's main con): drift between `project.yml` and the `.pbxproj` would need a CI check that runs XcodeGen anyway, and `.pbxproj` merge conflicts cost more than a `make generate`. Why not the native JSON `.xcproj` (08's first choice): it needs Xcode 27.2, which the dev machine does not have. Why not Tuist: 08 section 3.2 (open mlx-swift metallib bug under Tuist).

### D3. Repository and module layout

```
project.yml  Makefile  .xcode-version  .swift-format
App/                         Halo app target (thin: lifecycle, menus, windows, status item, launch ping)
  main.swift  AppDelegate.swift  MainMenu.swift  StatusItemController.swift
  MainWindowController.swift
  Resources/Assets.xcassets/ (Contents.json + generated AccentColor.colorset)
  Halo.entitlements  Halo-Debug.entitlements
Services/HaloSpeech/         main.swift, Info.plist   (xpc-service target)
Services/HaloLLM/            main.swift, Info.plist   (xpc-service target)
AppTests/                    ServicePingTests.swift   (unit-test bundle hosted in Halo.app)
Packages/HaloCore/           pure Swift: logging, XPC contract, client, service host, ping check
Packages/HaloUI/             tokens (generated), colors, type styles, fonts (+ OFL), main window views
Packages/HaloML/             HaloLLMEngine (MLX), HaloSpeechEngine (FluidAudio)
Scripts/                     install-xcodegen.sh, gen-design.py, lint-guards.sh, smoke-check.sh, docs-check.sh
.github/workflows/           ci.yml, xcode-27-canary.yml
```

Dependency graph (arrows point at what is depended on):

```
Halo.app ──────────▶ HaloUI
   │ └─────────────▶ HaloCore
   └─ embeds ─▶ HaloSpeech.xpc ─▶ HaloCore, HaloML.HaloSpeechEngine ─▶ FluidAudio 0.18.5 (traits: [])
             └▶ HaloLLM.xpc ────▶ HaloCore, HaloML.HaloLLMEngine ───▶ MLX (mlx-swift 0.31.4) ─▶ swift-numerics
HaloAppTests (host: Halo.app) ─▶ HaloCore (build dependency only, link: false; symbols come from the host)
```

- This follows 08 section 4's direction (`HaloCore` at the bottom, ML isolated in `HaloML`) with the topology report's refinement: only `HaloLLM.xpc` links MLX, only `HaloSpeech.xpc` links FluidAudio, the app links neither. `HaloML` is one package (one place for the ML pins) with two library products so each service links only its own runtime.
- `HaloUI` does not depend on `HaloCore` yet because nothing in it needs to; the edge is added by the first change that does.
- `HaloLLMEngine` contains one file, `MLXLink.swift`: `import MLX` and a comment saying the file exists so that MLX and its Metal library are linked into `HaloLLM.xpc` and nowhere else. That proves now, without code nobody calls, the structural facts the LLM side depends on: mlx-swift compiles under `xcodebuild` in Debug, its `mlx-swift_Cmlx.bundle` with `default.metallib` lands inside `HaloLLM.xpc` (where MLX's loader looks, because the service is the main bundle of its process), and the app and the speech service stay MLX-free (smoke check 7). Running an MLX computation is left to `add-llm-service`, because hosted CI runners have no usable GPU (08 section 6.2).
- The rest of the LLM stack is not added (scope review I1): mlx-swift-lm 3.31.4, swift-huggingface 0.13.0, swift-transformers 1.4.0 and the hand-written Hugging Face bridges (which replace mlx-swift-lm's `MLXHuggingFace` macros so swift-syntax is never built) are recorded above as the future pins and approach. `add-llm-service` re-checks them first: report 08 lists swift-huggingface 1.0.1 as current, and the Xcode 27 upgrade moves mlx-swift to 0.33.x.
- `HaloSpeechEngine` contains one file, `FluidAudioLink.swift`, that imports FluidAudio and declares nothing, so the FluidAudio pin builds in its real position. FluidAudio is declared with `traits: []` (ASR and VAD only): no NeMo text-processing Rust binary (which also keeps "no Rust in v1"), no TTS or diarizer sources, less to compile in CI. `add-speech-service` and the meetings change turn on the traits they need (Diarizer for meetings). If Xcode 26.0.1 rejects `traits: []`, the argument is dropped and the fact recorded (R13).
- All library products stay automatic (static). `HaloCore` is linked by `Halo`, `HaloSpeech` and `HaloLLM`, three separate executables, so each process has one copy and there is no diamond; each `HaloML` product is linked by exactly one bundle, so there is one copy of MLX per process (08 section 2.2).
- `HaloAppTests` must not link `HaloCore` (build review B2). The test bundle is loaded into `Halo` (`BUNDLE_LOADER`), which already links it; a second static link makes Swift Build either fail ("linked as a static library by ... duplication of library code") or silently turn `HaloCore` into a dynamic framework inside `Halo.app/Contents/Frameworks`, which the XPC services cannot load. The `HaloAppTests` dependency is therefore `package: HaloCore` with `link: false`: the module is built and importable, and symbols resolve through the bundle loader (`DEAD_CODE_STRIPPING` defaults to NO in Xcode 26.0.1 and XcodeGen does not set it). Smoke check 11 and tasks 7.1 guard the outcome; the fallback is R15.
- Services and TCC: embedded XPC services are started by launchd for the app and are not separate apps or login items, and TCC attributes what they do to `Halo.app` as the responsible process (topology report). Nothing in this change uses a TCC service, so there is nothing to test yet; the first TCC-gated change adds that requirement with its test.
- Deferred modules: `HaloPlatform` (audio capture, hotkeys, text insertion, permissions, login item) to the dictation and onboarding changes; `HaloData` (SQLite store, graph) to the local-store change; `HaloAgent` (agent loop, MCP client) to the agent change; real engines in `HaloML` to the speech-service and LLM-service changes; the app-side `ResourceCoordinator` to the first change that loads a model.

### D4. App lifecycle, menus and windows

- `App/main.swift` creates `NSApplication.shared`, installs `AppDelegate`, sets `.regular` activation policy, builds the main menu (`MainMenu.swift`) and calls `run()`. No storyboard, no SwiftUI `App`.
- Main menu (scope review I9). Every command below is nil-targeted, so it travels the responder chain:
  - App menu: About Halo, Hide Halo (Command-H), Hide Others (Option-Command-H), Show All, Quit Halo (Command-Q).
  - Edit menu: Undo (Command-Z, `undo:`), Redo (Shift-Command-Z, `redo:`), separator, Cut (Command-X, `cut:`), Copy (Command-C, `copy:`), Paste (Command-V, `paste:`), Select All (Command-A, `selectAll:`). Without it, these shortcuts never reach text fields in an AppKit-lifecycle app, so the first text field would ship with paste broken.
  - View menu: Show Sidebar (Control-Command-S, `toggleSidebar:`), Enter Full Screen (Control-Command-F, `toggleFullScreen:`). DESIGN.md puts the sidebar shortcuts in the View menu.
  - Window menu: Close (Command-W, `performClose:`), Minimize (Command-M, `performMiniaturize:`), Zoom (`performZoom:`); assigned to `NSApp.windowsMenu` so AppKit lists open windows.
  - AppKit adds its own items (for example Start Dictation and Emoji & Symbols in Edit) and retitles Show/Hide Sidebar and Enter/Exit Full Screen through menu validation (on macOS 26 it also adds Show Tab Bar and Show All Tabs to View and replaces the Enter Full Screen shortcut with Globe-F); the manual check is that each listed command appears exactly once. If `toggleSidebar:` does not reach SwiftUI's split view through the responder chain, the fallback is R14.
- The app target sets `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` (SE-0466, available in Swift 6.2), because everything in it is AppKit/UI code. Packages and services keep the default (nonisolated) and use explicit isolation (08 section 4).
- `MainWindowController` (scope review I8, build review NIT on autosave):
  1. `let hosting = NSHostingController(rootView: MainWindowView())` with `hosting.sceneBridgingOptions = .all`, so SwiftUI's navigation title and toolbar, including the split view's sidebar toggle, are bridged to the AppKit window.
  2. `let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)`, then `window.contentViewController = hosting` (with `NSWindow(contentViewController:)` the bridging never happens on macOS 26.1: the title stays "Untitled" and the window has no toolbar), so the sidebar's system glass runs up under the traffic lights and the detail's ground fills under the toolbar, as in a stock SwiftUI window.
  3. `window.isReleasedWhenClosed = false` (a window created in code is released on close by default, which would break reopening it).
  4. `window.center()`, then `window.setFrameAutosaveName("HaloMainWindow")` after the content view controller is set, so a saved frame replaces the centered one and the hosting controller's size does not overwrite the restored frame.
  - No literal window size: the sizes come from the `layout.mainWindowWidth` and `layout.mainWindowHeight` tokens (R17). After the content view controller is set, `window.setContentSize` applies `HaloTokens.Layout.mainWindowWidthIdeal` by `mainWindowHeightIdeal` (1050 x 680 pt), before `center()` and the autosave name, so a saved frame still wins. The minimum is `.frame(minWidth: HaloTokens.Layout.mainWindowWidthMin, minHeight: HaloTokens.Layout.mainWindowHeightMin)` (720 x 480 pt) on the `NavigationSplitView`, not `window.contentMinSize`: the hosting controller overwrites `contentMinSize` with SwiftUI's minimum after layout (268 x 152 pt with the default sizing options, 0 x 0 with `sizingOptions = []`). SwiftUI applies that minimum below the 52 pt toolbar, so the window's `contentMinSize` reads 720 x 532 pt on macOS 26.1.
  - `applicationShouldTerminateAfterLastWindowClosed` returns false; `applicationShouldHandleReopen` shows the window.
- `MainWindowView` (in `HaloUI`) is a two-column `NavigationSplitView`. The sidebar is a `List(selection:)` with `.listStyle(.sidebar)` and one row, `Label("Home", systemImage: "house")`, selected at launch, with `navigationSplitViewColumnWidth(min: HaloTokens.Layout.sidebarMin, ideal: HaloTokens.Layout.sidebarIdeal, max: HaloTokens.Layout.sidebarMax)` (200/220/280). The detail is `EmptyStateView` with `.navigationTitle("Home")`: DESIGN.md (Layout) makes the selected item the title, so the window title reads "Home". The Home row, the title, the copy and showing the window at launch are this change's choices, not spec requirements, because onboarding and launch at login change them (scope review I2).
- `EmptyStateView`: a `VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm)` with the headline "Nothing here yet" (`.haloTextStyle(HaloTokens.Typography.titleEmpty)`, `ink`) and the sentence "Dictation and meetings arrive in later builds." (`.haloTextStyle(HaloTokens.Typography.body)`, `ink2`); `.padding(HaloTokens.Layout.contentInset)`; `.frame(idealWidth: HaloTokens.Layout.readingMeasure, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)` (DESIGN.md: nothing centered); `.background(HaloTokens.Color.ground.color)`, whose default ignores safe areas so the ground fills under the toolbar. Every color, size, inset and spacing comes from `HaloTokens` (D11 guard 3 for colors; tasks grep for numeric literals). DESIGN.md's empty state has one action; there is no feature to act on yet, so the action is omitted (known deviation).
- Conflict noted: report 10 section 8.2 sketches the main window as `NSWindow + NSSplitView`, while DESIGN.md (Layout) and the topology report specify `NavigationSplitView`. This design hosts a SwiftUI `NavigationSplitView` in an AppKit-owned window, which satisfies "AppKit owns the lifecycle" and DESIGN.md; the TextKit 2 hot surfaces from report 10 arrive later as `NSViewRepresentable` inside the detail column. Sidebar fill stays system-drawn (stock glass); DESIGN.md's sunken-under-glass treatment is left to the first sidebar change and listed as a known deviation in the PR checklist.
- `StatusItemController` creates an `NSStatusItem` (square length) whose button image is `Bundle.main.image(forResource: "halo-menubar-18")` with `isTemplate = true` and no explicit size (the 18 px and 36 px files at 72 dpi make an 18 pt image), accessibility label "Halo"; its menu has "Open Halo" and "Quit Halo". The listening variant and the full DESIGN.md menu arrive with dictation.
- Activation from Open Halo and the Dock: `showMainWindow()` calls `makeKeyAndOrderFront(nil)` and then `NSApp.activate()`. Under macOS 14+ cooperative activation, `activate()` is a request the system grants when the user's own input caused it, so a real click on the menu bar item's Open Halo is expected to activate Halo, while synthetic or scripted clicks may leave another app active; agent runs therefore cannot prove activation, and tasks 13.5 checks it by hand. The deprecated `activate(ignoringOtherApps:)` is deliberately not used: it is deprecated since macOS 14, and taking focus without the user's input is the behavior cooperative activation exists to stop.
- Alternatives: SwiftUI `App` + `MenuBarExtra` (rejected by the AppKit-lifecycle decision); `.accessory` activation policy (rejected by the topology report: `.regular` measured fine for the HUD, and onboarding needs a Dock presence).

### D5. XPC contract, client and host (all in `HaloCore`)

- One `@objc` protocol shared by both services:

  ```swift
  @objc(HaloServiceXPC) public protocol HaloServiceXPC {
      func ping(withReply reply: @escaping @Sendable (Data) -> Void)
  }
  public enum ServiceKind: String, Codable, Sendable, CaseIterable { case speech, llm }
  public struct PingReply: Codable, Sendable, Equatable {
      public var kind: ServiceKind; public var version: String; public var build: String; public var processID: Int32
  }
  ```
  The reply crosses XPC as JSON-encoded `Data`. Typed Codable structs over `Data` keep one Swift definition for both sides (no `NSSecureCoding` classes per message) and stay language-neutral, as report 10 section 8.3 asks. Later calls add methods to this protocol (or a sibling protocol per service when their surfaces diverge); bulk audio will travel as raw `Data`, not JSON.
- Service names are derived, never hard-coded: `ServiceKind.serviceName(forMainBundleIdentifier:)` returns `"<main bundle id>.speech"` / `".llm"`, and the services' `PRODUCT_BUNDLE_IDENTIFIER` is `$(HALO_BUNDLE_ID).speech` / `.llm` with `HALO_BUNDLE_ID = io.github.camkeith.halo` set once in `project.yml`. The Debug bundle id that `add-dev-signing` introduces then needs no code change.
- `public actor ServiceClient` holds a lazily created, activated `NSXPCConnection` (not Sendable in the SDK, hence an actor) and a `nonisolated let kind`. `static func embedded(_ kind: ServiceKind) -> ServiceClient` uses `NSXPCConnection(serviceName:)`; `init(kind:endpoint:)` takes an `NSXPCListenerEndpoint` for tests. `func ping() async throws -> PingReply` (build review I2):
  - Bridges the reply block and `remoteObjectProxyWithErrorHandler` through one `CheckedContinuation` and a resume-once guard `OSAllocatedUnfairLock<Bool>` (from `os`, `Sendable`, copyable). Not `Mutex`: it is `~Copyable` and cannot be captured by two escaping closures.
  - The reply block, the proxy error handler, `interruptionHandler` and `invalidationHandler` are all written `{ @Sendable ... }` and capture only Sendable values (the continuation, the lock, the kind). The SDK does not mark these blocks Sendable, so an unannotated closure written inside the actor would be inferred actor-isolated and trap with an executor check when XPC calls it on its private queue. Actor state is reached only through `Task { await self?.connectionInvalidated() }`.
  - Throws `ServiceClientError.connectionFailed(description: String)` or `.badReply(description: String)` (strings, so the error is `Sendable` and fits in a `Result`). Interruption logs; invalidation also drops the connection so the next call reconnects. The client owns its connection: an `isolated deinit` invalidates it, because an activated `NSXPCConnection` stays open after its last reference is gone (measured: a dropped client left the server side open until the client side was invalidated). A plain `deinit` cannot touch the non-Sendable connection. No retries and no timeouts beyond XPC's own failure reporting (XPC reports interrupted and invalidated connections through the error handler, which gives exactly one result).
- `public enum ServiceHost { public static func run(kind: ServiceKind) -> Never }`:
  - Reads version and build from `Bundle.main`'s Info.plist, falling back to `"unknown"` (never a force unwrap), and logs a start notice with kind, version, build and pid under the kind's own category (`HaloLog.speech` or `HaloLog.llm`).
  - Creates `let delegate = ServiceListenerDelegate(responder: PingResponder(kind:version:build:))` as a local constant: a global `let` of a non-Sendable `NSObject` is an error in Swift 6, and a local in a function that never returns lives as long as the process. Sets `NSXPCListener.service().delegate = delegate` (the property is weak) and calls `withExtendedLifetime(delegate) { listener.resume() }`, because the optimizer may otherwise end the local's lifetime before `resume()`. `resume()` never returns (SDK header); a `fatalError` after it satisfies `Never`.
  - `ServiceListenerDelegate` and `PingResponder` are `public final class ...: NSObject, ..., Sendable` with only `let` Sendable stored properties. The delegate sets `exportedInterface = NSXPCInterface(with: HaloServiceXPC.self)`, `exportedObject = responder` and activates the connection. `PingResponder` takes version and build in its initializer, so tests never depend on the test runner's Info.plist.
- Each service's `main.swift` is `import HaloCore`, `import HaloSpeechEngine` (or `HaloLLMEngine`) and `ServiceHost.run(kind: .speech)` (or `.llm`); the engine import links the engine product into the right bundle.
- Service `Info.plist` files are hand-written and contain only `XPCService` → `ServiceType = Application`; `GENERATE_INFOPLIST_FILE = YES` merges in identifiers and versions.
- Peer validation (`NSXPCConnection.setCodeSigningRequirement`, macOS 13+) is deferred until a Team ID exists: an ad hoc signature gives nothing stable to require, and embedded XPC services are only visible to their containing app's process (Apple's XPC service model; **[M]**, not re-verified here).
- Alternatives: the Swift `XPCSession` / `XPCListener` API (Codable-native, macOS 14+) was not chosen because the lead fixed `NSXPCConnection`; `NSSecureCoding` reply classes were rejected as more code per message for no benefit at this size.

### D6. Logging and this change's launch diagnostic

- `HaloCore.HaloLog`: `subsystem = "io.github.camkeith.halo"` as a constant (not derived from the bundle id, so one `log` predicate covers app, services, Debug and Release), and `Logger`s for categories `app`, `xpc`, `ui`, `speech`, `llm` (08 section 11). Each category has a user now: the services log their start notice under `speech` and `llm`, the client under `xpc`, the app delegate under `app`, and font-registration failures under `ui`. More categories are added by the changes that need them.
- `HaloCore.ServicePingCheck.run(_ clients: [ServiceClient]) async -> [ServiceKind: Result<PingReply, ServiceClientError>]` pings the given clients concurrently, measures each round trip with `ContinuousClock`, never throws, and logs `.notice` on success: `ping ok service=\(kind, privacy: .public) rtt_ms=\(ms, format: .fixed(precision: 2)) version=\(v, privacy: .public) build=\(b, privacy: .public) pid=\(pid)`; `.error` with the error description (private) and the kind (public) on failure. Living in `HaloCore`, its failure path is unit-tested without the app. Notice and error are persisted, so `log show` finds them after the fact (08 section 11).
- This change's launch diagnostic: the app delegate calls `ServicePingCheck.run` in a `Task` after the window is shown, with `ServiceClient.embedded(.speech)` and `.embedded(.llm)`. The spec only requires that a failed service call is contained and logged (app-shell). Pinging both services at every launch is this scaffold's way of proving the services work; `add-llm-service` may stop pinging `HaloLLM` at launch to keep the LLM service lazy (topology report).
- `OSSignposter` latency intervals, MetricKit and diagnostics export are deferred to the dictation and diagnostics changes.

### D7. Design tokens: generated, committed, drift-checked

- `Scripts/gen-design.py` (Python standard library only and compatible with `/usr/bin/python3` 3.9.6, matching `Design/Brand/source/lint_colors.py`) is always run as `$(PYTHON) -I` with `PYTHON ?= /usr/bin/python3` in the Makefile, so the 3.9 floor is what runs locally and in CI (where a bare `python3` is a newer Homebrew Python). It reads `Design/System/tokens.json` and writes two files.
- Output 1, `Packages/HaloUI/Sources/HaloUI/Generated/Tokens.swift`: header `// GENERATED by Scripts/gen-design.py from Design/System/tokens.json. Do not edit.`, `// swift-format-ignore-file`, `import SwiftUI`, then:
  - `public enum Face: Sendable, CaseIterable`, one case per `typography.faces` key (`archivo`, `martianMono`, `newYork`, `sfPro`), with `public var bundledFamilyName: String?` returning the face's `family` when `bundle` is true ("Archivo", "Martian Mono") and nil for system faces.
  - `public enum HaloTokens` with nested enums:
    - `Color`: all 26 `color.*` tokens as `ColorToken(light:dark:lightHC:darkHC:)` with lowercase six-digit `UInt32` literals (`0xe9edeb`) and `nil` where a token has no high-contrast value.
    - `Spacing`, `Radius` (numeric entries only) and `Layout` (numeric entries; nested min/ideal/max flattened as `sidebarMin`, `sidebarIdeal`, `sidebarMax` and so on), all `CGFloat`.
    - `Typography`: one `TypeStyle` per `typography.styles` entry, except web-only styles (a key with a `web` segment: today `display-web` and `web-body`).
  - Names: kebab-case to lowerCamelCase (`ink-2` to `ink2`, `title-empty` to `titleEmpty`); a leading digit run moves to the end (`2xl` to `xl2`). Keys are emitted in sorted order so output is deterministic.
- Hand-written types the generated values use (scope review I4):

  ```swift
  public struct ColorToken: Sendable, Equatable {
      public let light: UInt32, dark: UInt32, lightHC: UInt32?, darkHC: UInt32?
  }
  public struct TypeStyle: Sendable, Equatable {
      public let face: Face
      public let size: CGFloat
      public let lineHeight: CGFloat
      public let weight: Font.Weight?      // system faces (sfPro, newYork), from "weight"
      public let wght: CGFloat?            // bundled faces, variation axis
      public let wdth: CGFloat?            // bundled faces, variation axis
      public let tracking: CGFloat?        // em; points = tracking * size
      public let textStyle: Font.TextStyle?
  }
  ```
- Generator mapping and validation for type styles: `weight` strings map case-insensitively to `Font.Weight` statics (`ultraLight` through `black`, so `semibold` becomes `.semibold`); `textStyle` strings map to `Font.TextStyle` cases (`title3`, `headline`, `body`, `callout`, `subheadline` today) and `null` to `nil`; bundled faces must carry `wght` and `wdth` and no `weight`; system faces must carry `weight`; other style keys (`case`, `minSize`, `wdthMin`, `scaleRange`, `note`, `colors`, `webStack`) are ignored until a change needs them; an unknown face, weight or text style prints the style name and exits 1.
- Output 2, `App/Resources/Assets.xcassets/AccentColor.colorset/Contents.json`, from `color.graphite` (light and dark appearances, sRGB).
- `--check` regenerates in memory, compares byte for byte, prints each stale path, exits 1. `make lint` runs it; `make design` writes.
- Hand-written resolver in `Packages/HaloUI/Sources/HaloUI/ColorToken.swift` (build review I3):
  - A pure `public func value(for name: NSAppearance.Name) -> UInt32`: `.aqua` gives `light`, `.darkAqua` gives `dark`, `.accessibilityHighContrastAqua` gives `lightHC ?? light`, `.accessibilityHighContrastDarkAqua` gives `darkHC ?? dark`. The high-contrast fallback rule lives only here.
  - `nsColor` returns `NSColor(name: nil, dynamicProvider:)` whose provider calls `value(for: appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]) ?? .aqua)` and builds an sRGB color; `color` wraps it as SwiftUI `Color(nsColor:)`.
  - Tests exercise `value(for:)` for all four names, because `NSAppearance(named:)` returns nil for the high-contrast names, and the dynamic `NSColor` only under `.aqua` and `.darkAqua`.
  - This is the only hand-written file allowed to build a color from components (D11 guard 3).
- Colors live in code, not asset-catalog colorsets, so `swift test` can exercise them and the high-contrast rule is in one place; only the accent must be an asset (the system reads `ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME = AccentColor`).
- Why generate rather than hand-write with a comparison test: about 70 hex values plus spacing, layout and type numbers would be typed by hand, and a comparison test catches changed values but not added tokens; a generator plus byte comparison catches both with less code. `tokens.json` says DESIGN.md front matter wins on conflict; this pipeline reads only `tokens.json` (open question 5).
- The contrast test DESIGN.md asks for in CI (`contrastTests` in `tokens.json`) is deferred to its own change; it validates the token values themselves and is independent of the app skeleton.

### D8. Fonts and type styles

- Files (pinned commit and checksums in Context) go in `Packages/HaloUI/Sources/HaloUI/Resources/Fonts/` with their upstream names `Archivo[wdth,wght].ttf` and `MartianMono[wdth,wght].ttf` (DESIGN.md: unmodified official files) and licenses `OFL-Archivo.txt`, `OFL-MartianMono.txt` (both upstream files are named `OFL.txt`). `Package.swift` declares `.copy("Resources/Fonts")`, so they ship inside `HaloUI_HaloUI.bundle` in `Halo.app/Contents/Resources/` (bundle name per SwiftPM convention, **[M]**, confirmed by the smoke check).
- `HaloFonts.registerBundledFonts() throws` registers every `.ttf` in the bundle's `Fonts` folder with `CTFontManagerRegisterFontsForURL(url, .process, &error)`, treats "already registered" as success so tests and the app can both call it, and throws any other error. The app delegate calls it first thing in `applicationDidFinishLaunching` and logs a thrown error under `HaloLog.ui` (`HaloUI` cannot reach `HaloLog`).
- `HaloFonts.font(_ style: TypeStyle) -> Font` switches on `style.face` (scope review I4):
  - `archivo`, `martianMono`: an internal `ctFont(for:)` builds a `CTFontDescriptor` with the face's `bundledFamilyName` and `kCTFontVariationAttribute` = `[0x77647468 (wdth): wdth, 0x77676874 (wght): wght]`, creates the `CTFont` at `style.size` and wraps it with `Font(CTFont)`, because `Font.custom` cannot set `wdth` (DESIGN.md). Axes are always set because the files' default instances are SemiBold and SemiExpanded.
  - `sfPro`: `.system(size: style.size, weight: style.weight ?? .regular)`.
  - `newYork`: `.system(size: style.size, weight: style.weight ?? .regular, design: .serif)`.
  - A new face in `tokens.json` adds a `Face` case and breaks this exhaustive switch at compile time, which is intended.
- `extension View { func haloTextStyle(_ style: TypeStyle) -> some View }` applies `.font(HaloFonts.font(style))`, `.tracking((style.tracking ?? 0) * style.size)` and `.lineHeight(.exact(points: style.lineHeight))`. Callers never restate a size, tracking or line height.
- Tests use `Font.resolve(in: EnvironmentValues().fontResolutionContext)` to reach the resolved `CTFont`, point size and weight through the public API: Archivo `titleEmpty` carries wdth 112 and wght 560; SF Pro `body` is the system font at 13 pt, regular. If `resolve(in:)` drops the variation of a `Font(CTFont)`, the Archivo assertions move to the internal `ctFont(for:)` through `@testable import HaloUI`, and the fact is noted here.
- Bundling the fonts in `HaloUI` keeps the design system self-contained and testable with `swift test`. Listing the licenses in an About/Acknowledgements UI is deferred to the settings change; shipping the license files inside the bundle (the OFL condition) happens now.

### D9. Brand assets referenced in place

- `Design/Brand/AppIcon/Halo.icon` is a direct source of the app target with `ASSETCATALOG_COMPILER_APPICON_NAME = Halo`, and `make generate` fixes its file type (D2). `AppIcon.appiconset` is not used: per `Design/Brand/README.md`, with Xcode 26 `Halo.icon` alone covers old and new macOS, and having both makes actool ignore the icon set.
- `Design/Brand/MenuBar/halo-menubar-18.png` and `halo-menubar-18@2x.png` are direct resources of the app target (`buildPhase: resources`), loaded with `NSBundle.image(forResource:)`, which combines the 1x and 2x files. The `Halo` target sets `COMBINE_HIDPI_IMAGES = NO` (otherwise tiffutil merges the pair into `halo-menubar-18.tiff`), and defensively `STRIP_PNG_TEXT = NO` and `COMPRESS_PNG_FILES = NO` (whether the PNG copy step runs for macOS resources is unclear), so both files are copied byte for byte (build review B1); smoke check 10 compares them with `cmp` and fails if a `.tiff` appears.
- The imageset in `Design/Brand/MenuBar/HaloMenuBar.imageset` would need copying into an asset catalog, which creates a second copy to drift; referencing the PNGs avoids that. The pixel-fitted 1x PNG is used instead of the PDF so the crossing survives at 1x (Brand README, Menu bar). The 18 pt PNG pair is this change's choice; DESIGN.md plans a custom SF Symbol for the menu bar template later, which is why the spec only requires that the image comes from `Design/Brand`, referenced in place.
- `App/Resources/Assets.xcassets` therefore holds only the generated accent color.

### D10. Signing, entitlements, identifiers

| Setting | Value | Why |
|---|---|---|
| `CODE_SIGN_IDENTITY` / `CODE_SIGN_STYLE` / `DEVELOPMENT_TEAM` | `-` / `Manual` / empty | No Developer ID or Apple Development certificate on this Mac |
| `ENABLE_HARDENED_RUNTIME` | `YES` (all targets, all configs) | Catch hardened-runtime problems (for example MLX's CPU JIT, 08 section 8.3) from day one |
| `ENABLE_APP_SANDBOX` | `NO` | Distribution decision; system-wide dictation needs it off |
| `CODE_SIGN_ENTITLEMENTS` (app) | Release `App/Halo.entitlements` (empty dict); Debug `App/Halo-Debug.entitlements` with `com.apple.security.cs.disable-library-validation = true`. `CODE_SIGN_INJECT_BASE_ENTITLEMENTS = NO` for Release at project level, so Xcode does not add `com.apple.security.get-task-allow` to the Release signatures of the app and both services (measured: with the default `YES` all three carried it); Debug keeps the injection for the debugger and the hosted tests | The hosted test bundle is injected into the hardened, ad hoc signed Debug app (Swift Build re-signs the copied XCTest frameworks ad hoc); 08 section 8.4 item 5 and Sparkle's docs prescribe a Debug-only library-validation exception for this. Release never carries it, and `make lint` enforces that (D11 guard 4). `com.apple.security.device.audio-input` is added by the first change that captures audio, not now |
| Service entitlements | none | Topology report section 4: Core ML, ANE and Metal work in an XPC service under the Hardened Runtime with no entitlements (measured) |
| `HaloAppTests` | `GENERATE_INFOPLIST_FILE = YES`, `PRODUCT_BUNDLE_IDENTIFIER = $(HALO_BUNDLE_ID).tests` | Xcode's default is no Info.plist and XcodeGen adds no bundle id, and a bundle without an Info.plist cannot be signed (build review B3) |
| `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` | `0.1.0` / `1`, project level | App and services always share a version; the ping reply and smoke check 2 prove it |
| Bundle ids | `io.github.camkeith.halo`, `.speech`, `.llm` | Lead decision |

- **Bundle identifier permanence (flag).** TCC stores grants per bundle identifier and designated requirement, so changing `io.github.camkeith.halo` after users have granted Microphone, Input Monitoring or System & App Protection Override resets every one of those grants (and orphans the Sparkle feed identity and anything keyed by the id). Treat it as permanent once a build leaves this machine. Separately, ad hoc signatures have no stable designated requirement, so every rebuild loses TCC grants (08 section 8.4); harmless now (the skeleton uses no TCC service), but no TCC-gated change may land before `add-dev-signing` (Migration Plan).
- Xcode signs nested code; nothing calls `codesign --deep` to sign (verification with `--deep` is fine).
- Xcode 26.0.1 drops the runtime flag when signing ad hoc (build note "Disabling hardened runtime with ad-hoc codesigning", found by smoke check 6), so `project.yml` also sets `OTHER_CODE_SIGN_FLAGS = --options=runtime` at project level; with it all three bundles carry `runtime` and the app and both services still launch and answer pings.

### D11. Commands (`Makefile`) and lint guards

Variables: `XCODE_VERSION ?= $(shell cat .xcode-version)`, `PYTHON ?= /usr/bin/python3`, `XCODEGEN := .tools/xcodegen/bin/xcodegen`, `CONFIG ?= Debug`, `DERIVED := build/DerivedData`, `APP := $(DERIVED)/Build/Products/$(CONFIG)/Halo.app`, and

```
XCODEBUILD_FLAGS = -project Halo.xcodeproj -scheme Halo -configuration $(CONFIG) \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath $(DERIVED) \
  -clonedSourcePackagesDirPath .spm -onlyUsePackageVersionsFromResolvedFile \
  $(if $(CI),COMPILER_INDEX_STORE_ENABLE=NO)
```

GitHub Actions sets `CI=true`; the index store costs time and disk on the 3-core runner and nothing reads it there (build review I5).

| Target | Does |
|---|---|
| `bootstrap` | Fails unless `xcodebuild -version` reports `Xcode $(XCODE_VERSION)` (message shows expected and actual); installs the Metal Toolchain if `xcodebuild -showComponent MetalToolchain` is not `Status: installed`; runs `Scripts/install-xcodegen.sh`; then `generate` |
| `generate` | `$(XCODEGEN) generate --spec project.yml` (hint to run `make bootstrap` if the binary is missing), then the icon file-type fix and its guard (D2) |
| `resolve` | `xcodebuild -resolvePackageDependencies -project Halo.xcodeproj -scheme Halo -derivedDataPath $(DERIVED) -clonedSourcePackagesDirPath .spm` (no resolved-file flag: this is how pins are created or updated; the DerivedData path keeps it out of `~/Library/Developer`) |
| `build` | `xcodebuild build $(XCODEBUILD_FLAGS)` |
| `test` | `rm -rf build/Test.xcresult` then `xcodebuild test $(XCODEBUILD_FLAGS) -resultBundlePath build/Test.xcresult` |
| `test-core` | `swift test --package-path Packages/HaloCore` |
| `lint` | Runs every check below even if an earlier one fails, then exits non-zero if any failed: `xcrun swift-format lint --strict --recursive` over `App Services AppTests Packages/*/Sources Packages/*/Tests Packages/*/Package.swift` (list built with `$(wildcard ...)` so packages without `Tests` are skipped); `$(PYTHON) -I Scripts/gen-design.py --check`; `$(PYTHON) -I Design/Brand/source/lint_colors.py`; `Scripts/lint-guards.sh` |
| `format` | `xcrun swift-format format --in-place --recursive` over the same paths |
| `design` | `$(PYTHON) -I Scripts/gen-design.py` |
| `docs-check` | `Scripts/docs-check.sh` |
| `smoke` | `Scripts/smoke-check.sh $(APP)` |
| `run` | `build`, then `open $(APP)` |
| `clean` | `rm -rf build` (keeps `.spm` and `.tools`) |

`Scripts/lint-guards.sh` (bash, `set -uo pipefail`; `grep -rnE` with the ERE patterns below, which work with macOS `/usr/bin/grep`, and `/usr/bin/perl` for guard 3's whole-file match) prints `FAIL <guard>: <file>:<line>` for each hit and `ok <guard>` otherwise, and exits 1 if any guard failed:

1. **HaloCore imports**, over `*.swift` in `Packages/HaloCore/Sources`. Forbids UI, ML, media and system-integration frameworks (they belong in `HaloUI`, `HaloML` or a later `HaloPlatform`), including `import Cocoa`, `import class AppKit.NSColor` and attribute-prefixed imports:
   `^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*import[[:space:]]+((class|struct|enum|protocol|func|var|let|typealias)[[:space:]]+)?(AppKit|Cocoa|SwiftUI|UIKit|CoreML|MLX[A-Za-z]*|FluidAudio|AV[A-Za-z]*|CoreAudio[A-Za-z]*|AudioToolbox|Speech|Metal[A-Za-z]*|Carbon)([.[:space:]]|$)`
2. **HaloCore manifest**: `Packages/HaloCore/Package.swift` contains no `.package(` (HaloCore has no package dependencies).
3. **Literal colors** (scope review I3), over `*.swift` in `App/` and `Packages/HaloUI/Sources/`, excluding the drift-checked `Packages/HaloUI/Sources/HaloUI/Generated/Tokens.swift` and the resolver `Packages/HaloUI/Sources/HaloUI/ColorToken.swift`. Tests are not scanned; they compare against literal expected values on purpose. Each file is matched whole (`perl -0777`), so a call that swift-format wraps after `Color(` is still found (code review: a per-line grep missed the two-line form and the resolver itself). The Perl pattern takes any `Color(`, `NSColor(`, `CGColor(` or `Color.Resolved(` whose first label (after an optional color-space argument such as `.sRGB,`) is a component label, a six-digit hex literal with optional underscores, or `#colorLiteral`:
   `(?:NS|CG)?Color(?:\.Resolved)?\(\s*(?:\.[A-Za-z0-9]+\s*,\s*)?(?:red|white|hue|gray|cyan|colorSpace|[a-z][A-Za-z0-9_]*(?:Red|White|Hue|Gray|Cyan))\s*:|#colorLiteral|(?<![0-9A-Za-z_])0x(?:_*[0-9A-Fa-f]){6}_*(?![0-9A-Fa-f_])`
   Removing the `ColorToken.swift` exclusion makes the guard report `ColorToken.swift`, which is the canary that the pattern still matches the one real component construction.
4. **Release entitlements**: `App/Halo.entitlements` does not contain `com.apple.security.cs.disable-library-validation` (moved from the smoke check, because it is a property of a source file).
5. **ML confinement** (build-system "Module boundaries": only `HaloML` depends on ML packages): no `Packages/*/Package.swift` other than `Packages/HaloML/Package.swift` names `mlx-swift`, `ml-explore` or `FluidAudio` (case-insensitive), the `packages:` block of `project.yml` has no `url:` or `github:` (remote) entry, and no `*.swift` under `App`, `Services`, `AppTests` or `Packages` outside `Packages/HaloML` (skipping `.build`) imports an ML module:
   `^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*import[[:space:]]+((class|struct|enum|protocol|func|var|let|typealias)[[:space:]]+)?(MLX[A-Za-z]*|FluidAudio)([.[:space:]]|$)`
   Services reach ML only through `HaloML`'s engine products, which this guard allows. Smoke checks 7 and 12 still check the built bundles.

Sizes, insets and spacing have no permanent lint (a numeric-literal pattern would flag legitimate later code such as line limits); the rule is in the design-system spec, enforced in review, and checked once in tasks 3.5 and 4.4 with `grep -nE '[(:,][[:space:]]*[0-9]'` over the view and app sources.

`xcbeautify` is not used (not installed on the dev machine; raw `xcodebuild` output is acceptable). `-skipMacroValidation` and `-skipPackagePluginValidation` are not passed: nothing linked uses a macro or plugin; add them only if a build asks for trust.

### D12. Tests and the smoke check

| Suite | Runner | Covers |
|---|---|---|
| `HaloCoreTests` (Swift Testing; suites `ContractTests`, `ServiceClientTests`, `ServicePingCheckTests`) | `make test-core` and `make test` | `PingReply` JSON round trip; service-name derivation for both kinds; in-process round trip through `NSXPCListener.anonymous()` + `ServiceClient(kind:endpoint:)` + the real `ServiceListenerDelegate`; a listener whose delegate rejects connections makes `ping()` throw `connectionFailed` exactly once; a responder that invalidates the connection instead of replying makes `ping()` throw once and return (no hang; over an anonymous listener XPC reports this to the client as an interruption, so the test is named `serverInvalidationInterruptsAndThrowsInsteadOfHanging`); `ServiceClient.embedded(.llm)` in the test runner, which embeds no such service, makes XPC invalidate the client's end (error 4099, the path a missing or refused embedded service takes), so `ping()` throws `connectionFailed` and the client drops the connection (read through an internal `hasConnection` via `@testable import`; an invalidated anonymous listener was tried first and is reported as an interruption under `xcodebuild test`, so it does not reach this path reliably); releasing a client after a ping invalidates its connection (the server-side invalidation handler fires); `ServicePingCheck` with one answering and one rejecting listener returns one success and one failure without throwing |
| `HaloUITests` (Swift Testing; suites `ColorTokenTests`, `HaloFontsTests`) | `make test` (also `swift test --package-path Packages/HaloUI`) | `value(for:)`: `ground` #e9edeb under `.aqua` and #101412 under `.darkAqua`, `goldInk` #5f390d under `.accessibilityHighContrastAqua`, `ink` falls back to #e6ebe8 under `.accessibilityHighContrastDarkAqua`, `graphite` #3b413e / #6a706d; dynamic `ground.nsColor` under `.aqua` and `.darkAqua` (sRGB components rounded to 8 bits); fonts register (twice without error), both families available, `titleEmpty` resolves to Archivo with wdth 112 and wght 560, `body` resolves to the system font at 13 pt, regular |
| `HaloAppTests` (Swift Testing, XCTest bundle hosted in `Halo.app`, `TEST_HOST`/`BUNDLE_LOADER` set, `HaloCore` with `link: false`) | `make test` | Parameterized over `ServiceKind.allCases`: `ServiceClient.embedded(kind).ping()` returns the right kind, a pid different from the test host's, and version/build equal to `Bundle.main`'s; `.timeLimit(.minutes(1))` |

- Suite names are fixed so a `--filter` cannot pass vacuously: a task's verify counts only if the output has a line matching `Suite "?<name>"? passed`. There is no test of `HaloLog.subsystem` (a constant compared with itself proves nothing; the manual log check in tasks 8.4 covers the real thing).
- The app test must be hosted in `Halo.app` because embedded XPC services are only reachable from their containing app. Report 08 prefers host-less tests so permission prompts never fire; the skeleton has no prompts, and the package tests stay host-less.
- The scheme's test action lists `HaloAppTests`, `package: HaloCore/HaloCoreTests` and `package: HaloUI/HaloUITests`. No `.xctestplan` files yet; the Unit/GPU/UI plans from 08 section 5.5 arrive with the first GPU or UI-automation tests. When an XCUITest target is added it should be named `HaloUIAutomationTests`, because `HaloUITests` is now the `HaloUI` package's test target (08 section 4's tree uses that name for UI tests).
- `Scripts/smoke-check.sh <path to Halo.app>` prints `ok`/`FAIL` per check and exits non-zero on any failure:
  1. `Contents/XPCServices` contains exactly `HaloSpeech.xpc` and `HaloLLM.xpc`.
  2. Bundle ids are `io.github.camkeith.halo`, `.speech`, `.llm` (`plutil -extract CFBundleIdentifier raw`), and all three bundles have the same `CFBundleShortVersionString` and `CFBundleVersion`.
  3. `LSMinimumSystemVersion` is `26.0` in all three.
  4. `lipo -archs` prints exactly `arm64` for the three executables.
  5. `codesign --verify --strict --deep` on the app succeeds.
  6. `codesign -d --verbose=2` shows `runtime` in the flags of all three.
  7. `find ... -name default.metallib` finds at least one under `HaloLLM.xpc` and none under `HaloSpeech.xpc` or under the app outside `Contents/XPCServices`.
  8. Both `.ttf` files match the pinned SHA-256 and both `OFL-*.txt` files exist in the HaloUI resource bundle, and no other `.ttf`/`.otf` exists in the app. The script finds fonts with `-name '*.ttf'` and compares basenames; it never puts the bracketed file names in a `find -name` pattern or an unquoted glob.
  9. `Contents/Resources/Assets.car` exists and `CFBundleIconName` is `Halo`.
  10. `Contents/Resources/halo-menubar-18.png` and `halo-menubar-18@2x.png` are byte-identical (`cmp`) to `Design/Brand/MenuBar/`, and no `halo-menubar-18.tiff` exists.
  11. No `*.framework` exists inside `HaloSpeech.xpc` or `HaloLLM.xpc`, and no `HaloCore.framework` exists anywhere in `Halo.app` (build review B2).
  12. `nm -j` on the `Halo` and `HaloLLM` executables prints no symbol containing `FluidAudio` (FluidAudio confinement, scope review N3).
- Order: `make smoke` runs on the product of `make build`, before `make test` (build review I4). `make test` turns `Halo.app` into a test host (Swift Build copies XCTest frameworks and an injection library into `Contents/Frameworks` and re-signs), which is not the shippable layout. Check 11 is written so the test host's extra frameworks do not trip it, but CI and the tasks still run build, smoke, test in that order.

### D13. Lint, format, docs guard, CI

- `.swift-format`: produced with `xcrun swift-format dump-configuration`, then `lineLength` 120, `indentation` `{"spaces": 4}`, `maximumBlankLines` 1, other rules at their defaults. Generated `Tokens.swift` opts out with `// swift-format-ignore-file`.
- `Scripts/docs-check.sh [root]` (default: repo root) implements 08 section 14's three rules (every `make <target>` mentioned in `README.md`, `CLAUDE.md`, `Packages/*/CLAUDE.md` exists per `make -n`; when `CLAUDE.md` exists, it names every directory under `Packages/` and each has its own `CLAUDE.md`; when `README.md` exists, it contains `Xcode <.xcode-version>`). A mention is `make` followed by a lowercase word; a short list of English words that follow "make" in prose (`sure`, `it`, `the` and the like) is skipped. A missing `README.md` or `CLAUDE.md` prints `WARN docs-check: README.md missing` and does not fail, because the lead writes them after this change; making them mandatory is a one-line edit in the docs change. If the lead's root `CLAUDE.md` reaches `develop` before this change merges, this PR fails docs-check until the per-package `CLAUDE.md` files exist, so the docs change lands after this one or includes the three per-package files.
- `.github/workflows/ci.yml`:
  - Triggers: `pull_request` and `push` to `main` and `develop`. `permissions: contents: read`. `concurrency: { group: ci-${{ github.ref }}, cancel-in-progress: ${{ github.event_name == 'pull_request' }} }`, so a superseded pull-request run is cancelled but pushes to `main` and `develop` always finish.
  - Job `build-test` (required): `runs-on: macos-26`, `timeout-minutes: 60`. Steps: `actions/checkout` with `persist-credentials: false` (no step needs the token after checkout); one step that writes `XCODE_VERSION=$(cat .xcode-version)` and `DEVELOPER_DIR=/Applications/Xcode_$(cat .xcode-version).app/Contents/Developer` to `$GITHUB_ENV`; `actions/cache` on `.spm` keyed `spm-${{ runner.os }}-xcode${{ env.XCODE_VERSION }}-${{ hashFiles('Halo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved') }}` (per Xcode version, so another Xcode never reuses this one's prebuilts or workspace state); `make bootstrap` (includes the Metal Toolchain guard 08 section 2.3 requires); `make docs-check`; `make lint`; `make test-core`; `make build`; `make smoke`; `make test`; on failure `actions/upload-artifact` with `build/Test.xcresult`. No `.tools` cache (D2).
  - This workflow uses only GitHub-hosted runners, downloads no models and runs no GPU tests (08 sections 6.2 and 6.3). The durable rule, stated in the build-system spec, is narrower: no workflow triggered by `pull_request` or `pull_request_target` runs on a self-hosted runner. The planned `add-gpu-test-workflow` is a nightly self-hosted job, never a pull-request job.
  - Actions are pinned by full commit SHA with the release as a comment, in both workflows: `actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1`, `actions/cache@55cc8345863c7cc4c66a329aec7e433d2d1c52a9 # v6.1.0`, `actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9 # v7.0.2` (the heads of the v7, v6 and v7 major tags that report 08 section 6.4 recorded, resolved with `gh api repos/actions/<repo>/commits/<tag>` on 2026-12-01). A read-only token does not make tag pinning safe: the cache service uses its own runtime token, so a retargeted tag could write the `.spm` cache that later `develop` and `main` builds restore (code review). Bumping an action means resolving the new tag's SHA and updating both files.
  - Making `build-test` a required status check is a repository setting the owner applies; it is noted in tasks, not automated.
- `.github/workflows/xcode-27-canary.yml` (scope review N1 and I2): triggers `push` to `develop`, `schedule` weekly (`cron: '0 6 * * 1'`) and `workflow_dispatch`; never `pull_request`, so it costs no second MLX build per PR. `permissions: contents: read`. One job on `xcode-27` with `DEVELOPER_DIR=/Applications/Xcode_27.2.app/Contents/Developer`, `.spm` cache keyed with `xcode27.2`, `make bootstrap XCODE_VERSION=27.2`, `make build`, `make smoke`, `make test`. Lint is left out because swift-format's output can change with the toolchain (R10). `xcode-27` is a GitHub-hosted image (generally available 2026-10-16) that actionlint 1.7.12 does not know yet, so `.github/actionlint.yaml` lists it to silence only that unknown-label check. It is not a required check; its result informs the upgrade change, which promotes or deletes it (open question 3). It lives in this design only, not in the spec, because that change replaces it.

### D14. User data: none in this change

- The scaffold writes no user data: the app and both services create nothing under `~/Library/Application Support`, no app group container (the app has no group entitlement) and no model cache. The only state macOS keeps for it is AppKit's own: the window frame in the app's defaults (`~/Library/Preferences/io.github.camkeith.halo.plist`) and possibly saved application state.
- Where user data lives is decided in the data-layer change (`add-local-store`). The target is an app group container (`~/Library/Group Containers/<group id>/`), which macOS 15 and later protect with System Integrity Protection even for apps without the App Sandbox, once a Team ID exists to own the group (`docs/research/gap-local-data-protection.md`, TL;DR items 1 and 2 and section 3.3). A plain Application Support folder is readable by any unsandboxed same-user process, so this change does not create one as a placeholder.
- Tasks 8.4 checks that a launch creates nothing in Application Support or the Hugging Face cache.

## Risks / Trade-offs

- [R1: MLX compile time and memory on the 3-core, 7 GB hosted runner are unknown; the spike built only Release, so Debug MLX is untested anywhere] → `.spm` cache keyed per Xcode version, index store off in CI, 60-minute timeout, Debug only in CI, first CI wall-clock time recorded (tasks 11.5). If the job exceeds 45 minutes, split build-for-testing from test; do not cache DerivedData (08 section 6.4). The Metal Toolchain guard downloads about 705 MB per run when the image lacks the component; caching it with `-exportPath`/`-importComponent` (08 section 2.3) is a later optimization.
- [R2: Metal Toolchain missing or flaky on runner images (08 section 2.3)] → `make bootstrap` installs it when `-showComponent` does not say installed, on every run.
- [R3: a later XcodeGen release changes how it types `.icon` files] → the `make generate` guard fails loudly instead of producing an app without an icon; smoke check 9 is the second line.
- [R4: a hosted test bundle in a hardened, ad hoc signed app may be refused by library validation] → Debug-only `disable-library-validation` entitlement (D10). If it still fails, set `ENABLE_HARDENED_RUNTIME = NO` for the Debug configuration only and note it, as 08 section 8.4 item 5 allows.
- [R5: launchd-started XPC services in a CI runner's GUI session are assumed to work; not verified on GitHub's images] → the integration test is the proof; if it cannot run there, mark it with a Swift Testing `.enabled(if:)` trait on an env var forwarded as `TEST_RUNNER_HALO_XPC_TESTS` and keep it mandatory locally. Decide only on evidence.
- [R6: Swift 6 isolation traps around `NSXPCConnection` blocks that the SDK does not mark Sendable] → explicit `@Sendable` closures, `OSAllocatedUnfairLock`, a `Task` hop to the actor, a local delegate kept alive with `withExtendedLifetime` (D5); no `@unchecked Sendable` without a comment explaining the invariant.
- [R7: the unused-looking `import MLX`, `import FluidAudio` and engine imports could be stripped or "cleaned up" by a later contributor] → each link file carries a one-line comment stating why it exists; smoke checks 7 and 12 guard placement.
- [R8: `NSBundle.image(forResource:)` returning nil (wrong resource name or missing @2x)] → status item falls back to a text title "Halo" and logs an error; smoke check 10 covers presence.
- [R9: `Package.resolved` creation needs network (cloning mlx-swift and its submodules)] → one-time `make resolve`; CI restores `.spm` from cache.
- [R10: Xcode 27 changes swift-format output or adds warnings] → canary excludes lint; the upgrade change reformats once.
- [R11: Python 3.9 compatibility of the generator] → no `match`, no `X | Y` annotations evaluated at run time; the Makefile pins `PYTHON ?= /usr/bin/python3`.
- [R12: Fonts' typographic family names may not be what CoreText registers] → the HaloUI test asserts the family names; if CoreText reports different names, the generator's `bundledFamilyName` source and the test use what CoreText reports, and the fact is noted here.
- [R13: FluidAudio `traits: []` is unproven under Xcode 26.0.1 (the spike used the default traits)] → if resolve or build rejects it, remove the `traits:` argument, rebuild and note it here.
- [R14: `toggleSidebar:` may not reach SwiftUI's split view through the responder chain] → if the View menu item does nothing, bind `NavigationSplitView(columnVisibility:)` to a value the menu item toggles and note it here.
- [R15: the `HaloAppTests` link setup may still trip Swift Build's duplicate-static-library diagnostic, or `link: false` may not compile] → fallback: link `HaloCore` normally and set `DISABLE_DIAMOND_PROBLEM_DIAGNOSTIC = YES` on `HaloAppTests` only, accepting a duplicate HaloCore copy in the test bundle; smoke check 11 and tasks 7.1 must still pass, and the fact is noted here.
- [R16: Xcode may ignore `treatAllWarnings` for local packages] → tasks 5.5 probes it; if Xcode ignores it, package warnings are enforced only by `swift build`/`swift test` (`make test-core` covers HaloCore, tasks 3.3 covers HaloUI), and the fact is noted here.
- [R17: the first-launch window size comes from SwiftUI's ideal size and may be small] → no literal size; record it as a known deviation and request a window-size token from the design-system owner. Measured on macOS 26.1: the first-launch window is 268 x 152 pt with a detail column about 40 pt wide, because `NavigationSplitView` does not pass the detail's ideal width (by `.frame(idealWidth:)` or by `navigationSplitViewColumnWidth(ideal:)`) on to the window. Fixed: `tokens.json` gains `layout.mainWindowWidth` (min 720, ideal 1050) and `layout.mainWindowHeight` (min 480, ideal 680), applied as D4 describes; the sidebar keeps `layout.sidebar` (200/220/280). Verified on macOS 26.1 after `defaults delete io.github.camkeith.halo "NSWindow Frame HaloMainWindow"`: the first launch opens at 1050 x 680 pt (System Events), the window's `contentMinSize` is 720 x 532 pt (720 x 480 below the toolbar), the sidebar width clamps to 200 and 280 pt, and a moved and resized frame is restored after quitting.
- [R18: mlx-swift's CPU compile path (clang at run time, `dlopen`) is still built on macOS and may need hardened-runtime entitlements once MLX runs on CPU] → out of scope here (the stub never runs MLX); `add-llm-service` checks it.

## Migration Plan

Greenfield; nothing to migrate. Implement on `feature/app-scaffold`, open a PR to `develop` (git flow). Rollback is reverting the merge commit; no user data, settings or TCC state exists yet. After merge, the owner marks `build-test` as a required check on `develop` and `main`.

Later changes that build on this one (names are suggestions; order matters where stated):

- `upgrade-toolchain-xcode-27`: Xcode 27.2, mlx-swift 0.33.x pins, canary promotion.
- `add-speech-service`: real FluidAudio engine in `HaloSpeechEngine`, with the traits it needs.
- `add-llm-service`: mlx-swift-lm, swift-huggingface and swift-transformers at the recorded pins (3.31.4 / 0.13.0 / 1.4.0) or the ones the Xcode 27 upgrade forces, the Hugging Face bridges, a first MLX computation, R18; may stop pinging `HaloLLM` at launch.
- `add-model-store`.
- `add-dev-signing`: a stable self-signed local signing identity for Debug builds, so TCC grants survive rebuilds, plus the Debug bundle id (open question 1). It must land before the first change that needs a TCC permission (`add-dictation`, `add-permissions-onboarding`, or anything that captures audio).
- `add-dictation`, `add-permissions-onboarding`.
- `add-local-store`: decides where user data lives (D14).
- `add-agent-mcp`.
- `add-release-pipeline`: Developer ID, notarization, DMG, Sparkle, the peer code-signing requirement (open question 2), third-party notices (open question 4).
- `add-gpu-test-workflow`: nightly, self-hosted, never triggered by `pull_request`.
- `add-design-contrast-check` (and open question 5).
- The lead's README/CLAUDE.md docs change (see the docs-check note in D13).

## Open Questions

1. **Debug bundle id.** Report 08 section 8.4 recommends a separate Debug id (for example `io.github.camkeith.halo.dev`) so dev and release builds keep separate TCC rows and preferences. With ad hoc signing it changes nothing today. Recommendation: decide it in `add-dev-signing`; the derived service names (D5) make it a build-setting change only.
2. **Peer code-signing requirement on the XPC connections.** Recommendation: add `setCodeSigningRequirement` on both ends in `add-release-pipeline`, once a Team ID exists.
3. **Canary promotion.** Recommendation: when `.xcode-version` moves to 27.2, the `build-test` job moves to the `xcode-27` image and the canary workflow is deleted (or retargeted at the next Xcode beta).
4. **License.** The repository has no LICENSE, so the public code is all rights reserved until the owner picks one; this change does not add one. When the owner decides, the LICENSE lands at the root, and `add-release-pipeline` adds the third-party notices (Apache-2.0 NOTICE text from the Swift dependencies, the OFL listing DESIGN.md asks for in About). The About panel's copyright line waits for the same decision. Resolved 2026-12-07 by `add-license`: Halo's own code is under the PolyForm Small Business License 1.0.0 (LICENSE at the root, plain words in LICENSING.md); Settings › About names it, and third-party notice files stay with `add-release-pipeline`.
5. **DESIGN.md versus tokens.json.** `tokens.json` says DESIGN.md front matter wins on conflict, but this pipeline reads only `tokens.json`; the two agree today (2026-12-01). A comparison of their hex colors could join `gen-design.py --check` in `add-design-contrast-check`.
