# 10. Architecture and language choice for maximum snappiness

Status: research complete, 2026-11-30. Author: research subagent (architecture topic).
Scope: which language/UI architecture makes Halo feel fastest on Apple Silicon macOS, given heavy local ML. Out of scope here (covered by sibling reports): ASR engine choice and benchmark, mlx-swift-lm / llama.cpp integration details, MCP Swift SDK, macOS API catalog, build and ship.

Confidence legend: **[H]** verified from primary source or measured locally; **[M]** credible secondary source or vendor claim consistent with other evidence; **[L]** single unverified source, marketing, or user reports.

---

## 0. TL;DR

**Recommendation: native Swift app (AppKit lifecycle and window chrome, SwiftUI for most views, AppKit `NSTableView` / `NSTextView` for the hot transcript surfaces), with heavy ML moved out of the UI process into XPC services. No Rust in v1.** Keep one narrow C-ABI seam so a Rust (or C++) module can be dropped in later where a specific crate is clearly best in class.

Why, in one paragraph: the parts of Halo that decide "snappy" split into two groups. (a) Launch, idle footprint, 120 Hz scrolling, floating-bar smoothness, and how cheaply we can do macOS-native things are decided by the **UI stack**. On those, native AppKit/SwiftUI measured best or tied-best on this M4 Max (window on screen in ~210 to 240 ms, 16 to 26 MB footprint, 120 fps programmatic scrolling of 100k-row lists and 5 MB transcripts), and it is the only option with first-class Liquid Glass, TextKit 2, `MenuBarExtra`, non-activating `NSPanel`, Accessibility and `CGEventTap` without bridging. (b) Dictation latency (end of speech to text inserted) and LLM speed are decided by the **ML engines** (Core ML / ANE, MLX, Metal kernels in llama.cpp) and the insertion path, and those engines are C++/Metal no matter which host language calls them. Rust buys no speed there; it buys portability and a different ecosystem, at the cost of a second toolchain, an FFI layer, and Swift 6 concurrency friction at the boundary. Tauri (WebKit UI) measured 2.5 to 4x the memory of native, ~200 ms slower first paint, and its WKWebView ran `requestAnimationFrame` (animations, JS-driven scrolling, a live level meter) at 60 Hz on this 120 Hz display (section 2.4). Two concrete design rules also fell out of the measurements: use TextKit 2 `NSTextView` for transcripts (a 5 MB document opens in ~230 ms at ~31 MB, where TextKit 1 took 8.8 s and SwiftUI `Text` never rendered 1 MB within 20 s), and draw the floating bar's level meter with Core Animation layers (~1% CPU at 120 Hz versus ~10% for SwiftUI `TimelineView` + `Canvas`). A fully Rust-native UI (GPUI) is fast and is now a serious option (Zed 1.0, Discord's announced rewrite, anarlog's preview), but on macOS it gives up Liquid Glass, TextKit, system controls and `MenuBarExtra`, and its crates.io release is a year stale.

What would flip this (section 9): a committed Windows/Linux roadmap (then Rust core plus native shells, or GPUI), a must-have Rust-only crate, or measured SwiftUI hot paths that still miss budget after AppKit fallbacks.

---

## 1. What "snappy" means for Halo, as budgets

| Dimension | Budget proposed for Halo | Decided mostly by |
|---|---|---|
| Cold launch to usable window | < 400 ms cold, < 250 ms warm; the floating bar must be ready the instant the hotkey fires (app is resident, so this is "show", not "launch") | UI framework, dyld, work done before first frame |
| Hotkey to floating bar visible | < 1 frame after the event (8.3 ms at 120 Hz) | Pre-created `NSPanel`, ordering-in only; any framework can do this if the window is pre-warmed |
| Input to photon in Halo's own UI | Each frame's main-thread work under ~8 ms at 120 Hz | UI framework, our view code |
| End of speech to text inserted in another app | Target p50 < 300 ms for short utterances (see ASR report for real numbers) | ASR engine + VAD endpointing + insertion method (AX vs paste); **not** the UI framework |
| Idle CPU (resident, bar hidden) | ~0% (no timers, no display links) | Our code; every framework tested idles near 0% |
| Idle memory of the UI process | < 60 MB excluding models | UI framework baseline + our caches; models live in separate processes |
| Long transcript scrolling | 120 fps with no hitches > 1 frame on a 2-hour transcript (~100 KB) and still smooth at 5 MB | Text system choice (TextKit 2 vs SwiftUI `Text`/`TextEditor` vs DOM) |

Key insight: the user-visible "dictation feels instant" metric is dominated by the ML pipeline and the insertion path. The UI framework choice cannot rescue a slow ASR path and does not slow down a fast one (an XPC or FFI hop costs microseconds, ASR costs tens to hundreds of milliseconds). So the language decision should be made on UI-side metrics, native-integration cost, and team velocity.

---

## 2. Local measurements (this machine, 2026-11-30)

### 2.1 Method

- **Machine**: Apple M4 Max, 48 GB, macOS 26.1 (25B78), built-in Liquid Retina XDR display. ProMotion confirmed: a `CADisplayLink` delivered 124 callbacks in 1 s.
- **Apps**: minimal 600x400 "hello" windows in each stack, plus content-heavy variants for AppKit/SwiftUI. Versions: Swift 6.2 / Xcode 26.0.1 SDK; Tauri 2.13.0; GPUI 0.2.2 from crates.io (with the `runtime_shaders` feature because the Metal toolchain is not installed); eframe/egui 0.37.0; Slint 1.19.1. Rust built with Rust 1.95.0, `opt-level=3`, thin LTO, stripped. Swift built with `-O`.
- **Launch path**: each binary was wrapped in an ad-hoc-signed `.app` and launched through LaunchServices (`NSWorkspace.openApplication`), the same path as a Dock click, by a Swift harness.
- **Metrics**: `window` = launch call until a layer-0 window owned by the PID is on screen (CGWindowList polled every ~1 ms). `first frame` = in-app timestamp of the first rendered frame (AppKit/SwiftUI: first `CADisplayLink` tick after content is installed, i.e. after the first layout and commit; GPUI: `on_next_frame`; egui: first `ui()` call; Slint: `AfterRendering` notifier; Tauri: JS double `requestAnimationFrame` then `invoke`). `footprint` = `phys_footprint` from `proc_pid_rusage` (the number Activity Monitor calls Memory) at t = 4 s. Helper processes (WebKit WebContent/GPU/Networking, Metal compiler) were attributed via the responsible-PID API. `idle CPU` = CPU time over 8 s with the window static.
- **Runs**: 6 interleaved rounds for hello apps (medians, with min to max); 3 launch runs + 2 scroll runs per content variant. Sections 2.4 and 2.5 launched the binaries directly from a shell (SwiftUI via `open`) because harness-launched WebKit and GPUI windows often did not render at all (apparently occluded behind the user's active windows while the user kept working). The first launch after each build (0.7 to 1.3 s for every stack, including code-signing assessment and, for egui and GPUI-with-runtime-shaders, Metal shader compilation) is excluded from the medians.
- **Scroll test**: once per display-link tick, move the scroll view's clip view by 40 pt (4,800 pt/s, a fast flick) for 480 frames and record tick intervals. A "slow frame" is an interval > 12.5 ms (1.5 frames at 120 Hz). The Tauri variant does the same with `requestAnimationFrame` + `window.scrollTo`. This measures main-thread (or rAF) cadence, not photons, and programmatic scrolling skips trackpad momentum logic, so treat it as a stress proxy.
- **Limits**: hello-world apps measure each framework's floor, not a real app. The machine was the user's live workstation (background apps running), and the M4 Max is far faster than the slowest Mac Halo will support. Absolute numbers will be higher on an M1/8 GB; relative ordering is what matters.

### 2.2 Framework floor: launch, memory, idle CPU (hello world, 6 runs)

| Stack | Window on screen, median [min to max] | First frame | Footprint (app) | Helper processes | **Total footprint** | Idle CPU (median) | Stripped binary |
|---|---|---|---|---|---|---|---|
| AppKit | **214 ms** [185 to 280] | 208 ms | 16.2 MB | none | **16.2 MB** | 0.015% | 0.11 MB |
| SwiftUI (App lifecycle) | 239 ms [189 to 267] | 240 ms | 26.4 MB | none | **26.4 MB** | 0.023% | 0.15 MB |
| GPUI 0.2.2 | 277 ms [247 to 324] | 234 ms | 36.6 MB [28.7 to 45.2] | none | **36.6 MB** | 0.030% | 4.3 MB |
| egui / eframe 0.37 | 246 ms [235 to 443] | 220 ms | 41.8 MB | none | **41.8 MB** | 0.025% (one 3.1% outlier) | 11.8 MB |
| Slint 1.19.1 | 377 ms [364 to 443] | 324 ms | 48.3 MB | none | **48.3 MB** | 0.021% | 11.3 MB |
| Tauri 2.13 (WKWebView) | 291 ms [261 to 345] | **447 ms** [391 to 546] to first painted content | 32.8 MB | 32.8 MB (WebContent ~15, GPU ~10 to 13, Networking ~5) | **65.5 MB** | 0.18% | 7.1 MB |

Reading: native AppKit/SwiftUI is fastest to a painted window and lightest; GPUI and egui are close on launch but carry 1.4 to 1.6x SwiftUI's footprint; Tauri's window appears quickly but content paints ~200 ms later, and it needs 2.5x SwiftUI's memory (4x AppKit's) before any app code exists. Raycast's production numbers point the same way at real-app scale (empty WebView ~50 MB; WebContent 120 to 200 MB hidden). Idle CPU is near zero for everything when nothing animates; idle cost is decided by our code, not the framework.

### 2.3 Long content in AppKit and SwiftUI (macOS 26.1)

Time to first frame excludes the time to generate the test data in memory (reported separately by the app). The hello-world floor is ~210 to 240 ms, so anything near that means the content added ~nothing.

