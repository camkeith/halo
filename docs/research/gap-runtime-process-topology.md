# Gap research: Halo's process topology and keeping Core ML / ANE models ready

Date: 2026-11-30 (all measurements taken 2026-11-30 22:55 PST to 2026-12-01 00:01 PST).
Machine: Apple M4 Max (12 P + 4 E cores), 48 GB, macOS 26.1 (25B78), Xcode 26.0.1, Swift 6.2, on AC, High Power mode.
Scope: questions (a) to (e) of the "runtime process topology" gap. Confidence tags: **[H]** high, **[M]** medium, **[L]** low. "Measured" means I ran it on this machine; everything else cites a source.
Raw data, harnesses and logs: `/private/tmp/claude-501/-Users-cameronkeith--paradev-projects-notwsprflow/a7855bd6-8353-4468-90d0-3370ca59e796/scratchpad/bench/gap-runtime-process-topology/` (section 12 lists every file).

> **Measurement conditions you must know about.** (1) The machine was shared with at least three other research agents running Core ML ASR benchmarks (`fabench`, `fluidaudiocli`, `gapbench`, Apple `localspeechrecognition`) for the whole session, so load average was 9 to 20 and the ANE was never guaranteed idle. Latency numbers below are "busy machine" numbers; they are comparable within an experiment, not with report 09's quiet runs. (2) The data volume was **99 % full (9 to 16 GB free)** and macOS ran a storage-pressure purge eleven times between 23:12 and 23:58 (plus one at 21:42). That turned out to be the answer to question (d), but it also means any "warm load" number measured by any agent tonight can randomly become a 15 to 25 s recompile.

---

## TL;DR

