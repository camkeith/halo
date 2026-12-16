# 08. Build, test, CI, signing and distribution

Research date: 2026-11-30. Scope: how to structure, build, test and ship Halo, a native macOS SwiftUI app (Apple silicon) that depends on mlx-swift, CoreML-based packages and other SwiftPM packages, distributed directly (Developer ID), with Sparkle updates.

Confidence tags: **[H]** high (primary source read or verified locally), **[M]** medium (credible secondary source, or primary source with gaps), **[L]** low (inference, anecdote, or unverified). "Verified locally" means a command was run on the dev machine (M4 Max, macOS 26.1, Xcode 26.0.1) on 2026-11-30.

Licenses of projects mentioned are noted where relevant. VoiceInk (GPL-3.0) was studied for its configuration choices only; no code is reproduced.

---

## 0. TL;DR: decisions this report recommends

1. **Upgrade the toolchain before writing code.** The dev machine (macOS 26.1, Xcode 26.0.1, Swift 6.2) cannot resolve current mlx-swift: mlx-swift has required `swift-tools-version: 6.3` since 0.31.5 (2026-06-30), and Swift 6.2 rejects that (verified locally). Install macOS Tahoe 26.7.3 (offered by `softwareupdate` on this machine today), then Xcode 27.2 (27B52, released 2026-10-29, Swift 6.4, requires macOS 26.6+), then run `xcodebuild -downloadComponent MetalToolchain` (the Metal toolchain is **not installed** on this machine; verified). **[H]**
2. **Build the app with Xcode / `xcodebuild`, never with plain `swift build`.** The claim "mlx-swift's Metal shaders cannot be built by `swift build`" was true for every Swift through 6.3. With Swift 6.4 (2026-09-15) SwiftPM defaults to Swift Build, which does compile the `.metal` files when the Metal toolchain is installed, but `swift test` still cannot find the resulting `default.metallib` at runtime (mlx-swift issue #460, open). Apps built by Xcode are unaffected. **[H/M]**
3. **Project format: a thin, hand-maintained Xcode project in Xcode 27.2's new JSON `.xcproj` format, with buildable (synchronized) folders, plus local Swift packages that hold almost all code.** XcodeGen 2.49.0 is the fallback if you want a generated project; Tuist is not recommended for this app (extra machinery, and an open mlx-swift bug about the metallib bundle under Tuist). Pure SwiftPM is not viable for a signed, Sparkle-updated `.app`. **[M]**
4. **Split packages by dependency weight, not only by domain**: a pure-Swift `HaloCore` package that tests in seconds with `swift test`, a `HaloML` package that owns every MLX / CoreML import and is tested through `xcodebuild`, and feature/platform packages in between. **[M]**
5. **Swift Testing for all unit and integration tests; XCTest only for UI tests (XCUIAutomation) and XCTest performance metrics.** This is Apple's own guidance. **[H]**
6. **CI: GitHub Actions `xcode-27` standard runners (free for this public repo) for lint, build, unit, snapshot and UI tests; never run MLX GPU or model tests there** (3-core M1 VM, 7 GB RAM, paravirtual GPU). Run GPU/model integration tests on the M4 Max as a self-hosted runner, triggered only by `schedule` / `workflow_dispatch` / pushes to `main`, never by `pull_request` (the repo is public). **[H/M]**
7. **Distribution: Developer ID + hardened runtime, not App Store, not sandboxed.** Entitlements: `com.apple.security.device.audio-input`, `com.apple.security.automation.apple-events` (only if Apple Events are actually sent). No network entitlement is needed when not sandboxed. Accessibility and Input Monitoring are TCC grants, not entitlements. **[H]**
8. **Stable signing in development**: sign Debug builds with an Apple Development certificate (never "Sign to Run Locally" / ad hoc) and use a separate bundle ID for Debug, so TCC grants (mic, Accessibility, Input Monitoring) survive rebuilds. **[H]**
9. **Release pipeline**: `xcodebuild archive` → export Developer ID → `notarytool` (App Store Connect API key) → staple app → DMG → sign DMG → notarize DMG → staple DMG → Sparkle `generate_appcast --ed-key-file -` → GitHub Release + appcast on GitHub Pages. Sparkle 2.10.1 (2026-10-25), EdDSA. **[H]**
10. **Models are downloaded on first run, never bundled** (GB-scale; would bloat every DMG, every update and notarization upload). Pin each default model to a Hugging Face commit SHA and verify sizes/SHA-256 from the Hub API. **[M]**
11. **Diagnostics without a cloud**: `os.Logger` with privacy-safe interpolation, `OSSignposter` for latency, MetricKit (new `MetricManager` API on macOS 27, `MXMetricManager` before that), plus reading the app's own `.ips` crash reports; a user-initiated "Export diagnostics" bundle. **[M]**
12. **Docs that stay current** (user requirement): `CLAUDE.md` (agent-facing, under 200 lines, per-package nested `CLAUDE.md` files) and `README.md` (human-facing) both reference `make` targets instead of raw commands, and a CI `docs-check` job fails when docs mention a missing target or omit a package. **[M]**

---

## 1. Toolchain baseline as of 2026-11-30

### 1.1 Current Apple toolchain releases

| Release | Build | Date | Swift | Host requirement | Source |
|---|---|---|---|---|---|
| Xcode 26.0.1 (on dev machine) | 17A400 | 2025 | 6.2 | | verified locally |
| Xcode 26.4 | 17E192 | 2026-03-24 | 6.3 | macOS 26.2+ | [Xcode 26.4 RN](https://developer.apple.com/documentation/xcode-release-notes/xcode-26_4-release-notes) |
| Xcode 26.5 | 17F42 | 2026-05-11 | 6.3 | macOS 26.2+ | [Apple releases RSS](https://developer.apple.com/news/releases/rss/releases.rss) |
| Xcode 26.6 | 17F113 | 2026-06-25 | 6.3 | macOS 26.2+ | [Xcode 26.6 RN](https://developer.apple.com/documentation/xcode-release-notes/xcode-26_6-release-notes) |
| Xcode 27 | 27A266a | 2026-09-14 | 6.4 | macOS 26.6+ | [Xcode 27 RN](https://developer.apple.com/documentation/xcode-release-notes/xcode-27-release-notes) |
| Xcode 27.1 | 27A9275 | 2026-10-15 | 6.4 | macOS 26.6+ | [Xcode 27.1 RN](https://developer.apple.com/documentation/xcode-release-notes/xcode-27_1-release-notes) |
| **Xcode 27.2** | 27B52 | 2026-10-29 | 6.4 | macOS 26.6+ | [Xcode 27.2 RN](https://developer.apple.com/documentation/xcode-release-notes/xcode-27_2-release-notes) |
| Xcode 27.3 beta 2 | 27C5035i | 2026-11-16 | | | RSS |
| Swift 6.4 | | 2026-09-15 | | | [swift.org](https://www.swift.org/blog/swift-6.4-released/) |
| macOS 27.2.1 | 26B131 | 2026-11-09 | | | RSS |
| macOS Tahoe 26.7.3 | 25G342 | offered today | | | `softwareupdate --list` (verified locally) |

All rows **[H]** (Apple release notes and the Apple developer releases RSS feed, read 2026-11-30).

Facts about Xcode 27 that affect Halo:
- Xcode 27 installs and runs only on Apple silicon. Targets with a deployment target of macOS 27.0+ no longer build x86_64 by default (`ARCHS_STANDARD`). Halo is Apple-silicon-only anyway (MLX), so set `ARCHS = arm64` explicitly. **[H]** ([Xcode 27 RN, "Intel Deprecation"](https://developer.apple.com/documentation/xcode-release-notes/xcode-27-release-notes))
- The `ld64` linker and `-ld_classic` are removed. **[H]** (same source)
- The Swift dependency scanner now errors if two module maps visible to one scan declare the same Clang module name. Watch for this with vendored C/C++ code. **[H]** (same source)
- Xcode 27.2 makes a JSON project file (`project.xcproj`) the default for new projects (section 3). **[H]**
- Swift 6.4 makes Swift Build the default SwiftPM build system ("`swift build`, `swift test`, `swift run` now use Swift Build"; `--build-system native` restores the old one). **[H]** ([Swift 6.4 released](https://www.swift.org/blog/swift-6.4-released/))
- Xcode exposes an MCP server for external agents: `claude mcp add --transport stdio xcode -- xcrun mcpbridge`. Introduced in the Xcode 26.3 cycle; **not present** in the dev machine's Xcode 26.0.1 (verified: `xcrun --find mcpbridge` fails). Apple's doc explicitly suggests putting Xcode/project hints into `CLAUDE.md` or `AGENTS.md`. **[H]** ([Apple: Giving external agents access to Xcode](https://developer.apple.com/documentation/xcode/giving-external-agents-access-to-xcode))

### 1.2 What is wrong with the dev machine today (verified locally)

```
$ sw_vers                 -> macOS 26.1 (25B78)
$ xcodebuild -version     -> Xcode 26.0.1 (17A400)
$ swift --version         -> Swift 6.2 (swiftlang-6.2.0.19.9)
$ xcodebuild -showComponent MetalToolchain   -> Status: uninstalled
$ xcrun metal --version   -> error: cannot execute tool 'metal' due to missing Metal Toolchain;
                             use: xcodebuild -downloadComponent MetalToolchain
$ swift package describe  (on a scratch package declaring tools 6.3)
  -> error: package is using Swift tools version 6.3.0 but the installed version is 6.2.0
```

Consequences:
- mlx-swift moved to `// swift-tools-version: 6.3;(experimentalCGen)` in **0.31.5 (2026-06-30)**; 0.32.x and **0.33.0 (2026-10-27, latest)** keep it. 0.31.4 (2026-06-01) and earlier used 5.12. **[H]** (read `Package.swift` at each tag via `gh api`)
- mlx-swift-lm **3.33.0 (2026-11-17)** depends on `mlx-swift .upToNextMinor(from: "0.33.0")`, so it needs Swift 6.3+ as well. **[H]**
- The maintainer intends to move mlx-swift to tools 6.4 "in January" (2027), which would require Xcode 27. **[H]** ([mlx-swift #500 comment, 2026-10-27](https://github.com/ml-explore/mlx-swift/issues/500))
- Xcode 26.4+ needs macOS 26.2+, Xcode 27.x needs macOS 26.6+. The machine is on 26.1, so the OS update comes first.

**Recommended upgrade path** (do this once, then pin it in docs and CI):
1. `softwareupdate` to macOS Tahoe 26.7.3 (stays on Tahoe, satisfies Xcode 27's 26.6 minimum). Moving to macOS 27.2.1 is also fine but not required.
2. Install Xcode 27.2 (App Store, or `xcodes install 27.2`; xcodes 2.2.1, 2026-11-24, MIT).
3. `sudo xcode-select -s /Applications/Xcode-27.2.app` then `xcodebuild -runFirstLaunch` and `xcodebuild -downloadComponent MetalToolchain`.
4. Record the pinned version in a `.xcode-version` file (`27.2`) that CI and the README both read.

---

## 2. mlx-swift and `swift build`: verified status

### 2.1 The claim, by toolchain

| Toolchain | Does `swift build` compile mlx-swift's `.metal` kernels? | Does code run? | Evidence |
|---|---|---|---|
| Swift 5.x to 6.3 (native SwiftPM build system) | **No.** SwiftPM treats `.metal` as resources and never runs the Metal compiler. Build "succeeds". | No: first GPU op aborts with `MLX error: Failed to load the default metallib. library not found` | mlx-swift README ("SwiftPM (command line) cannot build the Metal shaders so the ultimate build has to be done via Xcode"); maintainer comment on [#349](https://github.com/ml-explore/mlx-swift/issues/349) (2026-02). **[H]** |
| Swift 6.4 (Xcode 27.x), default `--build-system swiftbuild` | **Yes**, if the Metal Toolchain component is installed. SwiftPM passes the downloadable Metal toolchain to Swift Build ([SwiftPM PR #9434](https://github.com/swiftlang/swift-package-manager/pull/9434), merged 2025-12-06; [PR #10168](https://github.com/swiftlang/swift-package-manager/pull/10168), merged 2026-06-05). | `swift run` executables: yes ([#488](https://github.com/ml-explore/mlx-swift/issues/488) reporter). `swift test`: **no**, aborts the whole test process because MLX's metallib search never looks inside the `.xctest` bundle when tests run under `swiftpm-testing-helper`. | Apple's Joe Heck on [#460](https://github.com/ml-explore/mlx-swift/issues/460) (2026-09-17): Swift Build "*does* build the metal kernels by default"; #460 itself (opened 2026-08-23, still open) shows `default.metallib` present at `<Tests>.xctest/Contents/Resources/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib` but unresolved. **[H/M]** |
| Swift 6.4 with Command Line Tools only (no Xcode) | **No.** The Metal compiler ships only as an Xcode component; `xcrun --find metal` fails under CLT. | No | [#500](https://github.com/ml-explore/mlx-swift/issues/500) discussion (2026-10/11). **[M]** |
| `xcodebuild` (any recent Xcode) on the package scheme or an app | **Yes** | Yes, including `xcodebuild test` | mlx-swift README "xcodebuild" section; mlx-swift-lm's CI uses `xcodebuild test` on a self-hosted Mac. **[H]** |

Also verified: mlx-swift's `Package.swift` (0.33.0) excludes `mlx/mlx/backend/metal/kernels` from in-place compilation and ships pre-generated kernel sources under `Source/Cmlx/mlx-generated/metal/*.metal` (14 files), with `METAL_PATH="default.metallib"` and `SWIFTPM_BUNDLE="mlx-swift_Cmlx"`. **[H]**

### 2.2 Workarounds and their status

| Workaround | Status | Use in Halo |
|---|---|---|
| Build and test through Xcode / `xcodebuild` | Official, works | **Default** for the app and for every test that touches MLX |
| `GPU.metallib = URL(...)` override (public API added in mlx-swift **0.32.2**, 2026-09-28; absent in 0.31.6) | Shipped; maintainer says the override "still wins if set" | Optional: in a Swift Testing suite setup, point it at the metallib inside the test bundle to make `swift test` work under Swift 6.4. Untested by me. **[M]** |
| Runtime-compiled kernels trait (no Metal toolchain needed) | Proof of concept in a fork (`MaquinaTech/mlx-swift` branch `runtime-kernels-trait`), discussed in #500; **not upstream** | Do not depend on it |
| Custom build-tool plugin that runs `metal` | Discussed in #263/#313; maintainer not convinced | Do not use |
| Build mlx-swift as a framework from `xcode/MLX.xcodeproj` | Supported, for the "two copies of MLX" problem | Not needed if only the app target links MLX |

**Implication for Halo** [H]: the app is built by Xcode, so the Metal limitation only constrains *tests* and *command-line tools*. Put all MLX-touching code in one package (`HaloML`) and test it via `xcodebuild test`; keep everything else free of MLX so it can be tested with `swift test`. MLX itself warns that linking MLX into both an app and a separate dynamic framework produces two copies in one process ([README, "XCode (2)"](https://github.com/ml-explore/mlx-swift#xcode-2)); keep all local packages as static libraries linked only by the app target.

### 2.3 Metal Toolchain on CI

On GitHub's images the Metal Toolchain component has repeatedly been missing or flaky ([runner-images #13014](https://github.com/actions/runner-images/issues/13014), open since 2025-09; [#14548](https://github.com/actions/runner-images/issues/14548) "Metal Toolchain is missing on xcode-27", 2026-08, users report downloading it on every build; [#14013](https://github.com/actions/runner-images/issues/14013)). **[H]** Always add a guard step:

```bash
if ! xcodebuild -showComponent MetalToolchain | grep -q 'Status: installed'; then
  xcodebuild -downloadComponent MetalToolchain
fi
```

`xcodebuild -downloadComponent MetalToolchain -exportPath <dir>` and `xcodebuild -importComponent MetalToolchain -importPath <bundle>` exist (verified in `xcodebuild -help`), so the component can in principle be cached as an artifact and imported instead of downloaded. **[M]** (flags verified; caching flow not tested)

---

## 3. Project generation: Xcode project vs XcodeGen vs Tuist vs pure SwiftPM

### 3.1 What changed in 2026

- **Xcode 27.2 JSON project format.** "In Xcode 27.2 and later, the default project configuration file is a smaller, hierarchical, self-describing JSON file with a `.xcproj` extension. Xcode 27 and later supports both file formats." Apple says it makes diffs match your actions, makes merge conflicts less likely, and is "easier for coding intelligence agents to edit". Switch in the File inspector (Project Format: JSON). **[H]** ([Apple doc](https://developer.apple.com/documentation/xcode/updating-your-xcode-project-configuration-file-format))
- **Open-source model of that format:** [apple/xcode-project-format](https://github.com/apple/xcode-project-format) (Apache-2.0, repo created 2026-09-15, v0.1.0) with the `xcprojformatter` CLI. **[H]**
- **XcodeGen 2.48.0 (2026-11-19)** added *experimental* `options.projectFileFormat: xcproj`; **2.49.0 (2026-11-25)** warns on unknown spec keys. 2.47.0 (2026-11-17) fixed several generated-project shapes that "Xcode 27.2 refuses to open". MIT. **[H]** ([releases](https://github.com/yonaskolb/XcodeGen/releases))
- **Buildable folders** (file-system-synchronized groups, Xcode 16+) mean adding a Swift file no longer edits the project file at all. **[H]** (well established; XcodeGen exposes them as `syncedFolder`)
- **Tuist** CLI 4.218.7 (2026-11-30); CLI is MIT, server code MPL-2.0 ([LICENSE.md](https://github.com/tuist/tuist/blob/main/LICENSE.md)). Open mlx-swift issue [#349](https://github.com/ml-explore/mlx-swift/issues/349) (2026-02-01): "default.metallib bundle missing when using Tuist (SwiftPM bundle not emitted)". **[H]**

### 3.2 Comparison

| Option | Pros | Cons for Halo | Verdict |
|---|---|---|---|
| **Native Xcode project, JSON `.xcproj`, buildable folders, local packages** | Zero extra tools; Apple-supported; reviewable JSON; agents can edit it; MLX/CoreML/Metal/asset catalogs/entitlements/Sparkle embedding all "just work" | Needs Xcode 27+ for everyone and CI (fine: `xcode-27` runner); format is 1 month old, tooling still young | **Recommended** **[M]** |
| XcodeGen (`project.yml`, gitignored `.xcodeproj`) | Mature, deterministic, YAML is very agent-friendly, no merge conflicts | Extra tool and a `make bootstrap` step people forget; xcproj output experimental; occasional lag behind new Xcode formats (see 2.47 fixes) | Good fallback **[M]** |
| Tuist | Module graph, caching, selective tests | Heavy for a 1-app repo; its SPM integration path has an open metallib bug with mlx-swift; caching features lean on Tuist server | Not recommended **[M]** |
| Pure SwiftPM (`swift build` + hand-made `.app`) | One manifest | No asset catalogs/entitlements/Info.plist/signing/Sparkle embedding without custom scripts; MLX tests break under `swift test` (section 2) | Not viable for a shipped app **[H]** |

Rule of thumb: the app target stays thin (entry point, composition root, resources, entitlements, Info.plist). Everything else is a local package, so the project file rarely changes regardless of format.

---

## 4. Recommended repository and module layout

```
halo/
├─ CLAUDE.md                    # agent-facing, <200 lines, imports nothing heavy
├─ README.md                    # human-facing
├─ Makefile                     # single source of truth for every command
├─ .xcode-version               # "27.2"
├─ .swift-format                # formatter + linter config
├─ Halo.xcodeproj/              # thin shell; project.xcproj (JSON) on Xcode 27.2+
├─ App/                         # buildable folder -> "Halo" app target
│  ├─ HaloApp.swift, AppDelegate.swift
│  ├─ Composition/              # wires concrete engines into protocols (DI root)
│  ├─ Resources/                # Assets.xcassets, AppIcon (.icon), Localizable.xcstrings
│  ├─ Info.plist
│  ├─ Halo.entitlements         # Release
│  └─ Halo-Debug.entitlements   # Debug (may add get-task-allow implicitly via Xcode)
├─ Packages/
│  ├─ HaloCore/                 # pure Swift: models, protocols (ASREngine, LLMEngine,
│  │  ├─ CLAUDE.md              #   Tool, GraphStore, ModelStore), text utils.
│  │  ├─ Package.swift          #   No AppKit, no MLX, no CoreML. `swift test` in seconds.
│  │  └─ Sources/…, Tests/…
│  ├─ HaloPlatform/             # macOS integration: audio capture, system-audio tap,
│  │                            #   hotkeys, text insertion (AX/CGEvent), permissions, login item
│  ├─ HaloData/                 # persistence, context graph store, migrations
│  ├─ HaloAgent/                # agent loop, tool registry, MCP client
│  ├─ HaloML/                   # ONLY place that imports MLX / CoreML / FluidAudio /
│  │                            #   swift-huggingface: ASR + LLM + embedding backends, downloads
│  └─ HaloUI/                   # design system + feature views + view models; previews and
│                               #   snapshot tests run against fakes from HaloCore
├─ HaloUITests/                 # XCTest UI test target
├─ TestPlans/                   # Unit.xctestplan, GPU.xctestplan, UI.xctestplan
├─ Scripts/                     # ci/*.sh, release/*.sh (archive, notarize, dmg, appcast), docs-check.sh
├─ .github/workflows/           # ci.yml, nightly-gpu.yml, release.yml
└─ docs/                        # research/, architecture/, decisions/ (ADRs)
```

Principles (all **[M]**, design judgment backed by the facts above):
- **Dependency direction**: `HaloCore` ← {`HaloPlatform`, `HaloData`, `HaloAgent`, `HaloML`} ← `HaloUI` ← App. Feature/UI code depends on protocols in `HaloCore`; the App's composition root injects concrete MLX/CoreML/AX implementations. This is what makes UI snapshot tests and most logic tests independent of models and permissions.
- **Package boundaries follow test speed.** Whatever imports MLX goes in `HaloML` and is tested via `xcodebuild`; `HaloCore` must stay buildable with `swift test` (and even on Linux) so the fast loop stays fast. Running `swift test` at a package root builds every target in that package, so mixing MLX into a fast package defeats the purpose.
- **Static linking, one MLX copy**: leave library products as automatic (static in Xcode); only the app target links `HaloML`. If a separate helper process (XPC service or login item) also needs MLX, that is a separate process and fine.
- **CoreML models are not package resources.** Xcode compiles `.mlmodel`/`.mlpackage` into `.mlmodelc` for app targets, but the native `swift build` does not; FluidAudio sidesteps this by downloading precompiled models from Hugging Face. Download compiled models (or call `MLModel.compileModel(at:)` at runtime). **[M]**
- **Concurrency**: Swift 6 language mode everywhere. Xcode 26+ app templates default the app target to MainActor isolation (SE-0466); keep packages at the default `nonisolated` and use explicit actors for engines. Reports conflict on whether SwiftPM honors `.defaultIsolation(MainActor.self)` in all cases, so test before relying on it for `HaloUI`. **[M]** ([SE-0466 forum threads](https://forums.swift.org/t/what-is-the-default-isolation-mode-for-swift-packages-6-2/80453))
- **Deployment target**: an open question (section 15). macOS 26.0 is a reasonable floor; gate macOS 27-only APIs (new MetricKit `MetricManager`, Core AI) with `#available`.

---

## 5. Testing strategy

### 5.1 Swift Testing vs XCTest (2026)

| Need | Framework | Notes |
|---|---|---|
| Unit and integration tests | **Swift Testing** (`@Test`, `#expect`, `#require`, parameterized tests, tags, traits such as `.enabled(if:)`, `.serialized`, `.timeLimit`) | Apple: "Consider using Swift Testing for new unit test development" **[H]** ([XCTest doc](https://developer.apple.com/documentation/xctest)) |
| UI tests | **XCTest + XCUIAutomation** (`XCUIApplication`) | Apple: "Continue to use XCTest for user interface tests and Performance Tests" **[H]** (same) |
| Performance regression (`measure(metrics:)`) | XCTest | Same |
| Mixed targets | Allowed; "don't mix API from the two frameworks in the same test" | Swift 6.4 / Xcode 27 adds interop: `XCTAssert` inside Swift Testing and `#expect` inside XCTest now record issues, controllable per test plan **[H]** ([Swift 6.4](https://www.swift.org/blog/swift-6.4-released/), [Xcode 27 RN Testing](https://developer.apple.com/documentation/xcode-release-notes/xcode-27-release-notes)) |

Other 2026 testing facts: Swift 6.4 adds `swift test --maximum-repetitions/--repeat-until`, a failure summary, `CustomTestReflectable`, and `Transferable` attachments **[H]**. Xcode 27 lets test plans choose how UI tests react to target-app crashes (off / warning / failure / fatal) **[H]**. swift-testing tag `swift-6.4.3-RELEASE` is dated 2026-11-20 **[H]**.

### 5.2 Test pyramid for Halo

| Layer | Where | Runner | Notes |
|---|---|---|---|
| Pure logic (text post-processing, hotkey state machine, graph algorithms, prompt building, appcast parsing) | `HaloCore` | `swift test` locally and on CI | Seconds; no permissions; no GPU |
| Platform logic with fakes (audio pipeline with synthetic buffers, text insertion planner) | `HaloPlatform` | `xcodebuild test` (Unit plan) | Never touch the real mic or AX in tests: a TCC prompt hangs CI |
| ML contract tests with tiny fixtures (tokenizer round trips, ASR on a 3 s WAV, LLM JSON-tool-call parsing) | `HaloML` | `xcodebuild test -testPlan GPU` on the self-hosted M4 Max | Gate with `@Test(.enabled(if: ProcessInfo.processInfo.environment["HALO_GPU_TESTS"] == "1"))`; serialize tests that share a model cache |
| Snapshot tests of SwiftUI views in light/dark, sizes, states | `HaloUI` | `xcodebuild test` | swift-snapshot-testing 1.19.7 (2026-10-21, MIT); supports Swift Testing via `@Suite(.snapshots(record: .failed))` **[H]** ([README](https://github.com/pointfreeco/swift-snapshot-testing)) |
| UI flows (onboarding, permissions screens with stubbed state, floating bar pause/hide, meeting list) | `HaloUITests` | `xcodebuild test -testPlan UI` | Launch with `-HaloUITestMode` so the app uses fake audio/ASR/LLM and fake permission state |
| Performance (ASR real-time factor, LLM tokens/s, hotkey-to-text latency) | CLI benchmark target in `HaloML` | self-hosted, nightly | `ordo-one/package-benchmark` 1.39.1 (2026-11-20, Apache-2.0) or a custom harness + `OSSignposter` |

### 5.3 Snapshot test caveats on macOS [M]

- Wrap SwiftUI views in `NSHostingView` with a fixed frame and explicit `NSAppearance` (aqua / darkAqua); disable animations.
- Rendering differs across macOS versions, GPUs and the VM's paravirtual GPU. Record reference images on the same image CI uses (record on CI, download artifacts) or use `perceptualPrecision` around 0.98. Pin the CI Xcode/macOS image to avoid churn.

### 5.4 macOS UI tests headless

- macOS UI tests need a logged-in GUI session and "Automation Mode". GitHub's macOS images already run `DevToolsSecurity --enable` and `automationmodetool enable-automationmode-without-authentication` during provisioning **[H]** ([configure-machine.sh](https://github.com/actions/runner-images/blob/main/images/macos/scripts/build/configure-machine.sh)). On the self-hosted M4 Max run those two commands once with `sudo` (`automationmodetool` man page: "useful for configuring machines in continuous integration (CI) environments") **[H]** (verified locally).
- GitHub images pre-grant TCC services (Accessibility, Apple Events, Microphone, ScreenCapture) only to tools such as `/bin/bash`, Terminal and the runner agent, **not** to your app ([configure-tccdb-macos-27.sh](https://github.com/actions/runner-images/blob/main/images/macos/scripts/build/configure-tccdb-macos-27.sh)). On macOS 27 the user TCC database even moved under `/private/var/containers/Data/ProtectedSystem/…`. So UI tests must never depend on real mic/AX grants. **[H]**
- Give every interactive element an `accessibilityIdentifier`; the floating dictation bar (an `NSPanel`) and menu bar extra are reachable from XCUIAutomation through those identifiers. **[M]**

### 5.5 Running tests from the CLI

```bash
# Fast loop: pure package
swift test --package-path Packages/HaloCore --parallel

# App + packages, unit plan (Debug)
xcodebuild test \
  -project Halo.xcodeproj -scheme Halo -testPlan Unit \
  -destination 'platform=macOS,arch=arm64' \
  -clonedSourcePackagesDirPath .spm \
  -onlyUsePackageVersionsFromResolvedFile \
  -skipPackagePluginValidation -skipMacroValidation \
  -resultBundlePath build/Unit.xcresult | xcbeautify

# Split build and test (reuse the build for several plans)
xcodebuild build-for-testing … && xcodebuild test-without-building … -testPlan UI

# Summaries for CI logs or agents
xcrun xcresulttool get test-results summary --path build/Unit.xcresult
xcrun xcresulttool get test-results tests   --path build/Unit.xcresult
```

All flags above verified in local `xcodebuild -help` / `xcresulttool help` **[H]**. Useful extras: `-only-testing:`, `-skip-testing:`, `-retry-tests-on-failure -test-iterations 3` (flaky triage only), `-parallel-testing-enabled NO` for tests that share an on-disk model cache (mlx-swift-lm does exactly this) **[H]**.

Gotchas:
- **Environment variables**: `xcodebuild` does not forward arbitrary environment variables into the test runner; prefix them with `TEST_RUNNER_` (for example `TEST_RUNNER_HALO_GPU_TESTS=1`, which arrives as `HALO_GPU_TESTS`). mlx-swift-lm's workflow documents this for `DEVELOPER_DIR` **[H]** ([integration_tests.yml](https://github.com/ml-explore/mlx-swift-lm/blob/main/.github/workflows/integration_tests.yml)).
- Keep the `.xcresult` bundle outside package roots: mlx-swift-lm notes "xcodebuild re-resolves the package graph when files there change, and the resolve can crash it" **[H]** (same file).
- Prefer test targets with **no host application** for package tests so the full app (and its permission prompts) never launches during unit tests **[M]**.
- xcbeautify 3.2.1 (2026-04-04, MIT) is preinstalled on GitHub's macOS images **[H]**.

---

## 6. CI on GitHub Actions

### 6.1 Runners (as of the 2026-11-23 image builds)

| Label | Arch / hardware | OS / Xcode | Cost for this repo | Source |
|---|---|---|---|---|
| `xcode-27` | arm64, 3-core M1, 7 GB RAM, 14 GB SSD | macOS 27.0.1; Xcode 27.0, **27.1 (default)**, 27.2 | Free (public repo, standard runner) | [runner-images README](https://github.com/actions/runner-images), [xcode-27 readme](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md), [GA announcement #15397](https://github.com/actions/runner-images/issues/15397) (GA 2026-10-15) |
| `macos-latest` = `macos-26` | arm64, 3-core M1, 7 GB | macOS 26.7.2; Xcode 26.0.1 to **26.6 (default)** | Free (public) | [macos-26-arm64 readme](https://github.com/actions/runner-images/blob/main/images/macos/macos-26-arm64-Readme.md) |
| `xcode-27-xlarge`, `macos-26-xlarge` | arm64 M2 Pro, 5 CPU + 8 GPU cores, 14 GB | as above | **$0.102/min, billed even for public repos** | [larger runners](https://docs.github.com/en/actions/reference/runners/larger-runners), [pricing](https://docs.github.com/en/billing/reference/actions-runner-pricing) |
| standard macOS (private repos) | | | $0.062/min (Linux 2-core: $0.006) | [pricing](https://docs.github.com/en/billing/reference/actions-runner-pricing) |
| self-hosted | your Mac | your toolchain | No GitHub charge | [billing](https://docs.github.com/en/billing/concepts/product-billing/github-actions) |

All **[H]** (read 2026-11-30). `camkeith/halo` is public (verified with `gh api`), so standard runners are free; included compute for private use is a dollar allowance (Free $12, Pro $18, Team $18 per month), not minutes.

Pin the Xcode explicitly on `xcode-27` because the default is 27.1: `env: DEVELOPER_DIR: /Applications/Xcode_27.2.app/Contents/Developer` (path from the image readme) or `maxim-lobanov/setup-xcode@v1` (v1.7.0, 2026-03-18) with `xcode-version: '27.2'`. Arm64 macOS runners do not support nested virtualization **[H]**.

### 6.2 GPU and models on hosted runners: do not rely on them

- Hosted macOS VMs expose an "Apple Paravirtual device" GPU. PyTorch had to skip it because it "does not support `MTLGPUFamilyMac2`" and saw MPS report available when it was not usable on `macos-14-xlarge` ([pytorch #125197](https://github.com/pytorch/pytorch/issues/125197), commit "[MPS] Skip virtualized devices (#111576)"). **[M]**
- 7 GB RAM cannot hold a 4-bit 4B LLM plus ASR plus the test process.
- MLX's own Swift repos run GPU tests only on `[self-hosted, macos]` (mlx-swift `pull_request.yml`; mlx-swift-lm nightly `integration_tests.yml`). **[H]**
- CoreML-based ASR *does* run on hosted runners (CPU fallback): FluidAudio runs ASR/diarization benchmarks on `macos-15` with `swift build`/`swift test` and `actions/cache` for models ([FluidAudio workflows](https://github.com/FluidInference/FluidAudio/tree/main/.github/workflows)). Useful for correctness smoke tests, not for performance numbers. **[H]**

### 6.3 Self-hosted M4 Max runner on a public repo

GitHub: "self-hosted runners should almost never be used for public repositories on GitHub" because "any user can open pull requests against the repository and compromise the environment" ([Secure use reference](https://docs.github.com/en/actions/reference/security/secure-use)). **[H]** Mitigations if you do it anyway (or make the repo private):
- Workflows that target the self-hosted label trigger only on `schedule`, `workflow_dispatch` and `push` to `main`; never `pull_request` or `pull_request_target`.
- Settings: "Require approval for all outside collaborators" for fork PR workflows.
- Run the runner under a dedicated macOS user with no keychain secrets, no SSH keys, and its own Hugging Face cache; never put release signing credentials on it.
- `concurrency: { group: gpu, cancel-in-progress: false }` so two runs never race the model cache (mlx-swift-lm does this for the same reason).
- Alternative with no security trade-off: `xcode-27-xlarge` nightly (for example 20 min/night at $0.102/min is about $61/month), with the caveat that GPU usability on the M2 Pro VM is unverified for MLX **[L]**.

### 6.4 Caching

- Limit: 10 GB per repo by default (configurable higher, billed beyond 10 GB), entries unused for 7 days are evicted; PR caches are scoped to the merge ref; runs can restore from their branch or the default branch ([dependency caching](https://docs.github.com/en/actions/reference/workflows-and-actions/dependency-caching)). **[H]**
- **SwiftPM sources**: `xcodebuild -clonedSourcePackagesDirPath .spm` and cache `.spm` keyed on `hashFiles('**/Package.resolved')`. mlx-swift is large (submodules), so this matters. **[M]**
- **DerivedData**: usually not worth caching (big, invalidation-prone). **[M]**
- **Models for CI**: only tiny fixtures on hosted runners, keyed by the pinned HF revision SHA; full models live on the self-hosted runner's disk.
- Current action versions: `actions/checkout@v7` (v7.0.1, 2026-07-20), `actions/cache@v6` (v6.1.0, 2026-06-26), `actions/upload-artifact@v7` (v7.0.2, 2026-10-07), `apple-actions/import-codesign-certs@v7` (v7.2.0, 2026-10-29). **[H]**

### 6.5 Workflow skeletons

`ci.yml` (every PR and push to main; hosted runners only):

```yaml
name: CI
on:
  pull_request:
  push:
    branches: [main]
permissions:
  contents: read
concurrency:
  group: ci-${{ github.ref }}
  cancel-in-progress: true
env:
  DEVELOPER_DIR: /Applications/Xcode_27.2.app/Contents/Developer
jobs:
  test:
    runs-on: xcode-27
    timeout-minutes: 45
    steps:
      - uses: actions/checkout@v7
      - name: Ensure Metal Toolchain
        run: |
          xcodebuild -showComponent MetalToolchain | grep -q 'Status: installed' \
            || xcodebuild -downloadComponent MetalToolchain
      - uses: actions/cache@v6
        with:
          path: .spm
          key: spm-${{ hashFiles('**/Package.resolved') }}
      - run: make docs-check     # README/CLAUDE.md drift (section 14)
      - run: make lint           # swift format lint --strict
      - run: make test-core      # swift test on HaloCore
      - run: make test-unit      # xcodebuild test -testPlan Unit (incl. snapshots)
      - run: make test-ui        # xcodebuild test -testPlan UI
      - if: failure()
        uses: actions/upload-artifact@v7
        with:
          name: xcresults
          path: build/*.xcresult
```

`nightly-gpu.yml` (self-hosted, never on PRs):

```yaml
name: Nightly GPU
on:
  schedule: [{ cron: '23 8 * * *' }]
  workflow_dispatch:
permissions:
  contents: read
concurrency:
  group: gpu
  cancel-in-progress: false
jobs:
  gpu:
    if: github.repository == 'camkeith/halo'
    runs-on: [self-hosted, macOS, ARM64, gpu]
    timeout-minutes: 120
    env:
      TEST_RUNNER_HALO_GPU_TESTS: "1"
    steps:
      - uses: actions/checkout@v7
      - run: xcodebuild -showComponent MetalToolchain
      - run: make test-gpu bench
```

`release.yml` (tag push, protected environment with required reviewers so secrets are released only after approval):

```yaml
name: Release
on:
  push:
    tags: ['v*']
permissions:
  contents: write
jobs:
  release:
    runs-on: xcode-27
    environment: release
    timeout-minutes: 90
    env:
      DEVELOPER_DIR: /Applications/Xcode_27.2.app/Contents/Developer
    steps:
      - uses: actions/checkout@v7
      - name: Ensure Metal Toolchain
        run: |
          xcodebuild -showComponent MetalToolchain | grep -q 'Status: installed' \
            || xcodebuild -downloadComponent MetalToolchain
      - uses: apple-actions/import-codesign-certs@v7
        with:
          p12-file-base64: ${{ secrets.DEVELOPER_ID_P12_BASE64 }}
          p12-password: ${{ secrets.DEVELOPER_ID_P12_PASSWORD }}
      - name: Archive, notarize, DMG, appcast
        env:
          ASC_KEY_P8: ${{ secrets.ASC_KEY_P8 }}
          ASC_KEY_ID: ${{ secrets.ASC_KEY_ID }}
          ASC_ISSUER_ID: ${{ secrets.ASC_ISSUER_ID }}
          SPARKLE_ED_PRIVATE_KEY: ${{ secrets.SPARKLE_ED_PRIVATE_KEY }}
        run: make release VERSION="${GITHUB_REF_NAME#v}" BUILD="${{ github.run_number }}"
      - name: Publish
        env:
          GH_TOKEN: ${{ github.token }}
        run: gh release create "$GITHUB_REF_NAME" build/Halo-*.dmg --notes-file build/RELEASE_NOTES.md
```

(The `make release` target is sketched in section 9. Input names of `import-codesign-certs` verified from its `action.yml` **[H]**.)

### 6.6 Xcode Cloud (aside)

25 compute hours/month are included with the Apple Developer Program (since 2024-01) **[H]** ([Apple news](https://developer.apple.com/news?id=ik9z4ll6)). Apple's June 2026 announcement says Xcode Cloud gained support for apps that use Metal **[M]**. Forum reports of stalled or awkward Developer ID notarization flows from Xcode Cloud **[L]**, and the GPU-for-MLX question applies there too. Not recommended as the primary CI for this project.

---

## 7. Formatting and linting

| Tool | Version (date) | License | Notes |
|---|---|---|---|
| **swift-format** (swiftlang) | 604.0.0 (2026-09-16) | Apache-2.0 | Ships inside the Xcode toolchain (`swift format …`, verified: `xcrun --find swift-format` resolves in Xcode 26.0.1); also used by mlx-swift's CI. `swift format lint --strict --recursive App Packages` and `swift format --in-place --recursive …` **[H]** |
| SwiftLint | 0.65.1 (2026-08-21) | MIT | Extra semantic rules; use `SimplyDanny/SwiftLintPlugins` (0.65.1) build-tool plugin or a pinned binary in CI **[H]** |
| SwiftFormat (nicklockwood) | 0.64.7 (2026-11-14) | MIT | Alternative formatter; do not run two formatters **[H]** |

Recommendation **[M]**: swift-format only (zero install, matches the toolchain, `.swift-format` config committed). Add SwiftLint later only for rules swift-format lacks (for example custom "no `print(`", "no force unwrap in HaloML"). Run lint in CI and as an optional pre-commit hook; `make format` for authors.

---

## 8. Signing, hardened runtime, entitlements and TCC

### 8.1 Distribution model

Direct distribution with Developer ID, hardened runtime on, **App Sandbox off**. Rationale: system-wide dictation needs Accessibility (posting keystrokes / AX text insertion into other apps) and global key monitoring, which the sandbox model does not accommodate, and Sparkle updates fit Developer ID. A real-world dictation app in the same category, VoiceInk (GPL-3.0, studied only), ships `com.apple.security.app-sandbox = false` with `device.audio-input` and `automation.apple-events` ([entitlements](https://github.com/Beingpax/VoiceInk/blob/main/VoiceInk/VoiceInk.entitlements)). **[M]** Developer ID signing and notarization require a paid Apple Developer Program membership. **[H]**

### 8.2 Entitlements (Release)

| Key | Needed? | Why | Source |
|---|---|---|---|
| `com.apple.security.device.audio-input` | **Yes** | Hardened runtime blocks mic and Core Audio input without it | [Apple](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.device.audio-input) **[H]** |
| `com.apple.security.automation.apple-events` | Only if Halo sends Apple Events to other apps (for example asking a browser for its URL) | "Your app doesn't need the Apple Events entitlement if it only sends Apple events to itself or to other processes signed with the same team ID" | [Apple](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.automation.apple-events) **[H]** |
| `com.apple.security.network.client` | **No** (not sandboxed) | It is an App Sandbox entitlement ("allow your sandboxed app to connect…") | [Apple](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.network.client) **[H]** |
| `com.apple.security.cs.allow-jit` | No | MLX compiles **GPU** kernels at runtime through Metal (`newLibraryWithSource`), not CPU executable memory | [Apple](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.cs.allow-jit) **[M]** |
| `com.apple.security.cs.disable-library-validation` | **No in Release** | Gatekeeper runs extra checks on apps that disable it; only consider a Debug-only copy if ad hoc signing forces it | [Apple](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.cs.disable-library-validation) **[H]** |

Info.plist usage strings (required, or the app crashes / the prompt never appears): `NSMicrophoneUsageDescription`, `NSAppleEventsUsageDescription` (if sending Apple Events), `NSAudioCaptureUsageDescription` (macOS 14.2+, Core Audio process taps for meeting system audio) **[H]** ([NSAudioCaptureUsageDescription](https://developer.apple.com/documentation/bundleresources/information-property-list/nsaudiocaptureusagedescription)).

TCC permissions that are **not** entitlements (the user grants them in System Settings; the app can only check and deep-link): Accessibility (AX text insertion, posting key events), Input Monitoring (listen-only event taps for push-to-talk on modifier keys), Screen Recording (if ScreenCaptureKit is used for meeting capture). **[M]** (details belong to the system-integration report)

### 8.3 MLX-specific runtime notes under hardened runtime

- MLX's **CPU** `compile()` path on macOS shells out with `std::system()` to a C++ compiler, writes a dylib under the temp directory and `dlopen`s it ([mlx `backend/cpu/compiled.cpp`](https://github.com/ml-explore/mlx/blob/main/mlx/backend/cpu/compiled.cpp); enabled on macOS by [`jit_compiler_conditional.cpp`](https://github.com/ml-explore/mlx-swift/blob/0.33.0/Source/Cmlx/mlx-conditional/jit_compiler_conditional.cpp)). In a notarized hardened-runtime app with library validation, that dylib (not signed by your team) will not load, and end users may not even have a compiler. Keep inference on the GPU stream; do not use `compile()` on CPU streams; add a release-build smoke test on a machine without Xcode/CLT. **[M]** (code read; failure mode inferred, not reproduced)
- The metallib ships inside `Halo.app/Contents/Resources/mlx-swift_Cmlx.bundle/…` and is sealed by the app signature like any resource. **[M]**

### 8.4 Why TCC permissions reset with ad hoc signing, and how to keep them

- macOS records an app's **designated requirement (DR)** in the TCC database and checks each new version against it. "Ad hoc signed code, called Sign to Run Locally by Xcode, has a DR but it's tied to that specific version of the code", so every rebuild looks like a new app and you are re-prompted (or the old Accessibility toggle silently stops working). **[H]** ([TN3127](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements))
- Apple DTS (Quinn, 2025-08): "Ad hoc signed code does not include a stable DR… Sign your code with a stable code-signing identity, ideally one issued by Apple: Apple Development during development… Developer ID for direct distribution." **[H]** ([forum 795739](https://developer.apple.com/forums/thread/795739))
- An Apple Development build and a Developer ID build get **different** default DRs (TN3127), so they do not share grants. **[H]**

Practical setup **[H/M]**:
1. Debug: automatic signing with your team, identity "Apple Development". Release: manual, "Developer ID Application".
2. Use a different bundle ID for Debug (for example `<reverse-dns>.halo.dev`, product name "Halo Dev") so dev and release builds each keep their own TCC rows and never fight over one; TCC "gets confused over time" when ad hoc and Developer ID builds share a bundle ID ([forum 730043](https://developer.apple.com/forums/thread/730043)).
3. No Apple account (contributors): create a self-signed code-signing certificate in Keychain Access and sign every build with the same name; this keeps a stable DR in practice (used by skhd.zig and Firefox local builds) but is a workaround, not Apple's recommendation **[M]** ([skhd.zig CODE_SIGNING.md](https://github.com/jackielii/skhd.zig/blob/main/docs/CODE_SIGNING.md), [forum 819406](https://developer.apple.com/forums/thread/819406)).
4. Reset stale rows when needed: `tccutil reset Accessibility <bundle-id>` (also `Microphone`, `ListenEvent`, `ScreenCapture`, `AppleEvents`).
5. If CI builds must be ad hoc (`CODE_SIGN_IDENTITY=-`), hardened runtime library validation can reject embedded frameworks or injected test bundles with Team ID mismatch errors; for CI test builds pass `ENABLE_HARDENED_RUNTIME=NO` (or use the Debug-only library-validation exception Sparkle's docs describe), and keep hardened runtime on for the Release archive. **[M]** (Sparkle docs: "For local development with an ad-hoc signature, use an Apple Development certificate or disable library validation in Debug builds only")
6. Never sign with `codesign --deep`; let Xcode sign nested code during archive/export, or sign inside-out by hand ([Quinn: "--deep Considered Harmful"](https://developer.apple.com/forums/thread/129980)). `codesign --verify --deep --strict` for *verification* is fine. **[H]**

### 8.5 Certificate timing

The original Developer ID Certification Authority (Sub-CA) expires **2027-02-01**; when creating the Developer ID Application certificate, choose the **G2 Sub-CA** ([Apple news](https://developer.apple.com/news?id=w4atic4c), [support page](https://developer.apple.com/support/developer-id-intermediate-certificate/)). **[H]**

---

## 9. Notarization, DMG and the release pipeline

### 9.1 Steps (scripted behind `make release`)

```bash
# 1. Archive (Release, arm64 only)
xcodebuild archive -project Halo.xcodeproj -scheme Halo -configuration Release \
  -destination 'generic/platform=macOS' -archivePath build/Halo.xcarchive \
  MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD"

# 2. Export with Developer ID (ExportOptions.plist: method developer-id, signingStyle manual, teamID)
xcodebuild -exportArchive -archivePath build/Halo.xcarchive \
  -exportOptionsPlist Scripts/release/ExportOptions.plist -exportPath build/export

# 3. Notarize the app (zip only as transport), then staple the app itself
ditto -c -k --keepParent build/export/Halo.app build/Halo.zip
xcrun notarytool submit build/Halo.zip --key "$ASC_KEY_PATH" --key-id "$ASC_KEY_ID" \
  --issuer "$ASC_ISSUER_ID" --wait
xcrun stapler staple build/export/Halo.app

# 4. DMG (Applications symlink), sign, notarize, staple
mkdir -p build/dmg && cp -R build/export/Halo.app build/dmg/ && ln -s /Applications build/dmg/Applications
hdiutil create -volname Halo -srcfolder build/dmg -ov -format UDZO "build/Halo-$VERSION.dmg"
codesign --sign "Developer ID Application: <Name> (<TEAMID>)" --timestamp "build/Halo-$VERSION.dmg"
xcrun notarytool submit "build/Halo-$VERSION.dmg" --key … --key-id … --issuer … --wait
xcrun stapler staple "build/Halo-$VERSION.dmg"

# 5. Verify before publishing
codesign --verify --deep --strict --verbose=2 build/export/Halo.app
codesign -d --entitlements - build/export/Halo.app      # no get-task-allow
spctl --assess --type execute -vv build/export/Halo.app  # expect: source=Notarized Developer ID
xcrun stapler validate "build/Halo-$VERSION.dmg"
```

Sources and notes:
- `notarytool submit … --wait`, `notarytool log <id>` (always read the log, even on success), `store-credentials`, stapling apps/DMGs/pkgs but not zips, and "The `altool` command has been deprecated, and the Apple notary service no longer supports `altool` from November 1, 2023" are all from [Customizing the notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow). **[H]**
- The notary service issues tickets for nested items, but stapling attaches only to the item you staple; stapling the app *and* the DMG lets the app pass Gatekeeper offline after it is copied out of the DMG. Two notarization rounds cost a few minutes. **[H/M]**
- Use an App Store Connect API key (`.p8`, key ID, issuer ID) in CI rather than an Apple ID password. **[H]**
- If any single file exceeds 4 GiB, `ditto` produces ZIP64, which notarytool's preflight mishandles; use a DMG as the upload container ([Michael Tsai, 2026-07-20](https://mjtsai.com/blog/2026/07/20/notarytool-cant-handle-zip64-files/)). Another reason not to bundle models. **[M]**
- `xcodebuild -exportNotarizedApp` exists for the Organizer-style flow (verified in `xcodebuild -help`), but the explicit notarytool flow above is easier to debug. **[H]**

### 9.2 DMG tooling

| Tool | Version (date) | License | CI suitability |
|---|---|---|---|
| `hdiutil` | built in | | Plain DMG, fully headless. Recommended to start. **[H]** |
| dmgbuild (Python) | 2.0.0 (2026-11-16) | MIT | Writes `.DS_Store` layout without Finder, headless-friendly for a styled window **[H]** |
| create-dmg (shell) | 1.3.0 (2026-07-02) | MIT | Styling uses Finder AppleScript; `--skip-jenkins` / `--sandbox-safe` for headless; has `--codesign`/`--notarize` helpers **[H]** |
| sindresorhus/create-dmg (Node) | 8.1.0 (2026-03-21) | MIT | Opinionated, auto-signs **[H]** |

### 9.3 Versioning

Sparkle compares `CFBundleVersion`, so make it a monotonically increasing integer (CI run number) and keep `CFBundleShortVersionString` as semver from the tag. Set them through `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` build settings, not by editing Info.plist. **[M]**

---

## 10. Sparkle 2 auto-updates

- **Version**: Sparkle 2.10.1 (2026-10-25); 2.10.0 (2026-09-13) raised the minimum to macOS 12 "due to Xcode 27 dropping support for deploying to older OS versions" and dropped CocoaPods. License: MIT-style (Sparkle LICENSE). **[H]** ([releases](https://github.com/sparkle-project/Sparkle/releases))
- **Integration**: SwiftPM (binary target); `SPUStandardUpdaterController` in SwiftUI via an `@Observable` wrapper; "Check for Updates…" menu item. **[H]** ([docs](https://sparkle-project.org/documentation/))
- **Keys**: `generate_keys` creates the EdDSA (ed25519) key pair and stores the private key in the login keychain; `-x <file>` exports it and `-f <file>` imports it. Put the public key in `SUPublicEDKey`, the feed in `SUFeedURL`. Back up the private key offline: losing it breaks the update chain for existing users. **[H]**
- **CI signing**: `generate_appcast` accepts the key on stdin: `echo "$SPARKLE_ED_PRIVATE_KEY" | ./bin/generate_appcast --ed-key-file - …`; it also supports `--download-url-prefix`, `--release-notes-url-prefix`, `--channel`, `--maximum-deltas`, and generates delta updates automatically. **[H]** ([generate_appcast source](https://github.com/sparkle-project/Sparkle/blob/2.x/generate_appcast/main.swift)) Get the tools by downloading the pinned `Sparkle-2.10.1.tar.xz` release asset in CI.
- **Feed items**: set `sparkle:minimumSystemVersion` (three-part), `sparkle:hardwareRequirements` = `arm64` (Sparkle 2.9+; Halo is Apple-silicon-only), optional `sparkle:phasedRolloutInterval`, `sparkle:criticalUpdate`, `sparkle:channel` (a "beta" channel). Set `SURequireSignedFeed` so the appcast itself is EdDSA-signed. **[H]** ([publishing docs](https://sparkle-project.org/documentation/publishing/))
- **Archives**: DMG or zip (`ditto`) or `.aar`; keep symlinks; nothing but the app inside a zip. **[H]**
- **Not sandboxed**: Sparkle's XPC services are optional and can be removed to save space. **[H]**
- **Hosting**: DMGs as GitHub Release assets; `appcast.xml` on GitHub Pages (stable URL, HTTPS). With per-tag GitHub release URLs, generate each release's item with that tag's `--download-url-prefix` and keep older items as they are. **[M]**
- **Privacy**: Sparkle's update check is the one routine network call besides model downloads; disclose it, make automatic checks a setting, and do not enable Sparkle's system profiling. **[M]**

---

## 11. Logging with OSLog

- Use `Logger(subsystem: <bundle id>, category: …)` with categories per module (`audio`, `hotkey`, `insert`, `asr`, `llm`, `agent`, `graph`, `models`, `updates`, `ui`). **[H]**
- **Persistence by level** (Apple): Debug is never persisted; Info only when collected with the `log` tool; Notice/Default, Error and Fault are persisted up to a storage limit; Debug is cheapest. **[H]** ([Generating log messages from your code](https://developer.apple.com/documentation/os/generating-log-messages-from-your-code))
- **Privacy for a dictation app**: never log transcripts, dictated text, note content, or window titles as `.public`. Default dynamic string interpolation is redacted (`<private>`) outside a debugger; use `privacy: .private(mask: .hash)` when you need correlation. Log lengths, timings, model IDs and error codes instead. **[M]**
- **Latency**: `OSSignposter` intervals for hotkey-down → capture start → first partial → final text → insertion, and LLM time-to-first-token; view in Instruments (Points of Interest) and assert budgets in the nightly benchmark. **[M]**
- **In-app export**: `OSLogStore(scope: .currentProcessIdentifier)` (macOS 12+) can read the current process's entries for an "Export diagnostics" action. `OSLogStore.local()` needs an admin user plus the `com.apple.logging.local-store` entitlement, so treat system-wide reading as unavailable; logs from a previous (crashed) run are therefore not readable in-process unless you also keep a small rolling file log of Notice+ events. **[H]** ([OSLogStore.local()](https://developer.apple.com/documentation/oslog/oslogstore/local()))
- CLI for developers: `log stream --level debug --predicate 'subsystem == "<bundle id>"'` and `log show --last 1h --predicate …`. **[H]**

---

## 12. Crash reporting without a third-party cloud

| Mechanism | What you get | Notes |
|---|---|---|
| **MetricKit** | On-device diagnostics with call-stack trees (crashes, hangs, CPU and disk-write exceptions, launch) delivered to the app; no network | macOS 27 adds a Swift-native API: `MetricManager` (instantiable, `AsyncSequence` `diagnosticReports`), `DiagnosticResult` enum, `CrashDiagnostic` with `terminationCategory` (all `introducedAt 27.0`). `MXCrashDiagnostic` (macOS 12+) is marked deprecated in macOS 27.3 "Use DiagnosticResult instead". Use `MXMetricManager` on 26 and `MetricManager` on 27+. **[H]** ([MetricManager](https://developer.apple.com/documentation/metrickit/metricmanager), [CrashDiagnostic](https://developer.apple.com/documentation/metrickit/crashdiagnostic), [MXCrashDiagnostic](https://developer.apple.com/documentation/metrickit/mxcrashdiagnostic)) |
| **System `.ips` reports** | macOS writes JSON crash reports to `~/Library/Logs/DiagnosticReports/Halo-*.ips` | A non-sandboxed app can detect new ones on next launch and offer "Save diagnostic bundle" / "Open GitHub issue" with the file attached by the user. **[M]** Apple's own crash collection for developers covers App Store/TestFlight distribution, not Developer ID **[M]** |
| **KSCrash** | In-process capture (signals, Mach exceptions, C++ and Swift traps) to local JSON | 2.6.1 (2026-10-30), MIT. Only add if MetricKit + `.ips` prove insufficient; in-process handlers can conflict with each other. **[H]** (version/license) |
| PLCrashReporter | Similar, Microsoft-maintained | 1.12.2 (2025-11-12), MIT-style; slower cadence **[H]** |
| Self-hosted Sentry/GlitchTip | Full pipeline | Still a server and network egress; contradicts the local-only promise. Not recommended **[M]** |

Symbolication: archive each release's `.xcarchive` dSYMs (attach them to the GitHub Release; the project is open source) and symbolicate with `atos -o Halo.app.dSYM/Contents/Resources/DWARF/Halo -arch arm64 -l <load address> <addresses>`. **[M]** Resolved 2026-12-07 by `add-license`: Halo is source-available under PolyForm Small Business 1.0.0, not open source.

Recommended **[M]**: MetricKit + `.ips` detection + rolling Notice+ file log + one "Export diagnostics" button that zips logs, `.ips`, MetricKit payloads, app/OS/model versions, with a preview of what is included. Nothing leaves the machine unless the user sends it.

---

## 13. Model files: bundle vs download on first run

Sizes from the Hugging Face API (2026-11-30) **[H]**:
- `mlx-community/Qwen3-4B-Instruct-2507-4bit`: 2.28 GB (13 files, last modified 2026-01-02).
- `mlx-community/parakeet-tdt-0.6b-v3`: 2.51 GB (7 files, 2025-08-16).
- `FluidInference/parakeet-tdt-0.6b-v3-coreml`: 3.59 GB across 88 files and multiple variants (2026-08-19); an app downloads only the subset it uses.

| Factor | Bundle in app | Download on first run |
|---|---|---|
| DMG / update size | Multi-GB every release (Sparkle deltas help but initial download and notarization upload stay huge) | Tens of MB |
| Notarization | Slow multi-GB uploads; ZIP64 issue over 4 GiB per file | Unaffected |
| Code signature | Models are sealed resources; any change breaks the signature; cannot update a model without shipping the app | App bundle stays immutable; models update independently |
| First launch | Gatekeeper verifies the whole bundle (slower for huge bundles) **[L]** | Onboarding screen with progress |
| "Swap to any HF model" requirement | Doesn't help | Same code path as defaults |
| Offline / air-gapped | Works immediately | Needs one online session, or an "Import model folder" action |

Recommendation **[M]**:
- Ship no large models. Download on first run into an app-owned directory (`~/Library/Application Support/Halo/Models/<repo>@<revision>/`), not `Caches` (the system may purge caches).
- swift-huggingface 1.0.1 (2026-11-18, the Hub client used by the MLX Swift stack) defaults to the Python-compatible `~/.cache/huggingface/hub` on non-sandboxed macOS and lets you pass `HubCache(location: .fixed(directory:))` **[H]** ([README](https://github.com/huggingface/swift-huggingface)). Default to the app-owned directory (clean uninstall, disk-usage UI) and offer "reuse existing Hugging Face cache" as an option.
- Pin each default model to a commit SHA per app release; verify file sizes and LFS SHA-256 from `https://huggingface.co/api/models/<repo>?blobs=true`; resumable downloads; atomic move into place; a model manager UI showing disk use and delete.
- Keep model license and attribution in the model registry (for example Parakeet is CC-BY-4.0; LLM licenses vary) and show them in About.
- The only exception worth considering: a tiny VAD model (a few MB) if dictation needs it before the main download completes.

---

## 14. Keeping CLAUDE.md and README always up to date (user requirement)

Goal: two docs that never drift from the code. Mechanisms, in order of value **[M]**:

1. **Commands live in the Makefile only.** README and CLAUDE.md say `make test-unit`, never the 10-line `xcodebuild` invocation. Changing a flag then touches one file.
2. **CLAUDE.md (agent-facing)**: Claude Code loads `./CLAUDE.md` every session; Anthropic's guidance is to "target under 200 lines per CLAUDE.md file", put narrower rules in `.claude/rules/` (path-scoped), and nested `CLAUDE.md` files in subdirectories load on demand when Claude touches files there **[H]** ([Claude Code memory docs](https://code.claude.com/docs/en/memory)). So: a short root `CLAUDE.md` (purpose, `make` targets, module map with dependency rules, conventions, gotchas such as "MLX tests only via `make test-gpu`", "never sign with `--deep`", "never commit models", "Debug bundle ID is `.dev`") plus one short `Packages/<Name>/CLAUDE.md` per package. Add the Xcode MCP hint (`xcrun mcpbridge`) once on Xcode 27.
3. **README.md (human-facing)**: what Halo is, requirements (read from `.xcode-version`), `make bootstrap`, `make run`, permissions the app asks for and why, model download behavior and disk use, release process summary, license.
4. **`make docs-check` in CI** (fails the PR on drift):
   ```bash
   #!/usr/bin/env bash
   set -euo pipefail
   # every `make <target>` mentioned in the docs must exist
   grep -ohE 'make [a-z][a-z0-9-]+' README.md CLAUDE.md Packages/*/CLAUDE.md | awk '{print $2}' | sort -u |
     while read -r t; do make -n "$t" >/dev/null 2>&1 || { echo "docs mention missing target: $t"; exit 1; }; done
   # every package must appear in the root module map and have its own CLAUDE.md
   for p in Packages/*/; do n=$(basename "$p")
     grep -q "$n" CLAUDE.md || { echo "CLAUDE.md module map lacks $n"; exit 1; }
     [ -f "$p/CLAUDE.md" ] || { echo "missing $p/CLAUDE.md"; exit 1; }
   done
   # pinned Xcode in README matches .xcode-version
   grep -q "Xcode $(cat .xcode-version)" README.md || { echo "README Xcode version drift"; exit 1; }
   ```
5. **PR template checkbox**: "Updated README/CLAUDE.md if commands, modules, permissions or setup changed."
6. **Periodic audit**: Claude Code's `/doctor prompt-audit` reviews CLAUDE.md/AGENTS.md/rules for stale or conflicting instructions **[H]** (same docs page).

---

## 15. Risks and open questions

Risks:
- **Toolchain drift**: mlx-swift is likely to require tools 6.4 (Xcode 27) from about January 2027; anyone on Xcode 26.x will break. Pin Xcode 27.2 now. **[M]**
- **Metal Toolchain flakiness on CI images** (multiple 2025 to 2026 issues). Keep the guard step; consider exporting/importing the component. **[H]**
- **`swift test` + MLX under Swift 6.4** aborts the whole test process (#460). Keep MLX tests on `xcodebuild`. **[H]**
- **JSON `.xcproj` is one month old** (Xcode 27.2, 2026-10-29). If tooling (XcodeGen, linters, scripts) chokes, the `.pbxproj` format is still supported by Xcode 27. **[M]**
- **Public repo + self-hosted GPU runner** is a real compromise vector; follow 6.3 or make the repo private. **[H]**
- **MLX CPU-JIT path** cannot work in a notarized hardened app (section 8.3). **[M]**
- **Developer ID Sub-CA expiry 2027-02-01**: create the certificate from the G2 Sub-CA. **[H]**

Open questions for the owner:
1. Minimum macOS version: 26.0 (wider reach, Liquid Glass, current Foundation Models/SpeechAnalyzer era) or 27.0 (Core AI, new MetricKit API, simpler code)? This report assumes 26.0 with `#available` gates.
2. Is a paid Apple Developer Program account available now (Developer ID, notarization, team ID for stable dev signing)?
3. Keep the repo public? It decides whether the M4 Max can safely be a CI runner.
4. Bundle identifier and team ID (needed for entitlements, Sparkle feed URL, TCC reset scripts).
5. Is Mac App Store distribution ever a goal? If yes, a separate sandboxed variant with reduced features would be needed; this report assumes no.
6. Should Halo reuse the shared `~/.cache/huggingface/hub` by default (saves disk for users of Python MLX tools) or own its model directory (cleaner)? This report recommends owning it with an opt-in to reuse.

---

## 16. Sources (all accessed 2026-11-30)

Apple toolchain and docs
- Apple developer releases RSS: https://developer.apple.com/news/releases/rss/releases.rss
- Xcode 27 / 27.1 / 27.2 release notes: https://developer.apple.com/documentation/xcode-release-notes/xcode-27-release-notes , https://developer.apple.com/documentation/xcode-release-notes/xcode-27_1-release-notes , https://developer.apple.com/documentation/xcode-release-notes/xcode-27_2-release-notes
- Xcode 26.4 / 26.6 / 26 release notes: https://developer.apple.com/documentation/xcode-release-notes/xcode-26_4-release-notes , https://developer.apple.com/documentation/xcode-release-notes/xcode-26_6-release-notes , https://developer.apple.com/documentation/xcode-release-notes/xcode-26-release-notes
- Swift 6.4 released (2026-09-15): https://www.swift.org/blog/swift-6.4-released/
- JSON project format: https://developer.apple.com/documentation/xcode/updating-your-xcode-project-configuration-file-format ; https://github.com/apple/xcode-project-format
- External agents / mcpbridge: https://developer.apple.com/documentation/xcode/giving-external-agents-access-to-xcode
- Testing: https://developer.apple.com/documentation/xcode/testing ; https://developer.apple.com/documentation/xctest
- Notarization: https://developer.apple.com/documentation/security/customizing-the-notarization-workflow
- Entitlements: https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.device.audio-input ; …/com.apple.security.automation.apple-events ; …/com.apple.security.network.client ; …/com.apple.security.cs.disable-library-validation ; …/com.apple.security.cs.allow-jit
- Info.plist keys: https://developer.apple.com/documentation/bundleresources/information-property-list/nsaudiocaptureusagedescription ; …/nsmicrophoneusagedescription ; …/nsappleeventsusagedescription
- TN3127: https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements
- DTS forum threads: https://developer.apple.com/forums/thread/795739 ; https://developer.apple.com/forums/thread/730043 ; https://developer.apple.com/forums/thread/819406 ; https://developer.apple.com/forums/thread/129980
- Developer ID Sub-CA: https://developer.apple.com/news?id=w4atic4c ; https://developer.apple.com/support/developer-id-intermediate-certificate/
- OSLog: https://developer.apple.com/documentation/os/generating-log-messages-from-your-code ; https://developer.apple.com/documentation/oslog/oslogstore
- MetricKit: https://developer.apple.com/documentation/metrickit/metricmanager ; https://developer.apple.com/documentation/metrickit/crashdiagnostic ; https://developer.apple.com/documentation/metrickit/diagnosticresult ; https://developer.apple.com/documentation/metrickit/mxcrashdiagnostic
- Xcode Cloud hours: https://developer.apple.com/news?id=ik9z4ll6

MLX and ML packages
- mlx-swift README and releases: https://github.com/ml-explore/mlx-swift ; https://github.com/ml-explore/mlx-swift/releases/tag/0.33.0
- mlx-swift Package.swift (0.33.0): https://github.com/ml-explore/mlx-swift/blob/0.33.0/Package.swift
- mlx-swift issues: https://github.com/ml-explore/mlx-swift/issues/460 ; /488 ; /500 ; /349 ; /415
- `GPU.metallib`: https://github.com/ml-explore/mlx-swift/blob/0.33.0/Source/MLX/GPU%2BMetal.swift
- mlx CPU JIT: https://github.com/ml-explore/mlx/blob/main/mlx/backend/cpu/compiled.cpp
- mlx-swift-lm CI: https://github.com/ml-explore/mlx-swift-lm/blob/main/.github/workflows/integration_tests.yml
- SwiftPM Metal toolchain PRs: https://github.com/swiftlang/swift-package-manager/pull/9434 ; https://github.com/swiftlang/swift-package-manager/pull/10168
- Swift forums Metal thread (2026-06-01): https://forums.swift.org/t/metal-support/87016
- FluidAudio workflows: https://github.com/FluidInference/FluidAudio/tree/main/.github/workflows
- swift-huggingface: https://github.com/huggingface/swift-huggingface
- HF API: https://huggingface.co/api/models/mlx-community/Qwen3-4B-Instruct-2507-4bit?blobs=true (and the other two repos)

Project and test tooling
- XcodeGen releases: https://github.com/yonaskolb/XcodeGen/releases
- Tuist license: https://github.com/tuist/tuist/blob/main/LICENSE.md
- swift-snapshot-testing: https://github.com/pointfreeco/swift-snapshot-testing
- package-benchmark: https://github.com/ordo-one/package-benchmark
- swift-format: https://github.com/swiftlang/swift-format/releases ; SwiftLint: https://github.com/realm/SwiftLint/releases ; SwiftFormat: https://github.com/nicklockwood/SwiftFormat/releases
- xcbeautify: https://github.com/cpisciotta/xcbeautify ; xcodes: https://github.com/XcodesOrg/xcodes

CI
- Runner images: https://github.com/actions/runner-images ; https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md ; https://github.com/actions/runner-images/blob/main/images/macos/macos-26-arm64-Readme.md ; https://github.com/actions/runner-images/issues/15397
- Runner images machine/TCC config: https://github.com/actions/runner-images/blob/main/images/macos/scripts/build/configure-machine.sh ; https://github.com/actions/runner-images/blob/main/images/macos/scripts/build/configure-tccdb-macos-27.sh
- Metal toolchain issues: https://github.com/actions/runner-images/issues/13014 ; /14548 ; /14013
- GitHub docs: https://docs.github.com/en/actions/reference/runners/github-hosted-runners ; https://docs.github.com/en/actions/reference/runners/larger-runners ; https://docs.github.com/en/billing/reference/actions-runner-pricing ; https://docs.github.com/en/billing/concepts/product-billing/github-actions ; https://docs.github.com/en/actions/reference/workflows-and-actions/dependency-caching ; https://docs.github.com/en/actions/reference/security/secure-use
- Paravirtual GPU evidence: https://github.com/pytorch/pytorch/issues/125197

Signing, packaging, updates, crashes
- Sparkle: https://sparkle-project.org/documentation/ ; https://sparkle-project.org/documentation/publishing/ ; https://github.com/sparkle-project/Sparkle/releases ; https://github.com/sparkle-project/Sparkle/blob/2.x/generate_appcast/main.swift
- DMG tools: https://github.com/dmgbuild/dmgbuild ; https://github.com/create-dmg/create-dmg ; https://github.com/sindresorhus/create-dmg
- ZIP64 notarization note: https://mjtsai.com/blog/2026/07/20/notarytool-cant-handle-zip64-files/
- Self-signed dev signing practice: https://github.com/jackielii/skhd.zig/blob/main/docs/CODE_SIGNING.md
- KSCrash: https://github.com/kstenerud/KSCrash ; PLCrashReporter: https://github.com/microsoft/plcrashreporter
- VoiceInk entitlements (GPL-3.0, studied only): https://github.com/Beingpax/VoiceInk/blob/main/VoiceInk/VoiceInk.entitlements

Claude Code
- Memory / CLAUDE.md docs: https://code.claude.com/docs/en/memory

---

## Independent verification

Adversarial re-check done 2026-11-30 by a separate agent, using primary sources only: `gh api` reads of repos, tags, issues and PRs; Apple documentation JSON (`developer.apple.com/tutorials/data/documentation/...`); GitHub Docs article API; swift.org; the Apple developer releases RSS; plus local commands re-run on the dev machine. The body above was not edited. Overall: the report is reliable. 11 of 12 decision-critical claims hold (several with nuances); one is partly outdated (the `swift test` abort has a shipped upstream fix).

### Verdicts

| # | Claim (short) | Verdict | Evidence and corrections |
|---|---|---|---|
| 1 | mlx-swift needs tools 6.3 since 0.31.5; mlx-swift-lm 3.33.0 needs mlx-swift 0.33; Swift 6.2 rejects 6.3 | **Confirmed** | `Package.swift` first line: 0.31.4 = `5.12`; 0.31.5, 0.31.6, 0.32.2, 0.32.3, 0.33.0 and `main` = `6.3;(experimentalCGen)`. Release dates from `gh release list` (0.31.5 2026-06-30, 0.33.0 2026-10-27). No `Package@swift-*.swift` fallback manifest exists at 0.33.0, so there is no older-tools escape hatch. mlx-swift-lm 3.33.0 (2026-11-17) declares tools 6.2 itself but depends on `mlx-swift .upToNextMinor(from: "0.33.0")`, so the 6.3 requirement is transitive. Re-ran locally: `package 'pkg63' is using Swift tools version 6.3.0 but the installed version is 6.2.0`. |
| 2 | Xcode 27.2 (27B52, 2026-10-29) = Swift 6.4, needs Tahoe 26.6+; 26.7.3 and 27.2.1 offered; Metal Toolchain not installed | **Confirmed** | RSS: "Xcode 27.2 (27B52)" Thu 29 Oct 2026. Xcode 27.2 RN: "includes Swift 6.4" and "requires a Mac running macOS Tahoe 26.6 or later". `softwareupdate --list` re-run: `macOS Tahoe 26.7.3-25G342` and `macOS 27.2.1-26B131`, both Recommended. `xcodebuild -showComponent MetalToolchain`: `Status: uninstalled`. |
| 3 | `swift build` never compiled mlx-swift kernels through 6.3; Swift 6.4 compiles them but `swift test` aborts (#460 open); xcodebuild works; `GPU.metallib` since 0.32.2 | **Partly outdated** | Confirmed: README at 0.33.0 still says "SwiftPM (command line) cannot build the Metal shaders"; Joe Heck on #460 (2026-09-17) says Swift Build "*does* build the metal kernels by default"; SwiftPM PR #9434 merged 2025-12-06; `GPU.metallib` exists at 0.32.2 and 0.33.0, absent at 0.31.6. **Correction:** the `swift test` lookup bug has a shipped fix. [ml-explore/mlx PR #4527](https://github.com/ml-explore/mlx/pull/4527) ("Fix default.metallib lookup under swift test with Swift Build", merged 2026-10-05, states "fixes ml-explore/mlx-swift#460") adds a `../Resources/<SWIFTPM_BUNDLE>.bundle/Contents/Resources/default` candidate. It is in mlx v0.32.4 (2026-10-14), and the mlx submodule pinned by mlx-swift 0.33.0 (`36969c0`) contains it (GitHub compare API: 48 commits ahead of the merge commit; `device.cpp` at that SHA has the new candidate). #460 is still open and nobody has posted a confirmed pass; #488 was closed by its reporter on 2026-10-09 without comment. So with Swift 6.4 + mlx-swift 0.33.0, `swift test` for MLX code should work in principle but is unverified. Keep `xcodebuild` as the default for MLX tests, and re-test `swift test` after the toolchain upgrade before deciding package boundaries purely on this. **[H]** for the fix being in 0.33.0, **[L]** for it working end to end. |
| 4 | Xcode 27.2 default project file is JSON `project.xcproj`; apple/xcode-project-format Apache-2.0; XcodeGen 2.48.0 experimental xcproj | **Confirmed** | Apple doc: "In Xcode 27.2 and later, the default project configuration file is a smaller, hierarchical, self-describing JSON file ... Xcode 27 and later supports both file formats." Xcode 27.2 RN adds: "Projects using [xcproj] also open in earlier versions of Xcode 27." The JSON file sits inside the `.xcodeproj` package. apple/xcode-project-format: created 2026-09-15, Apache-2.0, tag 0.1.0, README names `project.xcproj`. XcodeGen 2.48.0 (2026-11-19): "experimental support for Xcode 27.2's JSON project file format. Set `options.projectFileFormat: xcproj` ... requires Xcode 27 or later". 2.49.0 is 2026-11-25. |
| 5 | Swift Testing for unit tests, XCTest for UI and performance; Xcode 27 / Swift 6.4 add assertion interop | **Confirmed, with nuance** | XCTest doc: "Consider using Swift Testing for new unit test development ... Continue to use XCTest for user interface tests and [Performance Tests]"; it links XCUIAutomation. Swift 6.4 blog: "You can now safely use XCTAssert in Swift Testing tests or #expect within XCTests (ST-0021)". **Nuance:** Xcode 27 RN says a failed cross-framework assertion shows "a runtime issue with warning severity", controlled by a new test plan setting. Per [ST-0021](https://github.com/swiftlang/swift-evolution/blob/main/proposals/testing/0021-targeted-interoperability-swift-testing-and-xctest.md), "complete" mode (where an `XCTAssert` failure fails a Swift Testing test) is the default only for new projects and packages with tools version >= 6.4; existing projects get "limited" (warning only). Set the mode explicitly (test plan setting, or `SWIFT_TESTING_XCTEST_INTEROP_MODE=complete` or `strict`) so CI cannot pass on a warning. |
| 6 | `xcode-27` runner: 3-core M1, 7 GB, macOS 27.0.1, Xcode 27.0/27.1 default/27.2, free for public; xlarge $0.102/min even public; paravirtual GPU; MLX GPU tests self-hosted only | **Confirmed, with caveats** | GitHub hosted-runner doc: macOS arm64 "3 (M1), 7 GB, 14 GB" for `macos-latest`, `macos-15`, `macos-26`, `xcode-27`. xcode-27 image readme (image 20261123.0387.2): macOS 27.0.1 (26A434), Xcode 27.2 / 27.1 (default) / 27.0. GA 2026-10-15 per the changelog linked from runner-images #15397. Billing doc: standard runners in public repos are free. Pricing doc: macOS 5-core (M2 Pro) $0.102/min; "Larger runners are not free for public repositories." MLX repos run Metal tests only on `[self-hosted, macos]` (mlx-swift `pull_request.yml`, mlx-swift-lm `integration_tests.yml`, mlx `build_and_test.yml`). **Caveats:** (a) the PyTorch paravirtual-GPU evidence dates from 2023-10 / 2024-04 (macOS 13/14 images, PyTorch #111576 and #125197), not from the xcode-27 image, so treat "the GPU is unusable for MLX on hosted runners" as **[M]**, not verified for MLX; the 7 GB RAM limit alone justifies the decision. (b) The same pricing page says "Larger runners are only available for organizations and enterprises using the GitHub Team or GitHub Enterprise Cloud plans". `camkeith` is a User account, so the `xcode-27-xlarge` alternative in section 6.3 may not be available at all; check before planning on it. **[L/M]** |
| 7 | GitHub: self-hosted runners "should almost never be used for public repositories"; camkeith/halo is public | **Confirmed** | Secure-use reference, verbatim: "self-hosted runners should almost never be used for public repositories on GitHub, because any user can open pull requests against the repository and compromise the environment." `gh api repos/camkeith/halo`: `visibility: public`, owner type `User`. See missed item 2 for the gap in the mitigations. |
| 8 | TCC records the DR; ad hoc DR is tied to one build; DTS recommends Apple Development and Developer ID; the two get different DRs | **Confirmed, with nuance** | TN3127, verbatim: "Ad hoc signed code, called Sign to Run Locally by Xcode, has a DR but it's tied to that specific version of the code." Also: "if you sign a development build with your Apple Development code signing identity it gets a different DR than a distribution build signed with your Developer ID". Forum 795739 (accepted answer by Quinn, DTS, Aug 2025): "Ad hoc signed code does not include a stable DR ... Apple Development, during development ... Developer ID, for direct distribution." **Nuance:** TN3127 shows that the Xcode DR for Apple Development code requires a specific leaf-certificate Common Name. Dev-build grants therefore also reset when that developer's Apple Development certificate is renewed or replaced, or when a different team member builds. The Developer ID DR keys on Team ID and survives certificate renewal. |
| 9 | audio-input needed under hardened runtime; apple-events for other apps; network.client is sandbox-only; disabling library validation triggers extra Gatekeeper checks | **Confirmed** | Apple entitlement docs: audio-input "record audio using the built-in microphone and access audio input using Core Audio" (Hardened Runtime > Resource Access); apple-events "doesn't need the Apple Events entitlement if it only sends Apple events to itself or to other processes signed with the same team ID"; network.client "allow your sandboxed app to connect", added under App Sandbox > Network; disable-library-validation: "Gatekeeper runs extra security checks on programs that have it disabled." |
| 10 | MLX CPU `compile()` shells out to a C++ compiler and dlopens the result; cannot work under notarized hardened runtime; users may lack a compiler | **Confirmed, with refinement** | `mlx/backend/cpu/compiled.cpp` writes source under `temp_directory_path()/mlx/<version>/cpu/<arch>`, runs `JitCompiler::exec(build_command(...))` and `dlopen`s `lib<kernel>.so`; mlx-swift 0.33.0 `jit_compiler_conditional.cpp` includes the JIT compiler on every non-iOS target ("`JitCompiler` shells out via `std::system()`"). mlx-swift-lm's workflow even says "MLX's CPU JIT runs g++ from inside the tests". **Refinement:** `compile()` first calls `skip_compile()`, which on a CPU default device runs `std::system("g++ --version")`; if that fails, compile silently falls back to uncompiled execution, so a missing compiler degrades rather than crashes. With a compiler present (any Mac with Xcode or CLT), the self-built `.so` is not signed by your team, so `dlopen` fails under library validation and MLX throws "Could not load C++ shared library". On a Mac without CLT, `/usr/bin/g++` is the xcode-select stub, which can pop the "install command line developer tools" dialog **[M, not reproduced]**. The report's mitigation (never run `compile()` on CPU streams) stands. |
| 11 | Sparkle 2.10.1 (2026-10-25) macOS 12+; `--ed-key-file -` reads stdin; `hardwareRequirements` arm64 since 2.9; altool rejected since 2023-11-01; ZIPs cannot be stapled | **Confirmed** | Sparkle release 2.10.1 published 2026-10-25: "macOS 12.0 or later is required (due to Xcode 27 dropping support...)" (bump came in 2.10.0, 2026-09-13). `generate_appcast/main.swift` (2.x) help text: "'-' can be used to echo the EdDSA key from a 'secret' environment variable to the standard input stream". Publishing docs: "As of Sparkle 2.9, a sparkle:hardwareRequirements element can also be added to make an update require Apple silicon". Apple notarization doc: "the Apple notary service no longer supports `altool` from November 1, 2023" and "While you can notarize a ZIP archive, you can't staple to it directly." Sparkle 2.11.0-beta.1 (2026-11-17) exists; stay on 2.10.1 stable. |
| 12 | MetricKit Swift-native `MetricManager` / `DiagnosticResult` / `CrashDiagnostic` on macOS 27.0; `MXCrashDiagnostic` deprecated 27.3; `OSLogStore.local()` needs admin + entitlement | **Confirmed, minor correction** | Apple doc metadata: `MetricManager`, `CrashDiagnostic`, `DiagnosticResult` all macOS introducedAt 27.0; `MXCrashDiagnostic` macOS 12.0, deprecatedAt 27.3. **Correction to section 12:** the deprecation message reads "Use `CrashDiagnostic` instead", not "Use DiagnosticResult instead". `OSLogStore.local()`: "The caller must be run by an admin account and have the com.apple.logging.local-store entitlement." |

### Missed or under-weighted items

1. **`swift test` + MLX may already be fixed** (see claim 3). The report's package split (MLX only in `HaloML`, tested via `xcodebuild`) is still a sound default, but "`swift test` cannot work with MLX under Swift 6.4" should not be written into CLAUDE.md as a permanent rule until someone tests mlx-swift 0.33.0 on Xcode 27.2. **[H]** fix present, **[L]** works end to end.
2. **Self-hosted runner mitigations have a gap.** Limiting *your* workflow triggers to `schedule` / `workflow_dispatch` / `push` does not stop a fork PR that adds or edits a workflow file with `runs-on: [self-hosted, ...]`; fork PR workflows run the PR's own workflow definitions. The real control is the repo setting, whose exact name is "Require approval for all external contributors" (the report says "outside collaborators"). GitHub's default only requires approval for first-time contributors, and GitHub warns that this can be bypassed by first landing a trivial PR. Runner groups that restrict runners to selected workflows are an organization feature, not available on a user-owned repo. Even with approval, one mistaken click runs untrusted code on the M4 Max. ([Managing GitHub Actions settings](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/enabling-features-for-your-repository/managing-github-actions-settings-for-a-repository)) **[H]**
3. **Larger runners may be unavailable to this user-owned repo** (claim 6 caveat b). Verify on the account before budgeting for `xcode-27-xlarge`. **[L/M]**
4. **Apple Development DR pins the certificate Common Name** (claim 8). Expect one round of TCC re-grants per year when the Apple Development certificate is renewed, and separate grants per contributor. Document `tccutil reset` steps in CLAUDE.md. **[H]**
5. **MLX `g++ --version` probe** on CPU-default code paths can trigger the Command Line Tools install dialog on end-user Macs (claim 10). Add a release smoke test on a clean macOS user without CLT that exercises any code path which could set a CPU default device. **[M]**
6. **Interop mode defaults** (claim 5): pin `SWIFT_TESTING_XCTEST_INTEROP_MODE` or the test plan interop setting to `complete` or `strict`, otherwise mixed assertions may only warn. **[H]**
7. **runner-images #14548** ("Metal Toolchain is missing on xcode-27") was closed as completed on 2026-11-16, but the xcode-27 image readme (20261123) lists no Metal Toolchain entry, so keep the guard step from section 2.3. **[M]**
8. **Version currency:** mlx v0.32.5 (2026-11-25) is newer than the mlx v0.32.4 bundled in mlx-swift 0.33.0. Halo should pin the mlx-swift / mlx-swift-lm pair that mlx-swift-lm declares (`.upToNextMinor(from: "0.33.0")`), not chase mlx core releases. **[H]**
9. **Interim toolchain option:** Xcode 26.4 to 26.6 (Swift 6.3, macOS 26.2+) already satisfies mlx-swift 0.33.0. Xcode 27.2 is still the better target because the maintainer wrote "In January I would like to switch to 6.4 tools" ([mlx-swift #500](https://github.com/ml-explore/mlx-swift/issues/500), 2026-10-27), and only Swift 6.4 compiles the kernels under SwiftPM. The report's recommendation stands; it just did not name the fallback. **[H]**