| Content | Container | First frame (excl. data gen) | Footprint | Scroll: fps over 480 frames | Slow frames (> 12.5 ms) | Worst frame |
|---|---|---|---|---|---|---|
| 10k transcript rows | SwiftUI `List` | 244 ms | 34.8 MB | 119.2 to 119.8 | 1 to 3 | 19 ms |
| 100k rows | SwiftUI `List` | 230 ms | 75.3 MB | 119.5 to 119.8 | 1 to 2 | 16 ms |
| 10k rows | SwiftUI `LazyVStack` | 210 ms | 32.1 MB | 119.3 to 119.8 | 1 to 3 | 16 ms |
| 100k rows | SwiftUI `LazyVStack` | 211 ms | 62.3 MB | 119.4 to 119.8 | 1 to 2 | 16 ms |
| 10k rows | SwiftUI `VStack` (non-lazy) **pitfall** | **1,560 ms** | **766 MB** | 119.3 | 1 | 34 ms |
| 100k rows | AppKit `NSTableView` (cell reuse) | 190 ms | 50.3 MB | **120.0** | **0** | 11 ms |
| 0.1 MB transcript (~2 h meeting) | SwiftUI `TextEditor` | 237 ms | 34.6 MB | 118.7 to 119.2 | 1 to 2 | 45 ms |
| 1 MB | SwiftUI `TextEditor` | 352 ms | 48.8 MB | 117.9 to 118.8 | 2 to 8 | 44 ms |
| 5 MB | SwiftUI `TextEditor` | 877 ms | 158.8 MB | 117.6 to 118.3 | 5 to 7 | 45 ms |
| 0.1 MB | `NSTextView`, TextKit 2 | 251 ms | 20.8 MB | 118.8 to 119.3 | 2 | 41 ms |
| 1 MB | `NSTextView`, TextKit 2 | 209 ms | 22.7 MB | 117.6 to 119.3 | 3 to 8 | 33 ms |
| 5 MB | `NSTextView`, TextKit 2 | **227 ms** | **31.4 MB** | 119.0 to 119.3 | 1 to 2 | 41 ms |
| 1 MB | `NSTextView`, TextKit 1 (contiguous layout) | 1,962 ms | 31.6 MB | 119.4 to 119.8 | 1 to 3 | 17 ms |
| 5 MB | `NSTextView`, TextKit 1 (contiguous layout) | **8,819 ms** | 80.9 MB | 118.1 to 119.5 | 2 to 6 | 34 ms |
| 0.1 MB | SwiftUI `Text` in `ScrollView` **pitfall** | 1,077 ms | 87.2 MB | 119.6 to 119.8 | 2 to 3 | 16 ms |
| 1 MB | SwiftUI `Text` in `ScrollView` **pitfall** | **no window within 20 s**, main thread at 100% CPU | 86 MB | n/a | n/a | n/a |

Reading:
- With the right containers, native scrolling held ~120 fps on 100k rows and 5 MB of text. `NSTableView` was perfect (0 slow frames); SwiftUI `List`/`LazyVStack` were within 1 to 3 slow frames of it.
- **TextKit 2 is the right text engine for Halo**: a 5 MB document opens as fast as an empty window and costs ~31 MB, because TextKit 2 lays out only the viewport. TextKit 1 with default contiguous layout spends ~2 s per MB on the main thread before the first frame. SwiftUI `TextEditor` sits in between (and binds the whole string, see section 7).
- The pitfalls are severe: a non-lazy `VStack` over 10k rows cost 1.6 s and 766 MB; a 1 MB SwiftUI `Text` never rendered within 20 s.

### 2.4 WKWebView (Tauri 2.13) frame rate and long-text scrolling

Same 120 Hz display, same synthetic transcript, rendered as one `white-space: pre-wrap` text block; JS measures `requestAnimationFrame` intervals while idle (2 s) and while scrolling 40 px per frame for 480 frames. 2 runs per size, launched directly from a shell.

| Content | rAF rate while idle | Scroll: fps | Frames slower than 12.5 ms | Worst frame | DOM build + first layout |
|---|---|---|---|---|---|
| 0.1 MB | **60.0 fps** (p50 17 ms) | **60.0** | 478 to 479 of 479 (every frame is ~16.7 ms) | 21 ms | 64 to 78 ms |
| 1 MB | **60.0 fps** | **60.0** | 477 to 479 of 479 | 26 ms | 98 to 113 ms |
| 5 MB | 60.0 fps | inconclusive (did not complete in 40 to 90 s in 3 attempts; possibly window occlusion, see note) | n/a | n/a | 248 ms |

Reading: on macOS 26.1, WKWebView inside Tauri delivered `requestAnimationFrame` at **60 Hz on a 120 Hz ProMotion display**, so every JS-driven visual update (animations, live transcript appends, programmatic scroll, a level meter) runs at half the native rate. This matches WebKit bug 294338 (the Safari "prefer 60 fps" flag does not apply to WKWebView on macOS) and Raycast's note that unlocking higher rates needs WebKit feature flags. It contradicts a third-party Tauri plugin README claiming macOS 26 removed the cap. Caveat: user-driven trackpad scrolling goes through WebKit's threaded scrolling, which we did not measure. Note: when a Tauri window opened behind other windows (our LaunchServices harness while the user was working), WebKit's occlusion throttling stopped `requestAnimationFrame` entirely; Raycast disables WebKit occlusion detection for the same reason. A floating dictation bar built in a webview must handle this explicitly.

### 2.5 The floating bar's level meter: CPU while animating

A 32-bar audio-level meter animated every frame in a small 360x90 floating window (what the dictation bar does while you speak). CPU sampled for 8 s after a 3 s settle; 4 rounds; rounds where the animation was not running (window not visible) are excluded.

| Implementation | Frame rate | CPU (app + helpers), median [range] | Footprint while animating |
|---|---|---|---|
| AppKit: 32 `CALayer`s, frames set in a `CADisplayLink` callback, implicit animations off | 120 Hz | **~1.0%** [0.8 to 1.2] | ~17 MB |
| GPUI 0.2.2: 32 `div`s, `window.request_animation_frame()` every render | 120 Hz | ~4.0% [3.3 to 5.3] (3 of 4 rounds) | ~270 MB (see note) |
| Tauri 2.13: 32 `div`s, CSS `transform: scaleY` per rAF | **60 Hz** (cap) | ~3.1% [2.6 to 3.2] (app ~1.4% + WebKit ~1.6%; 3 of 4 rounds) | ~61 MB (app 30 + WebKit 31) |
| SwiftUI: `TimelineView(.animation)` + `Canvas` | 120 Hz | **~9.8%** [9.1 to 13.6] | ~283 MB (see note) |

Reading: Core Animation layers driven by a display link are by far the cheapest way to draw a live meter (and the webview pays ~3x the native CPU at half the frame rate). The idiomatic SwiftUI approach (`TimelineView` + `Canvas`) costs ~10x Core Animation, so the bar's meter should be a `CALayer`/`CAShapeLayer` (or a tiny `MTKView`) wrapped for SwiftUI, and its display link must stop whenever the bar is hidden. Note: footprint jumped to ~270 to 285 MB for both GPU-rendered approaches (GPUI's Metal renderer and SwiftUI `Canvas`) while animating, versus ~17 MB for Core Animation; we did not investigate the cause (likely GPU surface allocations attributed to the process on this XDR display) and flag it for follow-up profiling rather than as a conclusion.

---

## 3. Option-by-option evaluation

Scores are for Halo specifically (macOS-only, Apple Silicon, deep OS integration, local ML). 5 = best.