1. **Ship one `.regular` app process plus two embedded XPC services; no login-item helper, no mandatory activation-policy switching.** `Halo.app` owns UI, the HUD panel, hotkeys, text insertion, audio capture and a cross-process resource coordinator. `HaloSpeech.xpc` owns every Core ML/ANE model (ASR, VAD, diarization) behind one ANE scheduler. `HaloLLM.xpc` owns MLX (cleanup LLM, agent LLM, embedder). Launch at login with `SMAppService.mainApp`. [M-H, evidence below]
2. **(a) A `.regular` app's non-activating panel did join another app's full-screen Space in every configuration I tested** (8 combinations of `.regular`/`.accessory`, with/without `.canJoinAllApplications`, `.screenSaver`/`.floating`; plus a variant with Halo's main window open). The window server listed the panel on the active full-screen Space and frontmost. This contradicts the literal DTS sentence in forum 826308 ("macOS doesn't layer regular foreground apps above other apps' full-screen Spaces"); the thread's working setup was an agent app, and no test of an inactive `.regular` app with a non-activating panel was shown. I could not take a screenshot (no Screen Recording grant in this shell), so this is window-server evidence, not pixels: [M]. A one-minute visual spike (section 2.4) closes it.
3. **(b) TCC follows the responsible process.** Measured with `tccd`'s own attribution log: preflights for Microphone, Accessibility, ListenEvent and PostEvent made inside an embedded XPC service are charged to the host app (`responsible=dev.gapresearch.xpchost`). A helper app launched by LaunchServices is its own TCC client (no responsible entry), so it would get its own rows in System Settings. Apple DTS says TCC's ability to trace launchd-launched helpers back to their app is "rather limited, even if the daemon is installed via `SMAppService`" (forum 853725, Oct 2026). A helper would double the hardest onboarding step: on macOS 27.3 the user adds apps to "System & App Protection Override" by hand from a list (apps apparently cannot self-prompt for it, per Michael Tsai's reading of the beta). [H for XPC; M for login items]
4. **(c) Core ML on the ANE and Metal both work inside an XPC service under the Hardened Runtime with no entitlements.** Measured: Parakeet Ultra encoder in an ad-hoc, `-o runtime` XPC service ran at 30.6 ms hot (27.6 ms in-process), a runtime-compiled Metal kernel and a bundled `default.metallib` both ran, and an XPC round trip carrying 6 s of 16 kHz float audio (384 KB) took 0.095 ms median. VoiceInk ships MLX in an XPC service with `ENABLE_HARDENED_RUNTIME = YES` and no XPC entitlements file. MLX finds its metallib through the *service's* bundle, so link MLX only into `HaloLLM.xpc`. [H]
5. **(c) A memory budget cannot be enforced across processes by MLX tickets alone.** Measured: `MTLDevice.currentAllocatedSize` is per process (1,024 MB in the allocating process, 0 MB seen from another), while `recommendedMaxWorkingSetSize` is a device-wide 38,338 MB. Keep 05's `ModelManager` and wired tickets *inside* `HaloLLM.xpc`, and put a small `ResourceCoordinator` in the app that collects footprints over XPC, grants budgets, and can ask `HaloLLM.xpc` to unload or exit. [H]
6. **(d) The 17 to 21 s "recompile after 45 minutes" in 09 was a storage-pressure purge of Core ML's purgeable cache, not time-based expiry.** The unified log shows macOS `deleted` purging ~3 GB at 21:42:36, between the last warm loads (21:34 to 21:40) and the verifier's slow loads (22:20). I then reproduced the pattern four more times: every recompile I saw tonight (5 events, 14 to 25 s) followed a "Purging ... to Desirable" event, and recompiled bundles reappeared under the same hash names. Ruled out by experiment: process crash or `SIGKILL` with models loaded (5 trials), a rebuilt binary with the same name, the same binary in another directory. TypeWhisper's issue #1605 quotes Core ML's own log line: "It can happen when APFS purged a compiled E5 bundle. We will recompile the bundle". [H for this machine; M in general]
7. **(d) Cache location and keys.** `~/Library/Caches/<process name or bundle id>/com.apple.e5rt.e5bundlecache/<macOS build>/<key>/<hash>.bundle` (measured; the XPC service got its own `dev.gapresearch.xpchost.ml` directory). The ANE binary itself lives in `aned`'s SIP-protected system cache (`/Library/Caches/com.apple.aned`, "Operation not permitted"), which `aned` garbage-collects with daily `modelCacheGC` and `danglingModelsGC` activities. Entries are invalidated by: any OS update, storage pressure, a new model path or weight-file inode, and a different process name / bundle ID or code-signing identifier. macOS 26 has **no API to pin, export or relocate** specialized Core ML programs; Core AI's `AIModelCache` `.persistent` policy (macOS 27 family) is the first supported way to opt out of storage-pressure deletion, and it still loses everything on any OS update. [H/M]
8. **(d) Mitigation that works: keep models resident.** Measured: with Ultra loaded in a live process, deleting its entire e5 cache directory changed nothing (transcriptions stayed 57 to 68 ms for 12 more iterations); a new process then needed 16.5 s. So `HaloSpeech.xpc` must load once, hold an XPC transaction so it is never idle-exited, warm every function shape it will use, re-warm in a child process after OS updates, purges and wake, and fall back to Apple's SpeechTranscriber (system-managed model, no Halo compile) whenever a recompile is in flight. [H for residency; M for the rest]
9. **(e) On M4 Max the idle penalty has two parts, and each has its own fix.** (i) The ANE: the Ultra encoder alone showed **no** first-call penalty after 0.5 to 5 s gaps (27.7 to 28.9 ms vs 27.6 ms hot) but **+20 to 35 ms after 10 to 30 s** (first call 42 to 81 ms, median ~57 to 71 ms). A dummy encoder call at key-down fixes most of it: after 30 s idle plus 3 s of "speech", the final pass took a median **64 ms with a key-down encoder dummy vs 94 ms without** (n = 5 each, max 125 vs 198 ms). Because the encoder stays warm for at least 5 s, utterances longer than ~5 s need a re-warm every ~3 to 5 s while recording (the streaming preview does this anyway). (ii) The CPU half: running the pass at `.userInitiated` or higher gave a 62 to 64 ms median versus 102 to 159 ms (tails over 300 ms) at `.medium`/`.utility` on the busy machine; no prewarm or keep-alive fixes that part. [M, busy machine, small n]
10. **(e) ANE sharing during meetings is cheap if dictation is prioritized.** Measured with a 15 s-window meeting loop at utility priority: at 10 to 45 % ANE duty the dictation median did not move (52 to 56 ms vs 56 ms); at 100 % duty in the same process p50 rose 56 to 72 ms and p90 65 to 86 ms; at 100 % duty from a *separate process* dictation stayed at p50 47 ms, p90 71 ms. Plan for +15 to 20 ms worst case and design the scheduler so dictation never queues behind more than one meeting window. [M]
11. **Base M1 to M3 is unmeasured here.** The only primary number is an M1 Max microbenchmark: about 260 ms for the first ANE call after 5 s idle on a ~2 ms workload (arXiv 2606.22283 via report 12). An M4 Pro report saw a Parakeet dictation go from ~62 ms back-to-back to ~110 ms after 90 s idle, and a 30 s keep-warm ping did not help (parakeet-ane-server README). Budget 300 ms p95 for release-to-final-ASR on base chips until measured. [L for base chips]
12. **Environment warning for the whole research effort:** with 9 to 16 GB free, macOS is purging caches every few minutes; any benchmark "warm load" can silently become a cold compile, and every ANE recompile leaves another ~1x-weights copy in `aned`'s undeletable system cache. Free disk space before trusting further load-time numbers.

---

## 1. The decision, in one table

| Component | Process | Why | Confidence |
|---|---|---|---|
| Main window (`NavigationSplitView`), menu bar extra, settings, onboarding | `Halo.app` (`.regular`) | Normal Mac app expectations; Dock icon optional (section 2.5) | H |
| Floating HUD (`NSPanel`, `.nonactivatingPanel`, `.screenSaver`, `[.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .stationary]`) | `Halo.app` | Measured: joins other apps' full-screen Spaces while `.regular` (section 2) | M (needs visual check) |
| Hotkeys (listen-only `CGEventTap` + Carbon), text insertion (AX, paste, typing) | `Halo.app` | TCC rows stay "Halo"; taps need a run loop that is alive whenever Halo is; an XPC service can be idle-exited | H |
| Audio capture (mic AUHAL, Core Audio process taps) | `Halo.app`, PCM streamed to `HaloSpeech.xpc` | HUD level meter and meeting detection live in the app; 384 KB per 6 s costs 0.1 ms over XPC (measured) | H |
| ASR (dictation + meeting), VAD, diarization, one ANE scheduler | `HaloSpeech.xpc` | Contains Core ML/BNNS crashes (FluidAudio has shipped several, one a crash on *every launch*), isolates compiles, costs nothing measurable | M-H |
| Cleanup LLM, agent LLM, embedder (MLX), MLX wired-memory tickets | `HaloLLM.xpc` | Killable to return GPU memory; GPU faults do not take down dictation; matches reports 02, 10, 11 | H |
| Cross-process memory budget, model download/verify, readiness state | `Halo.app` (`ResourceCoordinator`) | Only the app sees all processes; Metal allocations are per process (measured) | H |
| Launch at login | `SMAppService.mainApp` | No second bundle identity, no second TCC identity | H |
| Login-item helper (LSUIElement) | **Not shipped** | Separate TCC identity and rows (measured for LaunchServices launch; DTS on SMAppService tracing), separate e5 cache, extra BTM and menu-bar entries | M |
| LaunchDaemon for ML | **Never** | ANE/GPU access from the global (daemon) context is unreliable per DTS (forum 820379) | H |

```
Halo.app  (.regular, hardened runtime, not sandboxed)
 ├─ UI / MenuBarExtra / HUD NSPanel / hotkeys / insertion / audio capture
 ├─ ResourceCoordinator  (budgets, readiness, OS-build + cache-health watch)
 ├─ XPC ─▶ HaloSpeech.xpc   Core ML (FluidAudio): ASR, VAD, diarizer
 │          └─ (child) HaloSpeech --warm   same executable, compiles off the serving process
 └─ XPC ─▶ HaloLLM.xpc      MLX (mlx-swift-lm): cleanup, agent, embeddings; 05's ModelManager lives here
```

This resolves the conflict between reports: 02 (ASR and LLM in XPC) is the closest; 10 ("ASR in-process to start") and 11 ("MLX in-process, helper only for large models") are superseded by the measured zero cost of the XPC hop plus the crash and compile isolation arguments in section 4; 05's single in-process `ModelManager` survives but moves inside `HaloLLM.xpc` under an app-level coordinator; 07's helper option is rejected (section 3); 08's "only the app target links HaloML" becomes "only `HaloLLM.xpc` links MLX, only `HaloSpeech.xpc` links FluidAudio".

---

## 2. (a) Can a `.regular` app float a HUD over other apps' full-screen Spaces?

### 2.1 What the sources say

- DTS accepted answer, forum 826308 (May 2026, tested on macOS 26 with Safari, QuickTime Player and a full-screen YouTube video): "macOS doesn't layer regular foreground apps above other apps' full-screen Spaces. Overlay utilities like DropOver use `NSApplicationActivationPolicyAccessory` ... and lets the app's windows appear above full-screen content from other apps." Also: "You need `.screenSaver` (level 1000), `.floating` (3) and `.statusBar` (25) both sit below full-screen content", and "An `NSWindow` activates its app when ordered front, which can cause a full-screen app to exit its Space. An `NSPanel` with the `.nonactivatingPanel` style mask doesn't." The OP's app was an LSUIElement agent; DTS did not show a `.regular` test. [H that DTS said it; the claim itself is what this section tests] ([forum 826308](https://developer.apple.com/forums/thread/826308))
- Report 07 already flagged this as an open spike (07 section 10.2).

### 2.2 Experiment

Two minimal AppKit apps, built with `swiftc`, ad-hoc signed, launched through LaunchServices (`open`):
- `FSTarget.app` (`.regular`): activates itself and calls `toggleFullScreen` on its own window, so the frontmost app is in its own full-screen Space.
- `HUDHost.app`: launched with `open -g` (never activated). After the target is full screen it calls `orderFrontRegardless()` on a borderless `NSPanel` (`.nonactivatingPanel`, `canBecomeKey = false`, `hidesOnDeactivate = false`), then reads `NSWindow.isOnActiveSpace` and `CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements])` (front-to-back order).

Results (logs `hud/hud.log`, `hud/hud2.log`):

| HUD host policy | `.canJoinAllApplications` | Level | Panel on active (full-screen) Space | Panel position in on-screen list | Frontmost app |
|---|---|---|---|---|---|
| `.accessory` | yes | `.screenSaver` | yes | 0 (front) | FSTarget |
| `.accessory` | yes | `.floating` | yes | 3 (above FSTarget's layer-0 windows at 5 and 6; 6 is the 1728 x 1084 content window) | FSTarget |
| `.accessory` | no | `.screenSaver` | yes | 0 | FSTarget |
| `.accessory` | no | `.floating` | yes | 3 | FSTarget |
| `.regular` | yes | `.screenSaver` | yes | 0 | FSTarget |
| `.regular` | yes | `.floating` | yes | 3 | FSTarget |
| `.regular` | no | `.screenSaver` | yes | 0 | FSTarget |
| `.regular` | no | `.floating` | yes | 3 | FSTarget |
| `.regular`, main window open on the desktop Space | yes | `.screenSaver` | yes (main window correctly *not* on screen) | 0 | FSTarget |
| `.regular`, switched to `.accessory` right before showing | yes | `.screenSaver` | yes | 0 | FSTarget |

The full-screen state was real: FSTarget's content window measured 1728 x 1084 on a 1728 x 1117 display (the notch strip excluded), FSTarget stayed frontmost, `HUDHost` stayed inactive, and in the "main window open" variant Halo's own window was absent from the on-screen list (it was on the other Space).

### 2.3 Interpretation and limits

- On macOS 26.1 the activation policy did not decide whether a non-activating panel joins another app's full-screen Space. The panel style, `orderFrontRegardless()` and the collection behavior did. [M]
- Two things keep this at Medium: (1) I could not capture pixels (`screencapture` failed: "could not create image from display"; the shell's responsible app has Screen Recording denied in the system TCC database), so the evidence is window-server state, not a screenshot; (2) even `.floating` sorted above the full-screen window, which DTS says should not happen. Either the on-screen list does not reflect the compositor for full-screen Spaces, or DTS's level note is specific to video players (QuickTime and Safari video may use higher-level windows). Keep `.screenSaver` regardless.
- Not tested: multiple displays with "Displays have separate Spaces", Stage Manager, macOS 27.x, full-screen video players.

### 2.4 Spike to close it (one minute, needs a human)

Run `open -g .../hud/HUDHost.app --args regular 6 /tmp/hud.log` then put Safari, QuickTime (playing) and a YouTube video into full screen within 6 s, and look for the pink bar at the bottom. Repeat with `accessory`. If `.regular` fails visually for video players only, the fallback is the measured "switch to `.accessory` just before showing" variant, not a helper.

### 2.5 What Halo should do

- Default `.regular` (Dock icon, app menu, main window). Offer "Show Halo in the Dock" (on by default); when off, run `.accessory` while no main window is open and switch to `.regular` + `NSApp.activate()` when the window opens (07 section 10.2). This is a cosmetic preference now, not a requirement for the HUD.
- HUD: keep 07 section 10.1's panel exactly (it already includes `.canJoinAllApplications`), never make it key, show with `orderFrontRegardless()`.

---

## 3. (b) TCC attribution for XPC services and helpers

### 3.1 Experiment

`XPCHost.app` (bundle ID `dev.gapresearch.xpchost`, `NSMicrophoneUsageDescription` set) embeds `Contents/XPCServices/dev.gapresearch.xpchost.ml.xpc` and `Contents/Library/LoginItems/XPCHelper.app` (LSUIElement). All three are ad-hoc signed with the Hardened Runtime (`codesign -o runtime`, flags `0x10002(adhoc,runtime)`), no entitlements. Each process calls only non-prompting checks: `AVCaptureDevice.authorizationStatus(for: .audio)`, `AXIsProcessTrusted()`, `CGPreflightListenEventAccess()`, `CGPreflightPostEventAccess()`, plus the private `responsibility_get_pid_responsible_for_pid`. I streamed `tccd`'s debug log during the run (`xpc/tccd.log`). No prompt was shown and no TCC record was created.

| Process | How launched | `responsibility_get_pid_responsible_for_pid` | `tccd` AUTHREQ_ATTRIBUTION |
|---|---|---|---|
| `XPCHost` (pid 455) | `open` (LaunchServices) | 455 (itself) | `requesting=dev.gapresearch.xpchost` |
| `MLService` XPC (pid 489) | `NSXPCConnection(serviceName:)` from the host | **455** (the host) | `responsible={identifier=dev.gapresearch.xpchost, pid=455, responsible_path=.../XPCHost.app/Contents/MacOS/XPCHost}`, `requesting=dev.gapresearch.xpchost.ml`, for kTCCServiceMicrophone, kTCCServiceAccessibility, kTCCServiceListenEvent, kTCCServicePostEvent |
| `XPCHelper` (pid 5823) | `open` of the nested LoginItems app | 5823 (itself) | `requesting=dev.gapresearch.xpchost.helper`, **no responsible entry** |

Measured, [H] for this macOS build.

### 3.2 What this means

- **Embedded XPC services:** every TCC check is charged to Halo.app. The user sees one "Halo" row per privilege and Halo's usage strings in prompts. This matches Quinn's description: "macOS allows an app to create XPC services. If one of those trips a TCC check, you want the TCC alert to show the app name, not the name of the XPC service" ([forum 731504](https://developer.apple.com/forums/thread/731504), Jun 2023) and "TCC ... is heavily dependent on the concept of responsible code" ([forum 678819](https://developer.apple.com/forums/thread/678819), revised 2026-09-18). [H]
- **Helper apps:** a LaunchServices-launched helper is its own TCC client, so it needs its own Microphone / Accessibility (or 27.3 Override) / Input Monitoring grants and appears under its own name. A DTS engineer confirmed a helper bundle can be granted on its own ([forum 758554](https://developer.apple.com/forums/thread/758554), Jul 2024). [H]
- **SMAppService login items (launchd-launched):** not tested, because registering one would add a Background Task Management entry and a system notification on this Mac. Quinn (Oct 2026): "My experience is that TCC's ability to trace from a daemon to its container app is rather limited, even if the daemon is installed via `SMAppService`" and "there is basically no documentation for the TCC edge cases that crop up on macOS (multiple instances of an app, user vs system-wide privileges, launchd daemons and agents ...)" ([forum 853725](https://developer.apple.com/forums/thread/853725)). Quinn also notes a login item can have responsible *code* without a responsible *process* (731504), so attribution to the app is possible but undocumented. [M]
- **macOS 27.3 makes a helper worse:** Apple split Device Control and Data Access into "System & App Protection Override" and "Accessibility" (Apple developer news, 2026-11-16); users add apps by hand from a list, can choose "ask every time", and a transparency indicator shows when an app controls another ([Apple](https://developer.apple.com/news?id=oqng0zjk), [Tsai, 2026-11-17](https://mjtsai.com/blog/2026/11/17/system-app-protection-override/)). Doubling that manual step for a helper is a real onboarding cost. [H for the change]
- **Where to put each privileged call:** event taps and posting stay in `Halo.app` (TCC would be fine in an XPC service, but taps need a run loop that lives as long as Halo, and an XPC service may be idle-exited). Mic capture can live in either; keep it in the app.
- **Entitlement note:** with the Hardened Runtime, the process that opens the microphone needs `com.apple.security.device.audio-input`; if capture ever moves into `HaloSpeech.xpc`, give the service that entitlement too and re-test (a cmux issue reports the parent's entitlement being consulted for children; [manaflow-ai/cmux#1325](https://github.com/manaflow-ai/cmux/issues/1325)). [M]
- macOS 27.0 release notes: "Apps can no longer access the local TCC database directly (90775556)". Halo's diagnostics must not read `TCC.db`; use the preflight APIs ([macOS 27 release notes](https://developer.apple.com/documentation/macos-release-notes/macos-27-release-notes)). [H]

---

## 4. (c) MLX and FluidAudio inside an XPC service; enforcing a memory budget

### 4.1 Experiment (same bundle as section 3)

| Check inside the hardened-runtime XPC service | Result |
|---|---|
| Core ML, Parakeet Ultra `Encoder.mlmodelc` (FluidAudio's model), `.cpuAndNeuralEngine` | Loaded (20.8 s, a first compile under the new identity), first prediction 38.9 ms, hot median **30.6 ms** (in-process encoder-only hot median 27.6 ms, section 6) |
| Ultra `Decoder.mlmodelc` / `JointDecisionv3.mlmodelc` | 0.22 ms / 0.50 ms hot |
| Process footprint after loading all three | 32 MB (ANE weights are not attributed to the process on macOS 26.1; see 4.4) |
| Metal: `makeLibrary(source:)` + compute kernel | OK, 26 ms compile |
| Metal: `makeDefaultLibrary(bundle: Bundle.main)` with `default.metallib` in the `.xpc` bundle's Resources | OK (the host, without a metallib, correctly failed) |
| e5 cache directory created | `~/Library/Caches/dev.gapresearch.xpchost.ml/com.apple.e5rt.e5bundlecache` (named after the service's bundle ID) |
| XPC echo with a 384 KB payload (6 s of 16 kHz float32) | first 0.408 ms, **median 0.095 ms**, p90 0.142 ms (50 round trips) |

All measured, [H]. Nothing needed `com.apple.security.cs.allow-jit` or library-validation exceptions: Metal compiles in Apple's out-of-process compiler service and ANE compiles in `ANECompilerService`.

### 4.2 MLX specifically

- **Precedent:** VoiceInk (GPL-3.0, study only) runs `mlx-swift-lm` inside `VoiceInkRefineXPC` (`ServiceType` Application), with `ENABLE_HARDENED_RUNTIME = YES` for both the app and the XPC target and no entitlements file on the XPC target; it caps `Memory.cacheLimit` at 64 MB while a model is prepared, and on unload sets it to 0, drops the `ModelContainer` and calls `Memory.clearCache()` between `Stream.gpu.synchronize()` calls (repo state 2026-11-06; `VoiceInk.xcodeproj/project.pbxproj`, `VoiceInkRefineXPC/VoiceInkRefineInferenceEngine.swift`). [H] ([Beingpax/VoiceInk](https://github.com/Beingpax/VoiceInk))
- **Metallib lookup:** MLX core (`mlx/backend/metal/device.cpp`, mlx v0.32.5 released 2026-11-25) searches an explicit path, then `mlx.metallib` next to the binary, then `Resources/mlx`, then the SwiftPM resource bundle via `NS::Bundle::mainBundle()` and `allBundles()`, then framework resources. Inside an XPC service `mainBundle` is the `.xpc` bundle, so the `mlx-swift_Cmlx.bundle` (or `mlx.metallib`) must be inside `HaloLLM.xpc`. Linking MLX only into the XPC target makes Xcode put it there. [H for the search order; M that Xcode places it correctly, verify in the first build] ([device.cpp](https://github.com/ml-explore/mlx/blob/main/mlx/backend/metal/device.cpp))
- I did not build mlx-swift here: mlx-swift >= 0.31.5 needs Swift tools 6.3 and this Mac has Xcode 26.0.1 (report 09 verification). The generic Metal test above exercises the same mechanisms MLX uses (runtime source compile, bundled metallib) under the same signing. [M for MLX itself, H for Metal]

### 4.3 XPC lifecycle rules that matter for resident models

- "A service with no outstanding transactions may automatically exit due to inactivity as determined by the system" ([`xpc_transaction_begin()`](https://developer.apple.com/documentation/xpc/xpc_transaction_begin())). Quinn (Sep 2026): "the system may terminate the service if it considers it to be idle ... If the client then messages the service again, the system will restart it"; "If the containing app exits then the system terminates the XPC service"; and "if you set up a test that randomly terminates an XPC service you'll find that the final result is much worse than it should be" ([forum 847615](https://developer.apple.com/forums/thread/847615)). [H]
- So `HaloSpeech.xpc` and `HaloLLM.xpc` hold an explicit transaction (`xpc_transaction_begin()` or an `os_transaction`) while models are loaded, and release it only after a deliberate unload. The app treats `interrupted` as "reconnect and call `prepare()`", which costs ~0.2 s when the cache is intact and a full compile when it is not (section 5).
- Never put ML in a LaunchDaemon. A Core ML user reported "ANE access is unreliable without a session"; Quinn: "If it might get done on the GPU or NE, I'm much less confident" ([forum 820379](https://developer.apple.com/forums/thread/820379), Mar to Jul 2026). Embedded XPC services run in the user's GUI session, where the ANE worked (measured). [H]

### 4.4 A memory budget across processes

Measured on this Mac: a process holding a 1 GiB `MTLBuffer` reported `currentAllocatedSize` 1,024 MB; a second process at the same moment reported 0 MB. `recommendedMaxWorkingSetSize` was 38,338 MB in both (device-wide). `iogpu.wired_limit_mb` is 0 (system default). `os_proc_available_memory()` does not exist on macOS (Apple docs list iOS, tvOS, visionOS, watchOS only). [H]

Design:
1. `HaloLLM.xpc` keeps 05's `ModelManager` actor and MLX `WiredMemoryManager` tickets unchanged, but its total budget is a *grant* from the app, not a self-computed number.
2. The app's `ResourceCoordinator` polls each service over XPC every few seconds (and on demand): `task_vm_info.phys_footprint`, MLX `Memory.snapshot()` (active, cache, peak), `MTLDevice.currentAllocatedSize`, loaded model list, and state (idle, generating, meeting). It computes `grant = min(recommendedMaxWorkingSetSize, physicalRAM - reserve) - speech footprint - app footprint`.
3. Each process also listens to `DispatchSource.makeMemoryPressureSource`. On `.warning`, `HaloLLM.xpc` unloads the agent model and clears the MLX cache; on `.critical` the coordinator sends `unloadAndExit` (the service exits itself; Quinn notes client-side termination is tricky).
4. Watch macOS 27: its release notes say, under Core AI, "Neural Engine memory usage is now attributed to your app process instead of the system" (174796039). The sentence sits next to iOS-specific wording, so it may not apply to Macs; if it does, `HaloSpeech.xpc`'s footprint will jump from ~30 to 100 MB to roughly the size of its ANE weights, and the coordinator must count it. [M]

### 4.5 Why speech goes in an XPC service too (not only the LLM)

- **Crash containment.** FluidAudio's tracker shows framework-level crashes: a corrupt `parakeet-ctc-110m` cache that "makes CoreML segfault on every launch" with seven consecutive launch crashes in the host app (#1147, 2026-11-10, macOS 27.0), deterministic BNNS crashes in the offline diarizer on macOS 14 (#661 family, report opened 2026-08-28; absent on macOS 15 and 26), and a CTC crash on transcripts over ~1,700 words (#961, 2026-09-25). In-process, the first one would crash-loop Halo at launch; in an XPC service the app survives, deletes the model and re-downloads it. [H that these happened] ([#1147](https://github.com/FluidInference/FluidAudio/issues/1147), [#961](https://github.com/FluidInference/FluidAudio/issues/961))
- **Compile isolation.** A Core ML cache audit (sidekick, M1 Max, macOS 27.0, Oct 2026) measured that "inside one process, Core ML loads queue behind an ANE compile" (a cached load took 3.2 s instead of 0.85 s), while across processes a cached load took 0.06 s during another process's compile, and that ANE compiles are serialized system-wide ([sidekick docs/design/coreml-cache.md](https://github.com/ironblock/sidekick/blob/main/docs/design/coreml-cache.md), MIT; single community source). [M]
- **Cost:** 0.1 ms per audio hop and no TCC change (measured above). The one real cost is protocol and restart code, which `HaloLLM.xpc` needs anyway.

---

## 5. (d) Where Core ML caches compiled models, what evicts them, and what Halo can do

### 5.1 Where the cache is (measured on 25B78)

- Per-process, per-OS-build user cache: `~/Library/Caches/<name>/com.apple.e5rt.e5bundlecache/25B78/<key>/<hash>.bundle/H16C.bundle/...` where `<name>` is the process name for a bare executable (`fabench`, `faidle`, `whisperkit-cli`) or the bundle ID for a bundled one (`dev.gapresearch.xpchost.ml`, `com.apple.textunderstandingd`). `H16C` is the M4 Max ANE target. Each bundle holds CPU programs (`main_bnns/bnns_program.bnnsir`, up to 23.6 MB each here), an `H16C.e5` manifest and, for ANE functions, `multiprocedure/model.anehash` (129 bytes). [H]
- The ANE binary is not in the user cache: it lives in `aned`'s system cache. `ls /Library/Caches` returned "com.apple.aned: Operation not permitted" (SIP-protected). The sidekick audit found the same and that "each recompile adds another copy" there (5 to 8 GB left behind by their audit). [H that it is system-side; M for growth]
- `aned` maintenance (from `launchctl print system/com.apple.aned` on this Mac): XPC activities `com.apple.aned.modelCacheGC` (every 86,400 s, `RequireScreenSleep`, Maintenance priority), `com.apple.aned.danglingModelsGC` (86,400 s, same), `com.apple.aned.temporaryFilesMaintenance` (7,200 s), plus LaunchServices `applicationRegistered` / `applicationUnregistered` / `applicationStateChanged` triggers. None of them ran between 21:11 and 22:55, so they did not cause 09's recompile. [H for the schedule; policy unknown]

### 5.2 What caused 09's "full recompile 45 minutes later"

Timeline reconstructed from file birth times, run logs and the unified log:

| Time (PST) | Event | Source |
|---|---|---|
| 21:19:20 | `fabench` rebuilt (same name, linker-signed identifier `fabench`) | file birth time |
| 21:29 to 21:40 | `fabench` loads v3, Ultra, v2, Unified from the main model paths in 0.14 to 0.22 s (warm, *after* the rebuild) | 09 result JSONs |
| 21:42:36 to 21:43:30 | `deleted`: "Purging ... to Desirable (3009753907 bytes)", `fsPurge: purged` 3.0 GB, 0.7 GB, 3.4 GB, 2.5 GB ...; free space was ~10.8 to 11.8 GB | unified log |
| 22:20:10 | Verifier's `fabench` Ultra load: 17.3 s; inner `<hash>.bundle` directories re-created at 22:20 inside outer key directories born at 20:29 to 20:43; `ANECompilerService` "Calling ANE compiler" at 22:20:15 | cache birth times, log |
| 22:20 (next runs) | 0.27 s, 0.17 s | 09 verification |

Reproductions tonight (all with my harness named `faidle`, which shares the verifier's cache directory):

| Purge ("to Desirable", ~3 GB each) | Next load | Load time |
|---|---|---|
| 23:16:29 | 23:18 first `faidle` load | 14.0 s (miss) |
| 23:20:11, 23:24:26 | 23:26 | 22.0 s (miss; 3 bundles re-created at 23:26:32 to 23:26:54) |
| 23:28:15 | 23:31 | 0.29 s (hit: not every purge reaches every cache) |
| 23:34:04 (purged 1.75 GB at 23:34:17, 1.07 GB at :22, 2.0 GB at :25) | 23:34:17 (two processes) | 16.4 s and 24.5 s (miss; bundles re-created at 23:34:21 and 23:34:33 with the *same* hash names) |
| none | 23:35 | 0.13 s and 0.16 s (hit) |
| 23:42:47 | 23:43 | 18.0 s (miss) |

Controls that ruled out other causes (e5probe / e5crash, Ultra decoder + joint, `.cpuAndNeuralEngine`; miss = 140 to 300 ms, hit = 8 to 30 ms):

| Change | Result |
|---|---|
| Same binary, second run | hit |
| Same binary copied to another directory | hit |
| Rebuilt binary, same name, linker-signed identifier unchanged | hit |
| Re-signed ad hoc with explicit identifier `-i e5probe` | hit |
| Same binary under another name | **miss** |
| Process `abort()`ed with models loaded, then reload (3 trials) | hit |
| Process `SIGKILL`ed with models loaded, then reload (2 trials) | hit |

A 60 s snapshot loop over every e5 bundle on the Mac (23:30 to 00:01, `cachewatch/`) saw the same thing from the outside: 4 bundles of another agent's `fabench` cache (created 23:24 to 23:25) were re-created under identical hash names at 23:50:57 to 23:51:16, right after the 23:48:45 purge, and `faidle`'s bundles were re-created after the 23:34 and 23:42 purges, while ~90 other bundles (Apple daemons, `whisperkit-cli`) were untouched. The test XPC service's three bundles (created 23:30 to 23:31, unused afterwards) were also gone by 00:05, leaving only the key directories and `model.milhash` files. Purges remove a subset of cached bundles, apparently not the oldest ones.

Conclusion: on this Mac, storage-pressure purging of the purgeable e5 bundles is the cause; the "45 minutes" was the time until the next disk-pressure purge, not an expiry timer. [H for this machine]. Independent confirmation: TypeWhisper #1605 (2026-10-15, macOS 27.0.1, M1, ~11 GB free) quotes Core ML: "Failed to create E5 execution stream operation ... It can happen when APFS purged a compiled E5 bundle. We will recompile the bundle and try again. (Retry 1 / 2)", with a 27.5 s dictation while `ANECompilerService` sat at 100 % CPU ([issue](https://github.com/TypeWhisper/typewhisper-mac/issues/1605)). Apple's Core AI guide lists "Storage pressure: The system can reclaim space by deleting assets marked as purgeable" as one of three invalidation conditions ([Managing model specialization and caching](https://developer.apple.com/documentation/coreai/managing-model-specialization-and-caching)). [H]

Other reports exist of recompiles with no purge activity (repo-search #181: "Ruled out: macOS cache_delete purges ... disk pressure ... and sleep", fixed by giving each build its own process name because different builds overwrote each other's bundles; VoiceInk #1003: eviction after 1 to 12 hours idle with a model that was reloaded every session). Treat purge as the main but not the only trigger. [M] ([repo-search #181](https://github.com/May-Agent/repo-search/issues/181), [VoiceInk #1003](https://github.com/Beingpax/VoiceInk/issues/1003))

### 5.3 Everything that invalidates a compiled model

| Trigger | Evidence | Confidence |
|---|---|---|
| Storage pressure (APFS purgeable / CacheDelete) | 5 recompiles after purges here; Core ML log line in TypeWhisper #1605; Core AI docs | H |
| Any OS update, including security patches | cache directory is per OS build (`25B78`); Apple engineer: "a specialized asset is tied directly to the specific OS (major & minor) version" and "Any change to the OS via an update will invalidate the specialized assets, including a security patch" (Core AI, [forum 831977](https://developer.apple.com/forums/thread/831977), Jun 2026) | H |
| Model moved, copied, re-downloaded, or `weight.bin` given a new inode or birth time | sidekick cache-key table; 09's "cold copy" runs (new paths) took 11 to 15 s | M-H |
| Different process name or bundle ID (including moving ASR between app and XPC service) | measured (renamed binary missed; XPC service got its own directory) | H |
| Different code-signing identifier (ANE only) | sidekick: "Same binary, another code-signing identifier: miss (the ANE recompiles)" | M |
| Different compute units or `MLComputePlan` use | sidekick: separate entries | M |
| `aned` daily GC of the system ANE cache | activity schedule measured; policy undocumented | L |
| Unexplained | repo-search #181 same-binary recompiles | L |

A rebuilt binary with the same name and identifier did **not** miss here, which matches sidekick and explains repo-search's thrash (their Rust builds changed the identifier). Xcode signs Halo with a stable bundle ID, so app updates should hit; Debug builds that share the Release bundle ID share (and can overwrite) its cache.

### 5.4 Can Halo persist or pre-specialize?

- **Core ML on macOS 26 (Halo's floor): no.** There is no API to choose the cache location, mark entries non-purgeable or export a specialized program. `MLModel.compileModel(at:)` produces device-independent `.mlmodelc` only; specialization happens at load. [H] (sidekick's "Supported APIs" section and Apple's Core ML docs agree)
- **Core AI (macOS 27 family):** `AIModel.specialize(contentsOf:options:cache:cachePolicy:)` specializes without loading, `AIModelCache.model(for:options:)` tells you whether a specialization exists without doing work, `cachePolicy: .persistent` keeps entries through storage pressure, `xcrun coreai-build compile` does ahead-of-time compilation per device architecture, and app-group caches can be shared. But: it needs `.aimodel`/`.aimodelc` models (FluidAudio ships `.mlmodelc`), assets are still invalidated by every OS update, the macOS 27.0 notes list "`AIModelCache` entries might not honor the cache policy you provide" as fixed (169746264), and the `AIModel`/`AIModelCache` symbol pages list iOS, iPadOS, tvOS, visionOS and watchOS 27.0 but not macOS (the Core AI framework page does list macOS 27.0; checked 2026-11-30). Revisit when Halo's floor reaches macOS 27 and FluidInference or Halo publishes `.aimodel` conversions. [M]
- `CFFIXED_USER_HOME` (used by the sidekick audit to isolate experiments) would move the user cache out of `~/Library/Caches`, but it changes the whole process's home directory and nothing shows the bundles stop being purgeable. Do not ship it. [L]

### 5.5 What Halo does instead (the readiness plan)

1. **Load once, keep resident, warm every shape.** Measured: deleting the whole e5 cache directory under a live process did not affect it (12 more transcriptions at 57 to 68 ms; a new process then took 16.5 s). TypeWhisper's mid-dictation recompile shows Core ML can still need the on-disk bundle when it creates a new execution stream, so at load call each function the session will use (short window, 15 s window, streaming chunk sizes, decoder, joint, VAD, diarizer) once and keep the instances. [H for residency; M for "every shape"]
2. **Never let the service idle-exit** (section 4.3) and never unload the dictation model on a timer. VoiceInk's 45 to 55 s "first dictation after idle" (issue #1003) came from reloading the streaming encoder per session, not from the ANE. [H]
3. **Compile in a child, serve from the parent.** `HaloSpeech.xpc` spawns its own executable (`HaloSpeech --warm <models>`), so the child has the same name, bundle ID and signing identifier and fills the same cache, while the serving process keeps answering from loaded models (sidekick's design). Verify on Halo's real build that the child's loads hit the parent's cache. [M]
4. **Know when the cache is gone.** Persist the OS build (`sysctl kern.osversion`) and re-warm on change; watch `~/Library/Caches/<HaloSpeech bundle id>/com.apple.e5rt.e5bundlecache/<build>/` (a cheap `stat` every few minutes plus on wake and on `NSWorkspace.didWakeNotification`) and re-warm when bundles disappear; treat any load over 1 s as a compile.
5. **Never make the user wait silently.** While a compile runs, route dictation to Apple's `SpeechTranscriber` (system-managed model in `localspeechrecognition.xpc`, so no Halo compile; 09 measured 84 ms median and 1.76 % WER on test-clean) and show "Optimizing speech model (about 15 s)" in the HUD. Fall back to a GPU path only if SpeechTranscriber's locale assets are missing.
6. **Keep model identity stable.** Fixed model paths under Application Support, never rewrite weight files in place (sidekick found in-place rewrites can even serve stale GPU/CPU output), replace models by writing a new directory and switching atomically, and give Debug builds their own bundle ID (`...halo.debug`) so development never evicts the user's Release cache.
7. **Watch free disk space.** Below ~25 GB free (`volumeAvailableCapacityForImportantUsageKey`), show a non-blocking warning that dictation may pause to re-optimize models; purges on this Mac ran at ~11 to 14 GB free and repeated every 2 to 8 minutes while other agents kept downloading models.
8. **Account for the system ANE cache.** Each recompile leaves a ~1x-weights copy in `aned`'s cache that the user cannot delete (sidekick). Avoid needless recompiles in development (fixed paths, stable identity) and do not loop on retries.

---

## 6. (e) First-call-after-idle latency and ANE sharing

All runs: FluidAudio v0.18.5 (2026-11-28), Parakeet TDT 0.6B "Ultra" Core ML (int8 encoder), a 6.0 s LibriSpeech clip, `AsrManager.transcribe` in-process, harness `anelat/` (built as `faidle`). Busy machine (load average 9 to 20, other agents' Core ML work on the ANE).

### 6.1 Where the idle penalty comes from (`runs/idle_ultra.json`, 6 reps per cell, variants interleaved in random order)

| Variant (what happened during the gap) | gap 0.5 s median [min to max] | gap 2 s | gap 5 s |
|---|---|---|---|
| **Encoder only, first call after the gap** | **28.9** [27.1 to 37.7] | **27.7** [27.1 to 35.1] | **27.7** [26.9 to 30.1] |
| Encoder only, immediately after (hot) | 27.6 (all gaps) | | |
| Full pipeline, nothing during the gap (base) | 103.4 [45.3 to 159.8] | 133.1 [43.6 to 162.0] | 56.6 [47.0 to 393.6] |
| Dummy full transcription at "key-down", then gap | 111.4 | 110.0 | 93.6 |
| Dummy encoder call at key-down, then gap | 109.8 | 125.9 | 124.9 |
| Encoder keep-alive every 500 ms | 143.2 | 97.3 | 77.8 |
| Decoder keep-alive every 100 ms | 126.8 | 103.3 | 112.1 |
| 100 ms CPU spin right before | 135.4 | 95.9 | 94.0 |
| "Streaming preview": full pass every 640 ms | 109.2 | 128.2 | 161.2 |

All variants together were bimodal: one cluster at 44 to 70 ms and one at 100 to 165 ms. Findings:
- With gaps of 5 s or less the ANE encoder showed **no first-call penalty** (27.7 to 28.9 ms vs 27.6 ms hot), so there was nothing for a prewarm to remove, and **no prewarm or keep-alive changed the full-pipeline result**. The spread is CPU-side (section 6.2). This matches an M4 Pro Parakeet server whose 30 s keep-warm ping "made no difference" ([parakeet-ane-server README](https://github.com/Bigsy/parakeet-ane-server), MIT, 2026-10-13). [M]

### 6.1b Longer idle: the ANE does slow down, and a key-down prewarm helps (`runs/encgap.log`, `runs/longidle.log`, all at `.userInitiated`)

| Test | Without prewarm | With prewarm | n |
|---|---|---|---|
| Encoder-only first call after a 10 s gap | 42 to 65 ms (median ~57) vs 28 to 42 ms for the call right after | n/a | 4 |
| Encoder-only first call after a 30 s gap | 58 to 81 ms (median ~71) vs 27 to 48 ms right after | n/a | 4 |
| Full pipeline first call after a 10 s / 30 s gap | median ~96 / ~102 ms (61 to 123) vs ~68 / ~64 ms right after | n/a | 4 + 4 |
| **30 s idle, key-down, 3 s "speech", key-up final pass** | **median 94 ms** [63, 90, 94, 141, 198] | encoder dummy at key-down (43 to 73 ms, hidden while the user speaks): **median 64 ms** [51, 55, 64, 86, 125]; 1 s silence transcription at key-down: median 84 ms [64, 72, 84, 86, 97] | 5 per variant, interleaved |

- After 10 to 30 s of idle the ANE side costs an extra 20 to 35 ms on the first call (M4 Max, busy machine). [M]
- A single encoder call at key-down removes most of it for the following ~5 s; it costs ~28 to 70 ms of ANE time the user never sees. The encoder-only dummy beat the full silent transcription (it does not touch the CPU decode path). [M, n = 5]
- So report 12's "fire a dummy encoder call on hotkey-down" is right for the common case (first dictation after a pause of 10 s or more). Add a re-warm every ~3 to 5 s while recording for long utterances; a streaming preview that runs the encoder at that cadence already does it. Do not add a background keep-alive timer while idle: it costs power and the M4 Pro report saw no benefit from a 30 s ping.

### 6.2 What does help: thread QoS (`runs/qos_ultra.json`, gap 2 s, 10 reps per priority)

| Swift task priority for `transcribe` | First call after 2 s gap: median [min to max] | Immediately after: median [max] |
|---|---|---|
| `.utility` | 159.1 [45.8 to 311.8] | 125.8 [356.4] |
| `.medium` (default for a detached task) | 101.5 [72.3 to 366.0] | 126.4 [386.7] |
| `.userInitiated` | **64.1** [44.0 to 158.1] | 62.5 [155.1] |
| raw 33 (user-interactive class) | **61.5** [42.6 to 97.0] | 55.1 [121.2] |

On a loaded machine, low QoS lands the CPU half of the pipeline (mel on `.cpuOnly`, the per-token decoder/joint loop, Swift actor hops) on efficiency cores or behind other work; the ANE part is fixed at ~28 ms. Rule: **the dictation final pass runs at `.userInitiated` or higher end to end**, including inside `HaloSpeech.xpc`: send the request from a `.userInitiated` context, and give every queue, actor hop and detached task inside the service an explicit priority rather than trusting propagation (I did not test how much of the sender's QoS survives the XPC hop; check with Instruments' thread-state view in the first build). Meeting work runs at `.utility`. [M]

### 6.3 ANE sharing with a meeting pipeline (`runs/contend_*.log`, 25 dictation samples per row at random 0.8 to 1.6 s intervals; dictation at `.userInitiated`, meeting loop at `.utility` transcribing 15 s windows)

| Meeting load | Meeting windows/s (est. ANE-side busy fraction) | Dictation p50 | p90 | max |
|---|---|---|---|---|
| none (same process) | 0 | 55.9 | 64.5 | 73.4 |
| same process, one window per 1 s | 0.9 (0.10) | 56.2 | 80.5 | 97.3 |
| same process, every 250 ms | 2.7 (0.33) | 52.5 | 73.2 | 234.8 (one outlier) |
| same process, every 100 ms | 5.5 (0.45) | 49.6 | 64.9 | 79.3 |
| same process, back to back | 11.7 (~1.0) | **72.1** | **86.0** | 110.5 |
| separate process, every 250 ms | 2.8 to 2.9 | 47.2 | 55.0 | 57.3 |
| separate process, back to back | 11.3 to 13.7 | 46.9 | 70.9 | 78.8 |

- Up to ~45 % ANE duty from a meeting loop, dictation did not get slower. At saturation in the same process, p50 rose ~16 ms and p90 ~22 ms; from another process it did not rise. The meeting windows themselves slowed to 77 to 108 ms each at utility priority, which is fine for live captions. [M, n = 25 per row, busy machine]
- A real meeting pipeline (streaming ASR every 0.56 to 2 s, Silero VAD every 256 ms, diarizer every ~1 to 10 s) sits well under 45 % ANE duty, so the expected dictation cost during a meeting is ~0 to 20 ms. I did not run the actual VAD/diarizer models (not downloaded); the duty-cycle sweep stands in for them. [M]
- Design rule for `HaloSpeech.xpc`'s scheduler: one actor owns all ANE submissions with priority dictation-final > dictation-preview > meeting-live > meeting-repass; when a dictation final is pending, do not submit new meeting work, so dictation waits for at most one in-flight meeting request (~30 to 40 ms). That replaces report 12's "unbounded queue" worry with a bounded one. [M]

### 6.4 M4 Max vs base M1 to M3

| Chip | Workload | First call after idle | Steady | Source |
|---|---|---|---|---|
| M4 Max (this Mac) | Ultra encoder only, 0.5 to 5 s gaps | 27.7 to 28.9 ms | 27.6 ms | measured, [M] |
| M4 Max (this Mac) | Ultra encoder only, 10 / 30 s gaps | median ~57 / ~71 ms (42 to 81) | 27 to 48 ms | measured, busy machine, [M] |
| M4 Max (this Mac) | full pipeline, 30 s idle + 3 s speech, `.userInitiated` | 94 ms median; 64 ms with a key-down encoder dummy | 55 to 63 ms | measured, n = 5, [M] |
| M4 Max | full FluidAudio Ultra, default priority, quiet machine | ~80 ms (52 to 109) | ~40 ms | report 09 verification |
| M4 Max | full pipeline, 2 s gap, `.userInitiated`, busy machine | 61 to 64 ms median, max 158 ms | 55 to 63 ms | measured |
| M4 Pro | FluidAudio Unified int8, 8 s clip, 90 s idle | ~110 to 113 ms | ~62 ms | parakeet-ane-server README [M] |
| M1 Max | ~2 ms synthetic ANE workload, 5 s idle | ~260 ms (~123x steady) | ~2.1 ms | arXiv 2606.22283 (v2 2026-10-15), via report 12 verification; the paper measured only M1 and M5 silicon [M for M1] |
| base M1/M2/M3 | anything Halo-like | **not measured anywhere I found** | | gap |

Planning number until Halo's CI measures a base chip: release-to-final-ASR p50 60 to 120 ms, p95 300 ms on base M1 to M3; on M4 Max at `.userInitiated` with a key-down prewarm, p50 ~60 to 65 ms and p95 ~160 ms (busy machine). [L for base chips]

### 6.5 Where this leaves the end-to-end budget

Only the ASR slice is in scope here. Release-to-final-ASR measured ~45 to 65 ms p50 and up to ~160 ms p95 on M4 Max at `.userInitiated` (this report; ~94 ms median after 30 s idle without a key-down prewarm, ~64 ms with one) and ~80 to 110 ms after a pause on a quiet machine at default priority (09). The cleanup pass (11: ~130 ms TTFT, ~370 ms end to end for a 4B model) and insertion (07) dominate, so 10's 300 ms p50 target is at risk with a 4B cleanup model; a smaller cleanup model or skipping cleanup for short utterances is needed. Wispr's own 700 ms target (01) is comfortably reachable. The full reconciliation belongs to the latency-budget gap.

---

## 7. Package boundaries, entitlements and onboarding that follow

| Target | Links | Hardened runtime | Entitlements | Info.plist keys |
|---|---|---|---|---|
| `Halo.app` | UI, HaloCore, XPC protocol package, KeyboardShortcuts, GRDB | yes | `com.apple.security.device.audio-input`; not sandboxed (AX and event posting are incompatible with the sandbox, report 07) | `NSMicrophoneUsageDescription`, `NSAudioCaptureUsageDescription`, no `LSUIElement` |
| `HaloSpeech.xpc` | FluidAudio, Speech (fallback), XPC protocol package | yes | none needed for Core ML/ANE (measured); add audio-input only if capture moves here | `XPCService` dict (`ServiceType` Application); bundle ID stable forever (it names the e5 cache) |
| `HaloLLM.xpc` | mlx-swift, mlx-swift-lm, tokenizers, XPC protocol package | yes | none (VoiceInk precedent; measured Metal OK) | `XPCService` dict; MLX resource bundle inside the `.xpc` |

Onboarding: one identity, "Halo", for Microphone, Accessibility (27.3: Accessibility or Override with "Choose Apps"), Input Monitoring (if the listen-only tap needs it) and System Audio Recording. No helper rows, no second "Allow in the Background" toggle beyond `SMAppService.mainApp`.

---

## 8. Conflicts from earlier reports, resolved or narrowed

| Conflict | Resolution |
|---|---|
| Process isolation (02 vs 10 vs 11 vs 05 vs 07 vs 08) | Section 1: app + `HaloSpeech.xpc` + `HaloLLM.xpc`; 05's ModelManager inside `HaloLLM.xpc` under an app coordinator; no helper. |
| ANE idle penalty (12: ~260 ms on M1; 09 verifier: ~80 ms on M4 Max) | Both can be true. On M4 Max the encoder has no penalty for gaps up to 5 s and +20 to 35 ms after 10 to 30 s; the rest of 09's ~80 ms is CPU-side and is mostly removed by `.userInitiated` QoS. The 260 ms number is an M1 Max microbenchmark; base chips remain unmeasured. |
| "Dummy inference on key-down" (12) | Measured: helps after long idle (30 s idle: median 94 to 64 ms, n = 5), useless for back-to-back use. Build it as an encoder-only call, plus a re-warm every 3 to 5 s while recording; no idle keep-alive timer. |
| Why ASR belongs on the ANE | Confirmed as GPU isolation, not raw speed (09). Added: the ANE path is also nearly insensitive to a concurrent meeting loop (section 6.3). |
| 09's "warm load is not durable" | Explained: storage-pressure purge (section 5.2). |
| Dictation latency budget (04, 09, 10, 11, 12) | ASR slice pinned at ~45 to 65 ms p50 and up to ~160 ms p95 (M4 Max, `.userInitiated`, key-down prewarm after long idle); cleanup and insertion dominate (section 6.5). |
| Long-form meeting path (09 verification: FluidAudio loses accuracy beyond 15 s) | Out of scope; note that the meeting loop's cost to dictation is small either way. |

---

## 9. Proposed CLAUDE.md and README entries (the user asked for both to stay current)

I did not edit either file (this task may write only this report). Whoever owns them should add:

**CLAUDE.md, "Architecture invariants":**
- Halo ships as `Halo.app` (`.regular`) + `HaloSpeech.xpc` (Core ML/FluidAudio) + `HaloLLM.xpc` (MLX). No login-item helper, no LaunchDaemon. Launch at login via `SMAppService.mainApp`.
- Only `HaloSpeech.xpc` links FluidAudio; only `HaloLLM.xpc` links MLX. Never move a Core ML model to another process or bundle ID without planning a recompile.
- XPC services hold a transaction while models are loaded; the app reconnects and re-prepares on `interrupted`.
- The dictation final pass runs at `.userInitiated` or higher end to end; meeting work at `.utility`.
- On hotkey-down, send one encoder-only warm-up to `HaloSpeech.xpc`; re-warm every 3 to 5 s while recording; no keep-alive timer while idle.
- Never rewrite model files in place; never change model paths; Debug builds use a separate bundle ID.
- Any Core ML load over 1 s is a compile: show it in the HUD and use the SpeechTranscriber fallback.

**README, "Requirements and troubleshooting":** Apple Silicon, macOS 26+, at least 25 GB free disk recommended ("with less, macOS deletes Halo's optimized speech models and the first dictation after that can take 15 to 25 s"); after every macOS update the first launch re-optimizes models in the background.

---

## 10. Open questions and the spikes that answer them

1. **Visual HUD check** over Safari / QuickTime / YouTube full-screen video with `.regular` (section 2.4). One minute, needs a human or a Screen Recording grant.
2. **SMAppService login-item TCC attribution**: register a throwaway login item on a test account and read `tccd`'s AUTHREQ_ATTRIBUTION. Only needed if a helper is ever reconsidered.
3. **Base-chip idle latency**: run `anelat` (`idle`, `qos`, `encgap`, `longidle` modes) on an M1/M2/M3 Air on a quiet machine, plus `sudo powermetrics --samplers ane_power` to see ANE power-gating directly.
4. **Quiet-machine rerun** of sections 6.1 to 6.3 on this M4 Max (other agents were using the ANE).
5. **Warm-child cache sharing** in a real Xcode-signed `HaloSpeech.xpc`: confirm the child's compile is hit by the parent.
6. **macOS 27.x**: ANE memory attribution to the process; whether `AIModelCache` exists on macOS; re-run section 3 under 27.3's Override/Accessibility split.
7. **Purge prioritization**: why each purge removed only a few bundles (recently created ones in `faidle` and `fabench`) and left ~90 others. If APFS purges recently created purgeable files first, a freshly re-warmed cache is the most exposed.
8. **Execution-stream re-creation**: which FluidAudio calls create new E5 execution streams after load (the TypeWhisper failure mode), so the warm-up can cover them.

---

## 11. Method notes

- Every number marked "measured" came from code in the raw-data folder, run on this machine between 22:55 PST on 2026-11-30 and 00:01 PST on 2026-12-01. No TCC prompts were triggered; no system settings, login items or launch agents were changed. Side effects outside the scratch folder were unavoidable Core ML caches (`~/Library/Caches/{faidle,e5probe,e5probe_renamed,e5crash,dev.gapresearch.xpchost.ml,dev.gapresearch.xpchost.helper}/com.apple.e5rt.e5bundlecache`; all but the shared `faidle` one were deleted after the run) and ANE compiles in `aned`'s system cache (about six Ultra encoder compiles, roughly 0.6 GB each, most of them forced by purges). The `faidle` cache was deleted once on purpose (it belongs to the research harness).
- Hit/miss for Core ML loads was judged from load times (miss 0.14 to 25 s, hit 8 to 300 ms by model) and cache-bundle birth times; `ANECompilerService` log counts were unusable because other agents were compiling at the same time.
- Purges were read from `log show --predicate 'process == "deleted"'`; cache changes from a 60 s snapshot loop (`cachewatch/`).

## 12. Raw data (all under the scratch folder named at the top)

- `hud/` FSTarget and HUDHost sources and apps, `hud.log`, `hud2.log`.
- `xpc/` XPCHost.app (service + helper), sources, `xpc.log`, `tccd.log`.
- `anelat/` latency harness (modes `idle`, `qos`, `contend`, `bgload`, `fgonly`, `resident`, `encgap`).
- `runs/` `idle_ultra.json`, `qos_ultra.json`, `contend_inproc.log` (its JSON write aborted on a NaN after printing; the printed summary is the record), `contend_xproc_{0,250}.{json,log}`, `longidle.log`, `bgload_*.err`, `resident.log`, `encgap.log`, `*.ctx` (load and power state per run).
- `e5probe/` cache-key and crash tests (`run_keytest.sh`, `e5crash.swift`).
- `mtlmem/` per-process Metal allocation test.
- `cachewatch/` bundle snapshots, `progress.log`, `gone.log`.

## 13. Sources

Apple:
- DTS on full-screen overlays: https://developer.apple.com/forums/thread/826308 (May 2026)
- Responsible process / code: https://developer.apple.com/forums/thread/731504 (Jun 2023); On File System Permissions: https://developer.apple.com/forums/thread/678819 (revised 2026-09-18)
- Daemons and TCC inheritance: https://developer.apple.com/forums/thread/853725 (Oct 2026); helper bundle Accessibility: https://developer.apple.com/forums/thread/758554 (Jul 2024)
- XPC service lifecycle: https://developer.apple.com/forums/thread/847615 (Sep 2026); `xpc_transaction_begin()`: https://developer.apple.com/documentation/xpc/xpc_transaction_begin()
- AI frameworks without a user session: https://developer.apple.com/forums/thread/820379 (Mar to Jul 2026)
- Core AI caching guide: https://developer.apple.com/documentation/coreai/managing-model-specialization-and-caching ; AIModelCache: https://developer.apple.com/documentation/coreai/aimodelcache ; specialization and OS updates: https://developer.apple.com/forums/thread/831977 (Jun 2026)
- macOS 27 release notes (Core AI, TCC): https://developer.apple.com/documentation/macos-release-notes/macos-27-release-notes
- Device Control and Data Access changes: https://developer.apple.com/news?id=oqng0zjk (2026-11-16)
- `MTLDevice.currentAllocatedSize` / `recommendedMaxWorkingSetSize`, `os_proc_available_memory` platform lists: developer.apple.com documentation JSON, fetched 2026-11-30

Community and code (dates are issue/PR creation or last push):
- sidekick Core ML cache audit (MIT, M1 Max, macOS 27.0): https://github.com/ironblock/sidekick/blob/main/docs/design/coreml-cache.md (2026-10-24); PRs https://github.com/ironblock/sidekick/pull/162 and /166
- TypeWhisper #1605 (purge mid-dictation): https://github.com/TypeWhisper/typewhisper-mac/issues/1605 (2026-10-15)
- repo-search #181 and PR #185 (per-build cache names): https://github.com/May-Agent/repo-search/issues/181 (2026-11-01)
- VoiceInk #1003 and #595 (idle reloads, paging): https://github.com/Beingpax/VoiceInk/issues/1003 (2026-10-13), https://github.com/Beingpax/VoiceInk/issues/595 (2026-03-18); VoiceInk repo (GPL-3.0, XPC MLX service): https://github.com/Beingpax/VoiceInk
- parakeet-ane-server idle behaviour (M4 Pro): https://github.com/Bigsy/parakeet-ane-server (MIT, 2026-10-13)
- FluidAudio issues #1147, #961 and the Kokoro/BNNS crash family: https://github.com/FluidInference/FluidAudio/issues
- MLX metallib search: https://github.com/ml-explore/mlx/blob/main/mlx/backend/metal/device.cpp (mlx v0.32.5, 2026-11-25)
- Michael Tsai on System & App Protection Override: https://mjtsai.com/blog/2026/11/17/system-app-protection-override/
- arXiv 2606.22283 (ANE architecture and performance; M1 and M5 measured): https://arxiv.org/abs/2606.22283
- cmux #1325 (audio-input entitlement for children): https://github.com/manaflow-ai/cmux/issues/1325

Halo reports cross-referenced: 02, 04, 05, 07, 08, 09, 10, 11, 12 in `docs/research/`.