| Criterion | (1) Pure Swift (AppKit + SwiftUI) | (2) Rust core + Swift UI (UniFFI / swift-bridge) | (3) Tauri 2 (Rust + WKWebView) | (4) Rust-native UI (GPUI; Slint, egui, Dioxus native, Makepad) |
|---|---|---|---|---|
| Warm launch to window (measured) | 5 (AppKit ~214 ms, SwiftUI ~239 ms) | 5 (same UI; static lib adds ~0 at launch) | 3 (window ~291 ms, first painted content ~447 ms) | GPUI 4 (~277 ms window, ~234 ms first frame); egui 5; Slint 3 (~377 ms) |
| Idle footprint (measured, hello world) | 5 (16 to 26 MB) | 5 (+ Rust heap) | 2 (~66 MB across app + 3 WebKit processes) | GPUI 4 (~37 MB); egui 4 (~42 MB); Slint 3 (~48 MB) |
| Idle CPU (hidden or static) | 5 | 5 | 4 | 5 (GPUI, Slint); egui 4 (occasional spikes) |
| 120 Hz scrolling of long content | 5 with List/LazyVStack/NSTableView/NSTextView (measured 119 to 120 fps); 1 with the wrong container (VStack, SwiftUI `Text` on MB strings) | 5 (UI is Swift) | 2 (measured: `requestAnimationFrame` and JS-driven scrolling capped at 60 Hz on a 120 Hz display) | GPUI 5 (Zed's whole design point; virtual lists in gpui-kit); others 3 to 4 |
| Non-activating floating `NSPanel` | 5 (native) | 5 | 3 (`tauri-nspanel` community crate, MIT) | GPUI 4 (`WindowKind::PopUp` already uses `NSWindowStyleMask::NonactivatingPanel`); others 2 (winit, raw objc2) |
| Accessibility API (AXUIElement) + `CGEventTap` + text insertion | 5 (direct C APIs from Swift) | 5 (either side can call them; Rust via `objc2-application-services`, `objc2-core-graphics`) | 4 (objc2 / `rdev` / `enigo` from the Rust side) | 4 (objc2 from Rust) |
| `MenuBarExtra` / status item | 5 (`MenuBarExtra`, `NSStatusItem`) | 5 | 4 (built-in tray API) | 2 (GPUI has no `NSStatusItem`; hand-write with objc2) |
| Liquid Glass (macOS 26+) | 5 (`.glassEffect()`, `GlassEffectContainer`, `NSGlassEffectView`; system controls adopt it automatically) | 5 | 2 (community `tauri-plugin-liquid-glass` 0.1.6 wraps `NSGlassEffectView` behind the webview; no glass controls) | 1 to 2 (GPUI blurs with `NSVisualEffectView`; no `NSGlassEffectView`, no glass controls) |
| Long rich text editing (notes, transcripts) | 4 (TextKit 2 `NSTextView` is strong; SwiftUI `TextEditor` + `AttributedString` is new in 26 and weaker on large docs) | 4 | 4 (contenteditable / ProseMirror / TipTap ecosystem is rich; perf depends on discipline) | GPUI 3 (gpui-kit editor claims 200K-line performance; Zed's editor is GPL so unusable in a closed app); others 2 |
| Swift 6 concurrency interplay | 4 (strict checking is friction but catches races; Swift 6.2+ default-MainActor mode helps apps) | 2 (UniFFI documents only "partial" Swift 6 support; async bindings not yet Sendable, issue #2448) | n/a (Rust async; IPC via JSON) | n/a |
| Developer velocity (Halo team, macOS-only) | 5 (one language, Xcode, previews, Instruments' SwiftUI instrument) | 3 (two toolchains, bindgen step, cross-language debugging) | 3 to 4 (fast UI iteration in web tech; native features cost more; four runtimes if you add Node like Raycast) | 2 to 3 (GPUI API churn; crates.io GPUI 0.2.2 is from 2025-10-22, real users pin Zed git revs) |
| Testing | 4 (Swift Testing, XCTest, XCUITest drives the AX tree) | 4 (cargo test for core + Swift tests) | 4 (Vitest/Playwright-style for UI; WebDriver on macOS via WebdriverIO's embedded driver; `tauri-driver` itself is Windows/Linux only) | GPUI 3 (headless test windows; gpui-kit adds UI integration tests) |
| Binary size (hello, stripped) | 5 (0.11 to 0.15 MB; system frameworks) | 4 (+ a few MB of Rust) | 4 (7.1 MB; uses system WebKit) | GPUI 4 (4.3 MB); egui/Slint 3 (~11 to 12 MB). Irrelevant next to model weights (hundreds of MB to GB). |
| Cross-platform later | 1 | 4 (core ports; rewrite shells) | 5 | GPUI 4 to 5 (macOS, Windows, Linux; web and iOS experimental) |

### 3.1 Pure Swift

Strengths: lowest measured footprint and fastest launch; the only stack where Liquid Glass, TextKit 2, `MenuBarExtra`, `NSPanel`, AX and `CGEventTap` are first-class; the Swift-native ML stack (FluidAudio, mlx-swift-lm, WhisperKit, Apple `SpeechAnalyzer`, MCP Swift SDK) plugs in with no bridge. Weaknesses: SwiftUI on the Mac still has real gaps (Paulo Andrade's widely discussed May 2026 critique, amplified by Gruber; Apple answered some of it with new drag-and-drop and list APIs at WWDC26, while the author maintained in July 2026 that "SwiftUI is now seven years old and it does not make it easy to create great Mac apps"). The mitigation is well known: AppKit owns the app lifecycle, windows, panels and the heavy views; SwiftUI fills in forms, settings, sidebars and cards via `NSHostingView`.

### 3.2 Rust core + native Swift UI

The UI is still Swift, so UI snappiness is identical to option 1. The core gets Rust's strengths (predictable memory, no ARC traffic, fearless concurrency, a large crate ecosystem) but Halo's heavy compute already lives in Metal/ANE kernels, so the measurable speed win is near zero. Costs: a second toolchain and build step (cargo + bindgen + xcframework), a typed boundary that every feature crosses, Swift 6 Sendable friction (section 5), and slower iteration on features that span both sides. This is the right design when there is a second platform or an existing Rust codebase (Ghostty, 1Password, Element X, Raycast's data layer). Neither applies to Halo today.

### 3.3 Tauri 2

Viable (Handy proves it) and fast to build UI in, but it is the slowest-to-paint and heaviest option we measured, its WKWebView ran `requestAnimationFrame` at 60 Hz on a 120 Hz display (so the live meter, streaming transcript and animations run at half rate), it stops rendering entirely when occluded unless you fight WebKit's occlusion throttling, and it needs community plugins plus private-API flags for the native behaviors Halo depends on. Raycast, which went from native to WKWebView, reports higher memory and documents a set of WebKit tricks just to avoid blank frames when showing a window. Tauri 3.0 is in alpha (alpha.6 on 2026-11-06, MSRV Rust 1.95) and adds a CEF (Chromium) runtime option, which would make memory worse, not better. Not recommended for a "snappy first" macOS-only app.

### 3.4 Fully Rust-native UI

**GPUI** is the only Rust UI that is clearly production-grade for a polished desktop app in 2026 (Zed 1.0; Discord and anarlog adopting it; gpui-kit 0.12.0 on 2026-11-30 with 75+ components, AccessKit, virtual lists and a code editor, Apache-2.0). Measured launch and footprint are close to SwiftUI. On macOS it gives up: Liquid Glass and every system control, `MenuBarExtra`, TextKit (its own text stack, IME via `NSTextInputClient`), and SwiftUI's free platform conventions; accessibility arrived upstream only in 2026-05. It also means pinning a Zed git revision and a newer Rust toolchain (anarlog pins Rust 1.98.1). Pick GPUI if Halo must ship on Windows/Linux with one UI codebase and top-tier smoothness.

**Others**: **Slint** 1.19.1 (2026-11-24) measured the slowest launch and highest footprint of the native-rendered options, has a GPLv3 / royalty-free (desktop, non-embedded) / commercial license model, and is strongest on embedded. **egui** 0.37.0 (2026-10-15) launches fast but is immediate-mode with a non-native look; good for internal tools, not a consumer Mac app. **iced** 0.14.0 (2025-12-07), **Makepad** 1.0.0 (2025-05-13) and **Dioxus Native/Blitz** (dioxus 0.7.10 on 2026-11-27; dioxus-native 0.8 still alpha, Blitz self-described pre-alpha in its README) are not mature enough for Halo's native-integration needs.

---

## 4. Real apps: what they chose and what happened

| App | Stack (as of the date cited) | What it tells us for Halo |
|---|---|---|
| **Zed** (1.0 on 2026-04-29; v1.30.2 on 2026-11-25) | Rust + GPUI, its own GPU UI framework (Metal on macOS). GPUI is Apache-2.0; the editor crates are GPL/AGPL. | 120 fps on ProMotion is achievable with a custom GPU UI, but it took a dedicated team years ("Optimizing the Metal pipeline to maintain 120 FPS", 2024-02-07, whose addendum describes a regression that capped GPUI at 60 fps until it was fixed). Upstream GPUI only gained AccessKit accessibility on 2026-05-27 (PR #56065), a web backend 2026-02-26, and an experimental iOS backend 2026-10-14. **[H]** |
| **Ghostty** (1.4.0 on 2026-10-27, supports macOS 27) | Zig core compiled to a C-ABI static library (libghostty), macOS GUI in Swift with AppKit + SwiftUI, GTK on Linux. | The canonical "systems core + native shell" design: "you can get a truly native GUI experience while keeping almost all of your application logic cross-platform" (Hashimoto, 2023-05-27). The point of the core is portability; on macOS the shell is still Swift. libghostty-vt 1.0 shipped 2026-11-06 (secondary coverage **[M]**). |
| **Raycast** (2.0 public beta, deep dive dated 2026-05-14) | v1: pure native Swift/AppKit. v2: Swift/AppKit host + one React/TypeScript UI in WKWebView (WebView2 on Windows) + a long-lived Node backend + Rust for the data layer and a custom file indexer. | The best primary data on a native-to-webview move. Raycast reports v1 at ~200 to 300 MB and v2 at ~350 to 450 MB in a similar scenario (WebContent 120 to 200 MB while hidden, Node 150 to 200 MB, Swift shell ~40 MB, empty WebView baseline ~50 MB). They had to hide windows at `alphaValue = 0`, disable WebKit occlusion detection, and use `_doAfterNextPresentationUpdate` to avoid blank or stale frames, and they note a 60 FPS cap that needs WebKit feature flags to lift. The motivation was Windows ("twice the work"), not speed. They rejected Tauri for "less control on the native side". **[H]** |
| **Warp** (client open-sourced late April 2026) | Rust + its own GPU UI framework (warpui, MIT; rest AGPL-3.0), originally Metal-only, started with Nathan Sobo (who went on to co-found Zed and build GPUI). Tried Electron first. | Same lesson as Zed: performance-first apps that leave the platform toolkit end up owning a UI framework. **[H]** for license split, **[M]** for history (2021 blog). |
| **Handy** (v0.10.2 on 2026-11-24; 40.9k stars; MIT) | Tauri 2.11.5 + React/TypeScript; `macos-private-api` feature; `tauri-nspanel` for the overlay; `objc2`/`objc2-app-kit` for native calls; `rdev` (event tap) and `enigo` (keystroke synthesis); `transcribe-cpp` (ggml) with Metal. | A well-liked dictation app ships on Tauri, so Tauri is viable. But every Wispr-style native behavior is a plugin or hand-written objc2, and the live mic-level overlay is where WebKit costs show up: v0.9.0 (2026-07-01) "eliminate WebKitWebProcess memory leak from overlay mic-level events" and v0.9.1 (2026-07-10) "throttle mic-level IPC to mitigate WebKitWebProcess memory leak". (The process name suggests WebKitGTK on Linux; macOS impact is not established **[M]**.) |
| **anarlog** (ex-Hyprnote, briefly "Char"; fastrepl; MIT) | Shipping desktop app: Tauri. Repo now also contains `apps/desktop-gpui`, an "opt-in, standalone native package" on GPUI pinned to a Zed git revision (needs Rust 1.98.1 because crates.io GPUI is stale), with `swift-rs` and Swift code for macOS pieces (local LLM, dictation UI crate). README tagline: "native Rust/GPUI alternative to Granola". | A direct competitor in Halo's meeting-notes niche is migrating from WebKit to a native GPU UI for responsiveness, and still needs Swift for platform-specific pieces. GPUI work there started around 2025-12. **[H]** (repo contents) |
| **VoiceInk** (v2.27 on 2026-11-11; GPL-3.0) | Pure Swift (SwiftUI + AppKit). FluidAudio (Parakeet on ANE), `mlx-swift` + `mlx-swift-lm` for local LLM "Refine", run inside a dedicated XPC service (`VoiceInkRefineXPC`), Sparkle updates. | Closest open analog to Halo's dictation half; all-Swift; isolates LLM inference out of the UI process. GPL-3.0: study the architecture, do not copy code. **[H]** |
| **1Password 8** | Mac: Rust core + Electron (TypeScript/React) UI. iOS: SwiftUI + the same Rust core. They ran SwiftUI and Electron Mac frontends in parallel for 6+ months and chose Electron for cross-platform parity. | Correction to the brief: the Mac app is **not** native UI. The Rust core is the portable asset; the Mac UI decision was a staffing/parity decision and drew sustained criticism from Mac users. Sources are 2021 to 2022 **[M]**. |
| **Discord "Phoenix"** (announced 2026-11; InfoQ 2026-11-19) | Desktop: Electron to Rust + GPUI. Mobile: React Native to native views over a shared Rust core. Web keeps HTML with logic in WASM. | Early internal numbers: ~290 MB RAM with two accounts, "near-instant" cold start vs 5.5 s on Electron. InfoQ also notes GPUI lacks what browsers give for free (text layout, IME, screen-reader hooks, RTL), which teams must build or integrate. Early and self-reported **[M]**. |
| **Wispr Flow** | Reported as Electron by a third-party scanner; ~800 MB idle per user reports and competitor pages. | The incumbent is heavy; any native or GPUI build is roughly an order of magnitude lighter. **[L]** |
| **Element X iOS** | SwiftUI on top of `matrix-rust-sdk` via UniFFI; Element contributed UniFFI async support. | Rust core + SwiftUI works in production at scale; the motivation was sharing with Android, not speed. **[M]** |

Pattern: every team that adopted a Rust (or Zig) core did it for **portability or an existing Rust codebase**, and kept or wanted a native shell for feel. Every team that adopted a webview UI did it for **cross-platform UI velocity** and paid in memory and native-polish work. The teams that chased raw UI speed beyond what the platform toolkit gives them (Zed, Warp, now Discord and anarlog) built or adopted a custom GPU UI and accepted owning text, IME and accessibility.

---

## 5. FFI overhead and Swift 6 concurrency interplay

This section only matters if Halo adopts option 2 (or adds a Rust module later).

### 5.1 How big is the overhead, really?

Measured locally: UniFFI 0.33.0, Rust 1.95 release + thin LTO, static library linked into a Swift 6.2 `-O` executable (Swift 6 language mode), M4 Max. Two runs, which agreed within ~15%.

| Call | Cost per call | What it means for Halo |
|---|---|---|
| Swift function call (`@inline(never)`) | 0.8 ns | baseline |
| Plain C ABI call into Rust (`extern "C"`) | 1.0 to 1.1 ns | the floor for any Rust/Swift FFI |
| UniFFI `noop()` / `add(u64, u64)` | **3.7 to 4.8 ns** | negligible; BoltFFI's README figure of 1,416 ns for a UniFFI noop did **not** reproduce for Swift here |
| UniFFI object method (`Arc` handle) | 13 to 14 ns | negligible |
| UniFFI `String` round trip, 64 B / 4 KB | ~140 ns / ~380 ns | fine for text events |
| UniFFI `async fn` awaited from Swift | ~210 ns | fine for coarse async operations |
| UniFFI `Vec<f32>` of 320 samples (20 ms of 16 kHz audio) | ~2.4 µs | 50 calls/s = ~0.01% of a core; still, prefer bytes |
| UniFFI `Vec<f32>` of 16,000 samples (1 s of audio) | ~108 µs (~6.8 ns/sample, serialized) | use zero-copy bytes for audio |
| UniFFI zero-copy `&[u8]`, 64 KB (includes Rust summing the bytes) | ~1.1 µs | the right path for audio buffers |
| UniFFI returning 100 records (`{u64,u64,u32,String}`) | ~105 µs (~1 µs/record) | OK |
| UniFFI returning 10,000 records | **~10.4 ms** | more than a 120 Hz frame: never on the main actor; page results |

Conclusion: FFI overhead is not a reason to avoid Rust (a few nanoseconds per call), and not a reason to choose it either. The only real cost is bulk structured data (about 1 µs per record with a string), which a sane API design avoids: page queries, keep big data on one side, pass audio as bytes or through shared ring buffers.

### 5.2 Binding generators compared

| Tool | Version / date | Model | Swift 6 / async | Notes |
|---|---|---|---|---|
| **UniFFI** (Mozilla, MPL-2.0) | 0.33.0, 2026-11-20 | Proc-macros (or UDL) generate Swift + C header + modulemap; values cross through a serialized `RustBuffer` except primitives, objects (handles), and since 0.32.0 (2026-06-30) zero-copy `&[u8]` arguments; 0.33.0 adds zero-copy `&mut [u8]` for sync functions | Docs: "partial support for Swift 6 ... most generated code will conform to `Sendable` ... async code will not conform" (issue #2448, open since 2025-02-21). Foreign-implemented traits must be `Sendable`. Strict-concurrency fixes keep landing (0.31.2, 0.33.0). | Most battle-tested: built by Mozilla for Firefox's shared Rust components, used by Element X (matrix-rust-sdk). Async Rust maps to Swift `async`. |
| **swift-bridge** (Apache-2.0/MIT) | 0.1.59, 2026-01-06 | Bridge module declared inline in Rust; generates Swift + C; "None of its generated FFI code uses object serialization, cloning, synchronization" | Supports async functions; less Swift 6 documentation | Pre-1.0, single main maintainer, slower cadence. |
| **BoltFFI** (MIT) | 0.32.1, 2026-10-30 | Zero-copy for primitives and POD structs; strings/collections encoded | Unknown | README claims "up to 1,000x faster than UniFFI" (noop 1,416 ns vs <1 ns). Young project; treat as a vendor claim until reproduced. |
| **Plain C ABI** (`extern "C"` + cbindgen, Ghostty-style) | n/a | Hand-written header + modulemap | You write the Sendable story yourself | Fastest and simplest for a small, hot, primitive-heavy API (audio frames in, events out). |
| **swift-rs** | 1.0.x | Call **Swift from Rust** | n/a | What anarlog uses for its macOS-only Swift pieces under GPUI. |

### 5.3 Swift 6 concurrency at the boundary

- Rust objects exposed by UniFFI must be `Send + Sync` and become Swift classes holding an opaque handle, emitted as `@unchecked Sendable` (verified in our generated bindings: `open class Counter: CounterProtocol, @unchecked Sendable`). That is honest only if the Rust side is really thread-safe, so design the core API around `Arc<…>` + interior synchronization or message passing.
- Callbacks from Rust into Swift (foreign traits / callback interfaces) arrive on Rust threads. In Swift 6 they must be `Sendable`, and UI updates must hop to the main actor explicitly (`Task { @MainActor in … }` or `MainActor.assumeIsolated` only when you are sure). Getting this wrong produces data-race diagnostics or runtime isolation crashes.
- Async Rust functions become Swift `async` functions polled through UniFFI's future protocol; the Rust side needs an executor (UniFFI can wrap with `async_compat` for tokio). Cancellation propagates, but each await crosses the FFI several times; fine for coarse operations (load model, run query), wasteful for per-sample work.
- Recommended pattern if Halo ever adds a Rust core: **coarse-grained, message-based API** (commands in, events out over a channel), not chatty fine-grained calls. The CAD-engine write-up linked in section 10 and Ockam's Portals app both converged on this. Keep audio in shared ring buffers or `&[u8]` zero-copy calls, not per-sample calls.

---

## 6. Where the ML engines fit (and the "VLM engine" question)

The user said "use a VLM engine to run a huggingface model if you have to". I read "VLM engine" as **vLLM** (the inference server) and also cover the general point; if "VLM" meant vision-language models, the architecture conclusion is the same. Engine selection itself is covered in `11-inference-engines.md` (which treats both readings and recommends `mlx-swift-lm` in-app plus an XPC helper for large models) and the speech stack in `04-asr-models.md` and `12-rust-asr-audio.md` (which recommends a Swift-native speech path with no Rust). This report is consistent with both.

**The engines are not written in the app's language.** On Apple Silicon every serious engine is C++/Metal (or Core ML on the ANE) underneath:

| Engine | Language of the hot path | Host bindings | Latest release seen | Notes for Halo |
|---|---|---|---|---|
| MLX / mlx-lm | C++ + Metal kernels | Python (`mlx-lm` v0.32.2, 2026-10-16), Swift (`mlx-swift-lm` 3.33.0, 2026-11-17), Rust (`mlx-rs` v0.34.0, 2026-11-04, community) | see left | Python `mlx-lm` has the widest HF architecture coverage; Swift port lags it (sibling report covers coverage). |
| llama.cpp | C/C++ + Metal | C API, used from any language | v1.1.0, 2026-11-26 | GGUF; broad HF coverage via conversion; easy to embed or run as `llama-server`. |
| vLLM on Mac (`vllm-metal`) | Python; MLX does inference, PyTorch loads weights | OpenAI-compatible HTTP server | v0.34.0, 2026-11-25 (blog "concurrent serving", 2026-09-22) | Built for multi-request serving; Docker's own test found llama.cpp ~1.2x faster single-stream on Llama 3.2 1B 4-bit **[M]**. Ships a full Python + PyTorch runtime: wrong thing to embed in a snappy app; acceptable as an optional sidecar. |
| mistral.rs | Rust + Metal (via candle) | Rust, Python, HTTP | v0.9.5, 2026-10-19 | The main Rust-native option with HF loading; would be the reason to add a Rust module if it covers models MLX-Swift cannot. |
| candle | Rust + Metal | Rust | active (2026-11) | Lower-level building block. |

Implications:

1. **Language does not change tokens/second or ASR latency.** Swift, Rust and Python all call the same Metal kernels; the host only orchestrates. The parallel ASR/LLM reports should pick engines on measured speed and model coverage; this report only constrains *where they run*.
2. **Run LLM inference out of the UI process.** Load an LLM in an XPC service (VoiceInk does exactly this with MLX in `VoiceInkRefineXPC`). Benefits: the UI process keeps a small footprint and never stalls on a multi-GB weight load; the service can be killed to give memory back or relaunched after a crash; a jetsam event under memory pressure does not take the dictation UI down; swapping "any HF model" engine (MLX-Swift in-process in the service, `llama-server`, or an optional Python `mlx-lm`/`vllm-metal` sidecar) does not touch the app.
3. **ASR can stay in-process or go to its own XPC service.** The XPC hop is microseconds against tens to hundreds of milliseconds of inference, so latency is not the deciding factor; isolation and memory accounting are. Start in-process for simplicity, measure, and move it if footprint or crash isolation demands.
4. **"Any HuggingFace model" is an engine-coverage problem, not a UI-language problem.** If the best coverage ends up being Python `mlx-lm`, run it as a managed sidecar process with a local HTTP/stdio protocol, never inside the UI process.

---

## 7. SwiftUI performance pitfalls and how to avoid them

Numbers below refer to the measurements in section 2 (macOS 26.1, M4 Max, 120 Hz built-in display).

1. **Never put unbounded data in a non-lazy container.** `ScrollView { VStack { ForEach(10_000 rows) } }` took ~1.6 s to first frame and ~770 MB footprint; the same rows in `LazyVStack` reached first frame in ~210 ms at ~32 MB, and 100k rows in `LazyVStack` or `List` reached first frame in ~210 to 230 ms (excluding data generation), the same as an empty window, at 62 to 75 MB. All lazy options then scrolled at ~120 fps with 0 to 3 slow frames out of 480. WWDC25 says macOS 26 lists of 100k+ items load 6x faster and update up to 16x faster than before, so do not extrapolate older SwiftUI list horror stories to macOS 26.
2. **Stable identity.** Use `Identifiable` models with stable IDs. Avoid `id: \.self` on large or non-unique values, `.id(UUID())` (forces view recreation every update), and `AnyView` in rows. Keep row views small; no `GeometryReader` in rows.
3. **Observation granularity.** `@Observable` tracks the exact properties a body reads. Reading a whole collection (or a helper that touches it) makes every row depend on it, so one change re-runs every row; WWDC25 "Optimize SwiftUI performance with Instruments" fixes this with a per-item observable view model and `@ObservationIgnored` on the dictionary that holds them. For Halo: the live partial transcript, the audio level, and the recording timer each get their own tiny observable object read only by the leaf view that displays it. Never hang them off a root model that the whole window reads.
4. **Keep high-frequency values out of the environment.** Every environment reader is checked on every environment change (WWDC25 306). Audio levels, timers and geometry do not belong in `EnvironmentValues`.
5. **Cheap `body`.** No formatter creation, sorting, regex, or `AttributedString` building inside `body`. Precompute in the model when the data changes and cache (the WWDC25 example moved `MeasurementFormatter` creation out of `body`). Note: since WWDC26, classes stored in `@State` are initialized lazily once (back-deployed to macOS 14), which removes one old footgun.
6. **Long transcripts: do not use SwiftUI `Text` on big strings.** A single `Text` holding 1 MB inside a `ScrollView` is laid out eagerly (section 2 numbers). Use TextKit 2 `NSTextView`.
7. **`TextEditor` is fine for short fields, not for documents.** It binds the entire `String` (or, new in macOS 26, `AttributedString`), so edits round-trip the whole value through SwiftUI. In our test it opened 5 MB in ~0.85 to 0.92 s (excluding data generation) at ~140 to 165 MB, versus ~0.23 s and ~31 MB for TextKit 2 `NSTextView` (section 2.3). Older forum reports describe slow typing at ~350 to 400K characters. For Halo's notes editor and transcript view, wrap `NSTextView` (TextKit 2) with `NSViewRepresentable`, or host it directly in AppKit.
8. **TextKit 2 caveats.** It lays out only the viewport and estimates the rest, so the document height and scroller thumb can shift as you scroll; forcing `ensureLayout` over large ranges to jump to a far location can take seconds on large documents (Apple forums); custom `NSTextLayoutFragment` drawing has had redraw bugs. Mitigations: segment transcripts (one paragraph per utterance), jump with `scrollRangeToVisible` on small ranges, and keep TextKit 1 (`NSTextView(usingTextLayoutManager: false)`) as a fallback for views that need exact full-document layout (for example print/export).
9. **Streaming appends.** Coalesce ASR partials to display cadence (or 10 to 20 Hz), apply them as `NSTextStorage` edits inside `beginEditing()`/`endEditing()`, replace only the trailing "unstable" range, and never re-assign the whole string.
10. **Concurrency defaults.** With Swift 6.2+ "approachable concurrency" (nonisolated async functions run on the caller's actor by default) and optional default `MainActor` isolation, heavy work silently stays on the main actor unless you mark it `@concurrent` or move it to another actor. Audit with the Instruments SwiftUI instrument (Update Groups, Long View Body Updates, Cause and Effect graph) and Time Profiler, in Release builds.
11. **Per-frame animation: use Core Animation, not `TimelineView` + `Canvas`.** For the dictation bar's level meter we measured ~1% CPU with 32 `CALayer`s driven by a display link versus ~10% with `TimelineView(.animation)` + `Canvas` (section 2.5). Wrap the layer-backed view with `NSViewRepresentable`, and invalidate the display link when the bar hides.
12. **Mac-specific SwiftUI regressions happen** (forum thread: "macOS 15.5 destroys SwiftUI Table Performance"). The AppKit-lifecycle architecture lets us swap a single view to AppKit when that happens.

---

## 8. Recommended architecture for Halo

### 8.1 Decision

Build Halo as a **native Swift app**: AppKit owns the lifecycle, windows, panels, menus and the two hot surfaces (transcript view, notes editor); SwiftUI renders everything else inside `NSHostingView`/`NSHostingController`; ML engines run in **separate processes** (XPC services, plus an optional sidecar for engines that need Python). Rust is not in v1. Keep a C-ABI seam so a Rust module can be added if a specific crate earns it (section 9).

Reasons, in order of weight:

1. **It wins or ties every UI-side snappiness metric we measured** (section 2) and has the lowest memory floor, which matters for an always-resident dictation app.
2. **Halo's differentiating features are macOS-native features**: non-activating floating bar, AX-based insertion into any app, event taps for push-to-talk, menu bar presence, Liquid Glass, TextKit 2 editing. In Swift these are direct API calls; in every other option they are bridges, plugins or hand-written objc2.
3. **The fast paths are in Metal/ANE kernels either way.** Rust adds no tokens/second and no ASR speed. The sibling reports' engine picks (FluidAudio on the ANE in `04`/`12`, `mlx-swift-lm` in `11`, transcribe.cpp/llama.cpp via C, MCP Swift SDK in `06`) are Swift-first or C, so Swift avoids an FFI layer entirely; `12-rust-asr-audio.md` independently concluded "no Rust in the speech path".
4. **One language, one toolchain** keeps velocity high and lets Instruments' SwiftUI instrument, Time Profiler and the Swift 6 race checker see the whole app.

### 8.2 Process layout

```
Halo.app  (Swift; AppKit lifecycle; SwiftUI views)          ~20 to 60 MB target
 ├─ HotkeyMonitor     CGEventTap / RegisterEventHotKey, on its own thread + run loop
 ├─ AudioCapture      AVAudioEngine or AUHAL tap -> lock-free ring buffer (no allocs/locks in callback)
 ├─ DictationBar      pre-created NSPanel (.nonactivatingPanel, level .floating/.statusBar),
 │                    ordered in/out, never created on hotkey; level meter drawn with CALayer / Metal
 ├─ TextInserter      AXUIElement set-value / selected-text; paste fallback with pasteboard restore
 ├─ MainWindow        NSWindow + NSSplitView; SwiftUI sidebar/inspector; NSTableView or
 │                    LazyVStack for meeting lists; NSTextView (TextKit 2) for transcripts and notes
 ├─ MenuBar           NSStatusItem / MenuBarExtra
 ├─ Store             SQLite (GRDB or SQLite.swift) + FTS5; context graph tables; all off-main
 └─ XPC clients  ───────────────┐
                                │ (XPC, Codable or raw Data; microsecond overhead)
HaloASR.xpc (optional split)    │  FluidAudio / Core ML (ANE) or parakeet-mlx; streaming partials
HaloLLM.xpc                     │  mlx-swift-lm (or llama.cpp) ; model swap = restart service
HaloAgent.xpc (or in LLM svc)   │  MCP client(s), tool sandboxing, long-running agent loops
Optional sidecar: python mlx-lm / vllm-metal / llama-server over localhost, for "any HF model"
```

Rules that keep it snappy:

- **Nothing heavy on the main actor.** Model loads, SQLite queries, graph updates, file I/O, tokenization: all on background actors or in XPC services. With Swift 6.2+ "default MainActor isolation" for the app target, mark compute with `@concurrent` (or put it in a non-main actor) explicitly.
- **Pre-warm, then show.** Create the floating `NSPanel` at launch, keep it ordered out, keep the audio engine prepared (not running), keep the ASR model resident if memory allows. Hotkey handling then only orders the panel in and starts the tap.
- **No always-on timers or display links.** The level meter runs only while the bar is visible; stop the display link when hidden. Our idle-CPU measurements show every framework idles near 0% when nothing animates, so idle cost is entirely our discipline.
- **Text surfaces in TextKit 2 `NSTextView`**, wrapped for SwiftUI with `NSViewRepresentable` only at the boundary. Append streaming transcript text with `NSTextStorage` edits (batched per frame), never by re-binding a whole `String`.
- **Lists**: `NSTableView` (cell reuse) or SwiftUI `List`/`LazyVStack` with stable IDs and per-row observable models; never `VStack` over unbounded data.
- **Measure in CI**: launch time (XCTest `XCTApplicationLaunchMetric`), memory (`XCTMemoryMetric`), and scroll hitches (signpost-based `XCTOSSignpostMetric` intervals, or a display-link harness like the one used in section 2). Fail the build on regressions.

### 8.3 Keep the Rust door open (cheaply)

- Put the "core" logic that might one day be shared (context graph rules, transcript post-processing, prompt templates, MCP tool schemas) behind Swift protocols in a separate Swift package with no UI imports. If a Rust implementation is ever justified, it can sit behind the same protocol via UniFFI without touching UI code.
- Prefer file formats and protocols that are language-neutral (SQLite schema, JSON-RPC to services) so a Rust or Python service can replace a Swift one.

### 8.4 Toolchain note

The dev machine is on macOS 26.1 / Xcode 26.0.1 / Swift 6.2, which is a year behind: Xcode 27 shipped 2026-09-14, Swift 6.4 on 2026-09-15, and Xcode 27.1 (with Swift 6.4) requires macOS 26.6 or later. WWDC26 SwiftUI changes (lazy `@State` class init, ContentBuilder type-checking speedups, new list and drag-and-drop APIs) need the newer SDK. Plan to move to macOS 26.6+ and Xcode 27.x before writing production code, and decide the minimum deployment target (macOS 26 keeps Liquid Glass and `TextEditor`-with-`AttributedString` unconditional). Installing the Metal toolchain (`xcodebuild -downloadComponent MetalToolchain`) is also needed for any precompiled `.metal` shaders (it is missing on this machine).

---

## 9. What would change the recommendation

| Trigger | New recommendation |
|---|---|
| Windows (or Linux) becomes a committed goal within ~12 months | **Rust core + native shells** (Ghostty/1Password-iOS/Element X pattern): move audio pipeline orchestration, store, context graph and agent into a Rust crate exposed with UniFFI; keep the Swift macOS shell from this plan; write a WinUI/C# or GPUI Windows shell. If the team prefers one UI codebase across desktops and accepts losing Liquid Glass and system controls on macOS, **GPUI** (with gpui-kit) for the main window, with small Swift/objc2 pieces for the floating panel, menu bar and AX. |
| A must-have engine or library only exists in Rust (e.g. mistral.rs covers HF architectures that MLX-Swift and llama.cpp do not; or a Rust-only graph/search engine) | Add **one Rust module behind a protocol**, exposed via UniFFI (or a plain C ABI with cbindgen for hot, simple calls), or run it as a separate process. Do not move the UI. |
| Measured SwiftUI hot paths still miss the 8.3 ms frame budget after moving them to AppKit (`NSTableView`, `NSTextView`) | Profile first (Instruments SwiftUI instrument, Cause and Effect graph). If AppKit itself is the limit (unlikely given section 2), consider a GPUI- or Metal-rendered view for that one surface only. |
| The team is Rust-heavy and Swift-light | Option 2 (Rust core + thin Swift shell) becomes a velocity choice, not a speed choice. Keep the shell native. |
| Apple ships breaking SwiftUI regressions on the Mac (as reported for `Table` on macOS 15.5) | Shift more views to AppKit; the AppKit-lifecycle design already allows that per view. |
| Memory budget for models gets tight (e.g. 16 GB Macs running ASR + 8B LLM) | Keep the architecture, tighten process isolation: ASR in its own XPC service, LLM service launched on demand and terminated after idle. |

Things that would **not** change it: Rust being "faster" in microbenchmarks (the hot loops are Metal/ANE), FFI call overhead (negligible at Halo's call rates, section 5), or binary size (dominated by models).

---

## 10. Sources

Dates are publication or release dates; "seen" means the state observed on 2026-11-30.

**Local evidence (this report)**
- Benchmark sources, harness and raw JSONL results: session scratchpad `archbench/` (not committed; see section 2.1 for method). Toolchains: Xcode 26.0.1 / Swift 6.2 (system), Rust 1.95.0 installed into an isolated `RUSTUP_HOME` in the scratchpad (the user's default toolchain, 1.90.0, was not changed).

**Real apps and frameworks**
- Raycast, "A Technical Deep Dive Into the New Raycast", 2026-05-14. https://www.raycast.com/blog/a-technical-deep-dive-into-the-new-raycast **[H]**
- Zed, "Leveraging Rust and the GPU to render user interfaces at 120 FPS", 2023-03-07. https://zed.dev/blog/videogame **[H]**
- Zed, "Optimizing the Metal pipeline to maintain 120 FPS in GPUI", 2024-02-07. https://zed.dev/blog/120fps **[H]**
- Zed, "Zed is 1.0", 2026-04-29. https://zed.dev/blog/zed-1-0 **[H]**
- Zed repo: GPUI AccessKit PR #56065 merged 2026-05-27; `gpui_web` 2026-02-26; `gpui_ios` 2026-10-14; `crates/gpui_macos/src/window.rs` (NSPanel with `NonactivatingPanel`, `NSVisualEffectView`, no `NSGlassEffectView`/`NSStatusItem`). https://github.com/zed-industries/zed **[H]**
- crates.io: gpui 0.2.2 (2025-10-22), tauri 2.13.0 (seen 2026-11-28) and 3.0.0-alpha.6 (2026-11-06), eframe 0.37.0 (2026-10-15), slint 1.19.1 (2026-11-24), iced 0.14.0 (2025-12-07), makepad-widgets 1.0.0 (2025-05-13), dioxus 0.7.10 (2026-11-27), uniffi 0.33.0 (2026-11-20/25), swift-bridge 0.1.59 (2026-01-06), boltffi 0.32.1 (2026-10-30), tauri-nspanel 2.1.1 (2026-10-08), objc2-app-kit 0.3.2 (2025-10-04). https://crates.io **[H]**
- GPUI Kit (longbridge/gpui-kit) README, v0.12.0 2026-11-30, Apache-2.0. https://github.com/longbridge/gpui-kit **[H]** for features list as stated by the project, **[M]** for performance claims.
- Mitchell Hashimoto, "Integrating Zig and SwiftUI", 2023-05-27. https://mitchellh.com/writing/zig-and-swiftui **[H]**
- Ghostty 1.4.0 release notes, 2026-10-27. https://ghostty.org/docs/install/release-notes/1-4-0 **[H]**; libghostty-vt 1.0 (2026-11-06) via secondary coverage, e.g. https://runtimewire.com/article/libghostty-1-0-mitchell-hashimoto-stable-c-abi **[M]**; "Libghostty Is Coming", 2025-09-22. https://mitchellh.com/writing/libghostty-is-coming **[H]**
- Warp open-source client (warpui MIT, rest AGPL-3.0), late April 2026. https://github.com/warpdotdev/warp ; https://thenewstack.io/warp-open-source-client/ **[H]**; "How Warp Works" (2021). https://www.warp.dev/blog/how-warp-works **[M]**
- Handy repo, `src-tauri/Cargo.toml` and releases v0.9.0 (2026-07-01), v0.9.1 (2026-07-10), v0.10.2 (2026-11-24). https://github.com/cjpais/Handy **[H]**
- anarlog repo (`apps/desktop-gpui`, README), seen 2026-11-30; Char rename post. https://github.com/fastrepl/anarlog ; https://char.com/blog/hyprnote-is-now-char **[H]**
- VoiceInk repo (GPL-3.0; `VoiceInkRefineXPC`; Package.resolved), v2.27 2026-11-11. https://github.com/Beingpax/VoiceInk **[H]**
- 1Password 8 architecture: https://blog.1password.com/1password-8-the-story-so-far ; Six Colors and 9to5Mac coverage (2021 to 2022). **[M]**
- Discord "Phoenix" rewrite, InfoQ, 2026-11-19. https://infoq.com/news/2026/11/discord-rust-rewrite-gpui-zed **[M]**
- Wispr Flow stack and memory (third-party scanner and competitor pages): https://desktopinsights.com/apps/wispr-flow ; https://spokenly.app/blog/wispr-flow-review **[L]**
- Element X iOS (SwiftUI + matrix-rust-sdk via UniFFI): https://element.io/blog/deep-dive-into-element-x **[M]**

**Apple platform**
- WWDC25 "What's new in SwiftUI" (session 256): macOS lists of 100k+ items load 6x faster, update up to 16x faster; `TextEditor` + `AttributedString`; `glassEffect`. https://developer.apple.com/videos/play/wwdc2025/256/ **[H]**
- WWDC25 "Optimize SwiftUI performance with Instruments" (session 306). https://developer.apple.com/videos/play/wwdc2025/306/ **[H]**
- WWDC26 "What's new in SwiftUI" (session 269): lazy `@State` class init back-deployed to macOS 14, AsyncImage caching, ContentBuilder type-checking speedups. https://developer.apple.com/videos/play/wwdc2026/269 **[H]**
- `NSGlassEffectView` is public API, `API_AVAILABLE(macos(26.0))`, verified in the local macOS 26 SDK header `AppKit.framework/Headers/NSGlassEffectView.h`. **[H]** (The `tauri-plugin-liquid-glass` README calls it private; the SDK header says otherwise.)
- Swift 6.4 released 2026-09-15; Xcode 27 (27A266a) 2026-09-14; Xcode 27.1 requires macOS 26.6+. https://www.swift.org/blog/ ; https://developer.apple.com/news/releases/?id=09142026h ; https://developer.apple.com/documentation/xcode-release-notes/xcode-27_1-release-notes **[H]/[M]**
- Swift 6.2 approachable concurrency: https://www.infoq.com/news/2025/08/swift62-approachable-concurrency ; https://donnywals.com/exploring-concurrency-changes-in-swift-6-2 **[M]**
- SwiftUI-on-Mac critique: Paulo Andrade (May, June and July 2026) via https://mjtsai.com/blog/2026/05/08/building-shopie-for-mac-with-swiftui/ and https://daringfireball.net/linked/2026/07/12/andrade-swiftui ; MacGeneration on WWDC26 responses https://www.macg.co/macos/2026/07/swiftui-en-manque-de-maturite-sur-mac-apple-apporte-de-nouvelles-reponses-309799 **[M]**
- TextKit 2 large-document issues (Apple Developer Forums): https://developer.apple.com/forums/thread/761364 ; https://developer.apple.com/forums/thread/729491 ; https://developer.apple.com/forums/thread/797770 **[M]**
- SwiftUI `TextEditor` large-string slowness (older reports): https://developer.apple.com/forums/thread/672909 **[L/M]**
- "macOS 15.5 destroys SwiftUI Table Performance": https://developer.apple.com/forums/thread/784845 **[L]**
- `tauri-plugin-macos-fps` 0.1.0 README (claims macOS 26 removed the WKWebView 60 fps cap; our macOS 26.1 measurement disagrees). https://docs.rs/crate/tauri-plugin-macos-fps/0.1.0/source/README.md **[L]**
- WKWebView frame-rate cap on ProMotion Macs: WebKit bug 294338 https://bugs.webkit.org/show_bug.cgi?id=294338 ; Apple forums https://developer.apple.com/forums/thread/773222 ; Raycast deep dive (above) **[M]**, plus our own measurement (section 2) **[H]**

**FFI and engines**
- UniFFI Swift docs ("partial support for Swift 6"; async not Sendable, issue #2448 opened 2025-02-21, still open). https://mozilla.github.io/uniffi-rs/latest/swift/overview.html ; https://github.com/mozilla/uniffi-rs/issues/2448 **[H]**
- UniFFI CHANGELOG (0.29.0 2025-02-06 through 0.33.0 2026-11-20; zero-copy `&[u8]` in 0.32.0 2026-06-30). https://github.com/mozilla/uniffi-rs/blob/main/CHANGELOG.md **[H]**
- BoltFFI README (claims up to 1,000x faster than UniFFI). https://github.com/boltffi/boltffi **[L]** as a claim; compare with our measurement in section 5.
- swift-bridge README. https://github.com/chinedufn/swift-bridge **[M]**
- Message-passing Rust/Swift boundary write-ups: "Building a Rust-to-Swift FFI Bridge for a Production CAD Engine" https://forgeandcode.pages.dev/blog/building-rust-swift-ffi-bridge ; Ockam, "How we built a Swift app that uses Rust" (tried Tauri first) https://dev.to/build-trust/how-we-built-a-swift-app-that-uses-rust-102f **[M]**
- vLLM-metal: https://vllm.ai/blog/2026-09-22-vllm-metal-v0-28-0 ; https://www.docker.com/blog/docker-model-runner-vllm-metal-macos/ ; repo release v0.34.0 2026-11-25. **[M]**
- Engine repos and releases (seen 2026-11-30): mlx-lm v0.32.2, mlx-swift-lm 3.33.0, llama.cpp v1.1.0, mistral.rs v0.9.5, mlx-rs v0.34.0. https://github.com/ml-explore/mlx-lm ; https://github.com/ml-explore/mlx-swift-lm ; https://github.com/ggml-org/llama.cpp ; https://github.com/EricLBuehler/mistral.rs ; https://github.com/oxiglade/mlx-rs **[H]**
- Slint licensing: https://slint.dev/pricing **[H]**
- Tauri WebDriver on macOS (WebdriverIO embedded driver; `tauri-driver` Windows/Linux only): https://v2.tauri.app/develop/tests/webdriver/ **[H]**
- Third-party web-to-desktop framework benchmark (methodology unclear; not relied on): https://github.com/Elanis/web-to-desktop-framework-comparison **[L]**

---

## Independent verification

Verifier: adversarial verification subagent, 2026-11-30. Method: recomputed every local figure from the raw files in the session scratchpad `archbench/` (`results-hello.jsonl`, `results-swift-stress.jsonl`, `results-meter.txt`, `results-tauri-scroll.txt`, `results-ffi.txt`) and read the harness and app sources. I re-ran the FFI binary. I also wrote my own small Swift probes, using neither Tauri nor the original harness, for WKWebView rAF rate, meter update rate and CPU, WindowServer load, Metal footprint, and TextKit open time (scratchpad `verify/`: `wkraf`, `meterfps`, `tkcheck`, `ws_meter.sh`). Web sources were re-fetched on 2026-11-30. The original caveat still applies: these numbers come from a live workstation (M4 Max, macOS 26.1 25B78), so absolute values are noisy.

### Verdicts

| # | Claim (short) | Verdict | Evidence and correction |
|---|---|---|---|
| 1 | Native has the fastest painted window and lowest memory floor (AppKit 214 ms / 16.2 MB, SwiftUI 239 / 26.4, Tauri 447 first content / 65.5, GPUI 277 / 36.6) | **Confirmed, with a metric caveat** | Medians recompute exactly from the raw JSONL. A non-activating footprint re-run gave AppKit 15.1 to 15.6 MB, SwiftUI 18.1 to 19.4, GPUI 29.9 to 30.3 and Tauri 68.4 MB (one Tauri run hit 316.6 MB, with WebKit helpers at 282.6 MB, which was transient). Caveat: the claim mixes two metrics. Tauri's 447 ms is first painted content (double rAF at 60 Hz plus an IPC call), while the other figures are window-on-screen times. On the in-app first-frame metric, GPUI (234 ms) and egui (220 ms) are not slower than SwiftUI (240 ms). Only AppKit (208 ms) is clearly fastest, and the SwiftUI, GPUI and egui ranges overlap at n=6. The memory ordering holds. |
| 2 | Tauri 2.13 WKWebView ran rAF and JS scrolling at 60.0 fps on 120 Hz, macOS 26.1 | **Confirmed, plus an omission** | Raw data: every Tauri rAF and scroll sample is 60.0 fps. My own plain WKWebView probe (no Tauri, macOS 26.1) ran rAF at **60.1 fps** while a native `CADisplayLink` in the same window ran at 119.0 to 120.0 fps (2 runs). This refutes the tauri-plugin-macos-fps 0.1.0 README (2026-03-11) claim that "Apple removed the 60fps cap entirely in macOS 26". Omission: the cap is a default, not a hard limit. In the same probe, disabling WebKit's internal feature `PreferPageRenderingUpdatesNear60FPSEnabled` through the private `+[WKPreferences _features]` / `-_setEnabled:forFeature:` SPI raised rAF to **119.7 to 119.9 fps**. Raycast says it does this ("unlock the 60 FPS cap"), and WebKit bug 294338 (status NEW, last changed 2026-11-25) carries the same report from 2026-07-21. It is private SPI, so it is fragile and not Mac App Store safe. Sections 2.4 and 3.3 should therefore say "60 Hz by default". Threaded trackpad scrolling remains unmeasured. |
| 3 | TK2 `NSTextView` 5 MB: ~227 ms, 31 MB, ~119 fps; TK1 contiguous 8.8 s; SwiftUI `Text` 1 MB never rendered in 20 s | **Confirmed, but the TK1 comparison reflects its default configuration** | Recomputed from raw data: TK2 5 MB at 227 ms (median of 180, 227 and 234 ms after subtracting data generation), 31.4 MB, scrolling at 119.0 / 119.3 fps; TK1 at 8,819 ms. SwiftUI `Text` 1 MB emitted no FIRST_FRAME in 3 runs and sat at 100% CPU at about 20 to 22 s. My own probe: TK2 5 MB took 66 to 74 ms from content install to first tick at 27.5 MB, and TK1 default took 9,038 to 9,086 ms at 77 MB. **TK1 with `layoutManager.allowsNonContiguousLayout = true` took 60 to 65 ms at 26.8 MB**, as fast as TK2. So 8.8 s is the cost of TK1's default contiguous mode, not of TextKit 1 itself. In addition, every scroll run moved only 19,200 pt (480 x 40 pt), about 2% of the 5 MB document's ~1M pt height. The far-jump and scroller-estimation behavior (the TK2 weak spot listed in section 7.8) was therefore not exercised. |
| 4 | 32-bar meter at 120 Hz: CALayer ~1% CPU, SwiftUI `TimelineView`+`Canvas` ~10%, GPUI ~4%, Tauri ~3% at 60 Hz | **Confirmed for app-process CPU; GPUI figure not reproduced; the system-wide ratio is overstated** | Raw medians recompute (1.0 / 9.8 / 4.0 / 3.1%). The original meter logs record no frame rate, so "120 Hz" was assumed. My probe measured 120.0 updates/s for both the CALayer and the SwiftUI meter. My own build (SwiftUI inside `NSHostingView`, 8 s steady state, 3 rounds) gave CALayer 1.3 to 2.2% and SwiftUI 9.8 to 12.0%, so the direction is right. Caveats: (a) **WindowServer CPU was not counted**, even though the render server in WindowServer renders CALayer geometry changes. In an interleaved run, WindowServer rose 3 to 22 points (typically about 5) with either meter showing, against a baseline that itself swung between 22% and 38%. That is noisy and low confidence, but it puts the whole-system ratio nearer 2 to 4x than 10x. (b) The GPUI meter did not animate in 3 of 3 of my attempts (0.01 to 0.57% CPU, 23 to 29 MB), so ~4% is unverified. (c) Every continuously presenting Metal surface showed a footprint of ~265 to 285 MB: SwiftUI `Canvas` at 280 to 285 MB, GPUI at ~270 MB (original run), and **a minimal `MTKView` that only clears at 266 MB**, against 12 to 17 MB for CALayers. The report's "(or a tiny `MTKView`)" alternative is therefore not memory-cheap, so prefer `CALayer`/`CAShapeLayer`. I did not investigate the cause. |
| 5 | UniFFI 0.33 from Swift: ~4 ns noop, 13 ns object method, 210 ns async; 10k records ~10 ms; BoltFFI's 1,416 ns did not reproduce | **Confirmed and strengthened** | I re-ran the benchmark binary 3 times: noop 4.2 to 5.4 ns, add 3.9 to 4.2, object method 12.1 to 12.5, async 203 to 208 ns, 10k records 9.5 to 9.7 ms. BoltFFI's own published dashboard (github.com/boltffi/benchmarks-dashboard, runs 2026-04-16 to 2026-06-25) shows UniFFI 0.31 **Swift** noop at 12.9 to 13.4 ns on an M3 Max (28 to 30 ns on a virtual-M1 CI runner), against BoltFFI Swift at 10.8 to 11.9 ns. Its ">1000x" headline matches the Kotlin/JVM (JNA) rows (2,468 to 4,273 ns) and Python rows (945 to 1,170 ns). The README row labelled "Swift/Kotlin" is misleading for Swift. |
| 6 | Raycast 2.0: Swift host + React in WKWebView + Node + Rust; ~200 to 300 MB to ~350 to 450 MB; 60 FPS cap; blank-frame workarounds | **Confirmed, minor nuance** | The post (2026-05-14) confirms a Swift/AppKit host (C#/.NET 8/WPF on Windows), one React + TypeScript frontend in WKWebView/WebView2, "a single long-lived Node process", and Rust for the data layer, cloud sync and file indexer. It gives v1 at "200-300 MB" and v2 at "350-450 MB", says "We use this internally to unlock the 60 FPS cap" (runtime WebKit feature flags), and describes `alphaValue = 0`, `windowOcclusionDetectionEnabled = false` and `_doAfterNextPresentationUpdate`. Nuances: v1 was not "pure native", because its extensions already ran React/TypeScript on Node. The motivation also included "Compile times were creeping up, AppKit was getting in our way more often", not only Windows. |
| 7 | 1Password 8 Mac: Rust core + Electron UI; iOS: SwiftUI over the same core | **Confirmed (dated source)** | 1Password blog, Michael Fey, 2021-08-12 (now at 1password.com/blog/1password-8-the-story-so-far): the team stopped the SwiftUI Mac app so "the Electron app [could] cover all of our supported Mac operating systems", while iOS went "all in" on SwiftUI over the Rust Core. A 2025-2026 search found no report of a change. The report's "6+ months" of parallel Mac frontends is not stated in this source. |
| 8 | Discord to Rust + GPUI (InfoQ 2026-11-19); anarlog opt-in GPUI preview; GPUI AccessKit 2026-05-27; gpui 0.2.2 on 2025-10-22 | **Partly outdated** | Discord is confirmed by InfoQ (2026-11-19) and by earlier coverage (from about 2026-11-12) of CTO Stanislav Vishnevskiy's posts: early internal builds, not shipped, "soon(tm)". I found no official Discord blog post ([M]). PR #56065 "gpui: Accesskit support" merged 2026-05-27T18:20Z (confirmed). crates.io gpui 0.2.2 was created 2025-10-22 and is still the latest (confirmed). **anarlog is outdated.** It shipped its GPUI app as desktop **2.0.2 (2026-11-26) and 2.0.3 (2026-11-28)** via the `desktop_publish_gpui.yaml` workflow, right after 1.4.36 (2026-11-25), which prepared users for the 2.0 upgrade. Then PR #8335 ("Remove remaining Tauri desktop code and consolidate onto GPUI", merged 2026-11-29) deleted `apps/desktop/` and all 48 Tauri plugin crates. The `apps/desktop-gpui/README.md` text "opt-in, standalone native package" is stale. Still true: it pins Zed rev `053d91cb`, needs Rust 1.98.1, and keeps Swift for macOS pieces (`swift-rs`, `local-llm-swift`, `crates/dictation-ui-macos/swift-lib`). |
| 9 | UniFFI documents partial Swift 6 support; async not Sendable (#2448, open since 2025-02-21); objects must be Send + Sync, emitted as `@unchecked Sendable` | **Confirmed** | The Swift overview page says, verbatim: "UniFFI has partial support for Swift 6 ... it is known that async code will not conform. This is being tracked in #2448". Issue #2448 "Swift 6 Issues" was created 2025-02-21 and is still open with 0 comments. The interfaces page says "Uniffi enforces all interfaces are Send + Sync". The generated `ffibench.swift` line 607 reads `open class Counter: CounterProtocol, @unchecked Sendable`. |
| 10 | `NSGlassEffectView` is public (macOS 26); GPUI uses `NSVisualEffectView`, has no glass and no `NSStatusItem`; PopUp windows are non-activating `NSPanel`s | **Confirmed, with a new caveat** | The local MacOSX26.0.sdk header declares `API_AVAILABLE(macos(26.0)) @interface NSGlassEffectView: NSView`, and AppKit.h imports it. On Zed main (fetched 2026-11-30), `crates/gpui_macos/src/window.rs` subclasses `NSVisualEffectView` and sets `NSWindowStyleMask::NonactivatingPanel` for `WindowKind::PopUp`. GitHub code search finds no `NSStatusItem` or `NSGlassEffectView` anywhere in the repo. New since the report's framing: PR #67311 (merged 2026-11-22) adds a GPUI `NativeView` element. It composites an arbitrary `NSView` into a GPUI window, placed behind the Metal layer with GPUI drawn over it, and routes keyboard, pointer and VoiceOver to it. It exists only on Zed main, not crates.io. It lets a GPUI app embed AppKit views such as a TextKit 2 `NSTextView` or `WKWebView`, but it adds no glass controls or status item. |

### Omissions that could move the recommendation

1. **GPUI is further along than described.** A direct meeting-notes competitor (anarlog) now ships GPUI to users (2026-11-26), and GPUI can host native NSViews (2026-11-22). This narrows the "gives up TextKit and system controls" gap, but only on a pinned Zed git revision that needs Rust 1.98.1, with no crates.io release in 13 months. For a macOS-only Halo the native recommendation stands. Under the section 9 "Windows within ~12 months" trigger, GPUI is now the better-proven path.
2. **WKWebView's 60 fps cap can be lifted with private SPI** (measured above). Tauri remains the heaviest option and the slowest to paint, so this does not change the ranking, but section 3.3 presents the cap as fixed.
3. **TextKit 1 with non-contiguous layout matches TextKit 2** on 5 MB open time and memory. TK2 is still a reasonable default. The choice should rest on editing features and the TK2 scroller and far-jump issues in section 7.8, not on the 8.8 s figure.
4. **Continuous Metal presentation costs ~250 MB of footprint** on this machine (SwiftUI `Canvas`, `MTKView`, GPUI). In an always-resident app whose bar animates during every dictation, this favors CALayer rendering. GPUI pays the same cost on every animating window. Run one Instruments session (VM Tracker / IOAccelerator) to attribute it before finalizing.
5. **Measure WindowServer (or system power via `powermetrics`)** before quoting the meter's 10x CPU ratio.

### Overall

The recommendation survives verification: a native Swift app with AppKit-owned hot surfaces, ML running out of process, and no Rust in v1. Most local numbers reproduce from the raw data and from independent probes. Five corrections are needed: anarlog is outdated (it now ships GPUI); the WKWebView cap is a default, not a hard limit; the TK1 8.8 s figure is specific to TK1's default configuration; the meter ratio excludes WindowServer, and the `MTKView` alternative is memory-heavy; and claim 1 mixes two launch metrics. Confidence: high for claims 2, 5, 9 and 10; medium-high for 1, 3, 6 and 7; medium for 4 (GPUI row not reproduced, WindowServer noise) and 8 (Discord sources are secondary).

### Sources used for verification (fetched 2026-11-30)

- Raw benchmark files and sources: session scratchpad `archbench/`; my probes in scratchpad `verify/` (not committed). **[H]** for my measurements
- WebKit bug 294338 (REST API, status NEW, last changed 2026-11-25): https://bugs.webkit.org/show_bug.cgi?id=294338 **[H]**
- tauri-plugin-macos-fps 0.1.0 (2026-03-11) README and `src/macos.rs`: https://docs.rs/crate/tauri-plugin-macos-fps/0.1.0/source/README.md ; https://github.com/userFRM/tauri-plugin-macos-fps **[H]** for what it claims
- Raycast, "A Technical Deep Dive Into the New Raycast", 2026-05-14: https://www.raycast.com/blog/a-technical-deep-dive-into-the-new-raycast **[H]**
- 1Password, "1Password 8: The story so far", Michael Fey, 2021-08-12: https://1password.com/blog/1password-8-the-story-so-far **[H]** (dated)
- InfoQ, Discord Rust rewrite with GPUI, 2026-11-19: https://www.infoq.com/news/2026/11/discord-rust-rewrite-gpui-zed/ **[M]**
- anarlog: PR #8335 (2026-11-29) https://github.com/fastrepl/anarlog/pull/8335 ; releases desktop_v2.0.2 to v2.0.4 (2026-11-26 to 2026-11-30) and `desktop_publish_gpui.yaml` run history; `apps/desktop-gpui/Cargo.toml`, `rust-toolchain.toml`, `README.md` **[H]**
- Zed: PR #67311 "gpui: Composite native views into the scene on macOS" (2026-11-22) https://github.com/zed-industries/zed/pull/67311 ; PR #56065 (2026-05-27); `crates/gpui_macos/src/window.rs` and `window/native_views.rs` on main **[H]**
- crates.io API: gpui (0.2.2, 2025-10-22), tauri (2.13.0, 2026-11-28; 3.0.0-alpha.6, 2026-11-06), uniffi (0.33.0, 2026-11-25), wry (0.58.2, 2026-11-26) **[H]**
- UniFFI docs: https://mozilla.github.io/uniffi-rs/latest/swift/overview.html ; https://mozilla.github.io/uniffi-rs/latest/types/interfaces.html ; issue https://github.com/mozilla/uniffi-rs/issues/2448 **[H]**
- BoltFFI README and benchmark dashboard data (`public/data/views/benchmarks/noop.json`): https://github.com/boltffi/boltffi ; https://github.com/boltffi/benchmarks-dashboard **[H]** for their published numbers
- Local SDK: `MacOSX26.0.sdk/System/Library/Frameworks/AppKit.framework/Headers/NSGlassEffectView.h` **[H]**
