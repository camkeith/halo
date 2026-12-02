# 07. macOS System Integration for Halo (dictation anywhere + meetings)

Research date: 2026-11-30. Dev machine: Apple M4 Max, macOS 26.1 (build 25B78), Xcode 26.0.1 (17A400), Swift 6.2. All claims carry a confidence tag: **[High]** (Apple docs, SDK headers, or Apple engineer statements), **[Medium]** (multiple consistent community or vendor sources, or production open-source code), **[Low]** (single report, inference, or untested). Vendor marketing is labeled as such.

---

## 0. TL;DR

| Area | Recommendation | Confidence |
|---|---|---|
| Distribution | Developer ID + notarization + Hardened Runtime. **No App Sandbox, no Mac App Store** for the full product. | High |
| Minimum OS | macOS 26.0 (Liquid Glass, `CATapDescription.bundleIDs`, Swift Core Audio object API). Upgrade the dev machine to 26.4+ (glass backdrop fix). | Medium (product decision) |
| Global hotkey | Listen-only `CGEventTap` on a dedicated thread for Fn/Globe and modifier-only keys (Fn = keycode 63 + `.maskSecondaryFn` in `flagsChanged`). `KeyboardShortcuts` 3.1.0 (MIT) for user-recorded key combos. | High |
| Modes | Hold Fn >= 300 ms = push-to-talk; double-tap within 500 ms = hands-free lock; optional toggle mode; Esc cancels; always-on VAD writes to Halo notes, not into other apps by default. | Medium |
| Text insertion | Paste-first: write pasteboard, synthesize Cmd+V (layout-aware keycode), restore clipboard. AX `kAXSelectedTextAttribute` only for allowlisted native apps, with read-back verification. Unicode typing as a per-app fallback. Refuse when Secure Event Input is on. | Medium/High |
| Context | Accessibility only (focused app, focused element role, selected text, ~500 chars before cursor, window title). Browser URL via AppleScript, opt-in (Automation permission). Avoid Screen Recording entirely. | Medium |
| Permissions | Required: Microphone, Accessibility. Conditional: Input Monitoring (if tap creation fails), System Audio Recording Only (first meeting), Automation (browser URL). | Medium/High |
| Mic capture | `AVAudioEngine` input tap at hardware format, `AVAudioConverter` to 16 kHz mono Float32. Start capture on key-down. Prefer built-in mic when output is Bluetooth. Move to AUHAL if device pinning is needed. | High |
| Meeting audio | Core Audio process tap (global, excluding Halo) in a private aggregate device; separate mic stream aligned by host time. Not ScreenCaptureKit. | High |
| Meeting detection | Core Audio process objects: `isRunningInput` + bundle ID (Zoom `us.zoom.xos`, Teams `com.microsoft.teams2`, browsers), confirmed by AX window titles. Prompt the user; do not auto-record. | Medium |
| HUD | Borderless non-activating `NSPanel`, `.screenSaver` level, `[.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]`, `canBecomeKey = false`, `acceptsFirstMouse`. App runs as `.accessory` (LSUIElement). | High (DTS, tested on 26) |
| Look | SwiftUI `GlassEffectContainer` + `.glassEffect(...)` + `glassEffectID` morphing, `.buttonStyle(.glass)`. Fallback `NSVisualEffectView(.hudWindow, state: .active)` if non-key glass looks inactive. | High (APIs) / Medium (HUD behavior) |
| Concurrency | Audio and hotkey types are explicitly `nonisolated` / `@unchecked Sendable`; build callbacks in nonisolated factories; copy audio into `[Float]` before crossing actors; `@concurrent` for heavy work. | High |

---

## 1. Version landscape (what changed when)

| Release (date) | Change relevant to Halo | Source | Conf. |
|---|---|---|---|
| macOS 14.0 Sonoma (Sep 2023) | `AVAudioApplication.requestRecordPermission` (macOS 14.0); voice-processing ducking config `voiceProcessingOtherAudioDuckingConfiguration` (macOS 14.0). Core Audio "Process" objects (`kAudioHardwarePropertyProcessObjectList`, `kAudioProcessPropertyIsRunningInput`) appear in the Sonoma era. | Apple docs (AVAudioApplication), SDK `AVAudioIONode.h`, [forum 798884](https://developer.apple.com/forums/thread/798884) | High / Medium for process objects |
| macOS 14.2 (Dec 2023) | `AudioHardwareCreateProcessTap` / `AudioHardwareDestroyProcessTap` (`API_AVAILABLE(macos(14.2))` in `AudioHardwareTapping.h`); `NSAudioCaptureUsageDescription` (14.2). Community samples (AudioCap) treat 14.4 as the practical minimum. | SDK header; [Apple Info.plist key doc](https://developer.apple.com/documentation/bundleresources/information-property-list/nsaudiocaptureusagedescription); [AudioCap](https://github.com/insidegui/AudioCap) | High |
| macOS 15.0 Sequoia (Sep 2024) | Carbon `RegisterEventHotKey` with only Option/Shift modifiers fails (`-9868`); Apple engineer says intentional (anti key-logging). Screen Recording re-approval prompts (monthly). `SCStreamConfiguration.captureMicrophone` (15.0). Swift Core Audio object API (`AudioHardwareSystem`, `AudioHardwareProcess`, `AudioHardwareTap`) annotated `@available(macOS 15.0)` in the 26 SDK. | [forum 763878](https://developer.apple.com/forums/thread/763878); [9to5Mac Aug 2024](https://9to5mac.com/2024/08/14/macos-sequoia-screen-recording-prompt-monthly/); SDK swiftinterface | High |
| macOS 15.1 (Oct 2024) | Fewer Screen Recording prompts for daily-used apps; still not removable. | [MacRumors Oct 2024](https://www.macrumors.com/2024/10/07/apple-screen-recording-popup-update/) | Medium |
| macOS 15.2 (Dec 2024) | Option-based shortcuts reportedly allowed again for sandboxed third-party apps (Sindre Sorhus: the restriction only affected sandboxed apps). Later forum posts still report flakiness. | [Eternal Storms blog, updated for 15.2](https://blog.eternalstorms.at/2024/09/23/keyboard-shortcuts-using-option-and-or-shift-modifiers-only-no-longer-allowed-on-macos-sequoia/) | Medium |
| macOS 15.4 (Mar 2025) | `NSPasteboard.AccessBehavior` (15.4): default for the general pasteboard is "ask upon programmatic access"; opt-in developer preview via `EnablePasteboardPrivacyDeveloperPreview`. MediaRemote now entitlement-gated (third-party apps cannot read Now Playing). | Apple docs (AccessBehavior.default); [mjtsai May 2025](https://mjtsai.com/blog/2025/05/12/pasteboard-privacy-preview-in-macos-15-4/); [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter) | High / Medium |
| macOS 26.0 Tahoe (Sep 2025) | Liquid Glass (`glassEffect(_:in:)`, `GlassEffectContainer`, `NSGlassEffectView`, `.glass` button styles). `CATapDescription.bundleIDs` and `isProcessRestoreEnabled` (26.0). "Allow in the Menu Bar" user toggles. Spotlight clipboard history (a 26.0 beta test showed it skips items carrying `org.nspasteboard.ConcealedType`/`TransientType`). | Apple docs; SDK `CATapDescription.h`; [forum 794798](https://developer.apple.com/forums/thread/794798); [9to5Mac Jun 2025](https://9to5mac.com/2025/06/28/new-macos-tahoe-feature-solves-common-complaint/) | High / Medium |
| macOS 26.2 (Dec 2025) | Report: glass backdrop in a borderless transparent all-Spaces window stops updating (worked on 26.0/26.1). | [forum 810314](https://developer.apple.com/forums/thread/810314) | Low/Medium |
| macOS 26.4 (Mar 2026) | SwiftUI fix: "a non-opaque window that hosts glass content will correctly update the backdrop content behind the glass even if the window is inactive" (166828089). Terminal shows "Possible malware, Paste blocked" the first time commands are pasted from other apps. | [macOS 26.4 release notes](https://developer.apple.com/documentation/macos-release-notes/macos-26_4-release-notes); [9to5Mac Mar 25 2026](https://9to5mac.com/2026/03/25/macos-26-4-has-new-terminal-popup-warning-when-pasting-commands/) | High / Medium |
| macOS 27.0 Golden Gate (announced Jun 8 2026, shipped ~Sep 14 2026) | `installTap(onBus:...)` **deprecated** in favor of `installAudioTap(onBus:bufferSize:format:tapProvider:)` with a sendable block. "Apps can no longer access the local TCC database directly." Reduced menu item images. | Apple docs; [macOS 27 release notes](https://developer.apple.com/documentation/macos-release-notes/macos-27-release-notes); [MacRumors Sep 10 2026](https://www.macrumors.com/2026/09/10/macos-27-golden-gate-release-date/) | High |
| macOS 27.2 (RC Oct 19 2026, released ~Oct 26 2026) | "The `EnablePasteboardPrivacyDeveloperPreview` user default has been removed." Whether the pasteboard alert is now enforced by default is **unconfirmed**. | [macOS 27.2 release notes](https://developer.apple.com/documentation/macos-release-notes/macos-27_2-release-notes); [Mr. Macintosh](https://mrmacintosh.com/macos-golden-gate-27-2-update-everything-you-need-to-know/) | High (removal) / Low (meaning) |

Note: the task scope is macOS 14 to 26 and the dev machine is on 26.1, but macOS 27 shipped in September 2026. Halo should build against the 26 SDK now and be tested on 27.x before release.

---

## 2. Sandbox and Mac App Store: can Halo be sandboxed?

**Answer: not with the requested feature set. Ship outside the Mac App Store.** [High]

Facts:

1. Apple DTS (Quinn, March 2026) on the three TCC privileges: `PostEvent` (posting events, `CGEvent.post`), `ListenEvent` (event taps; shown as Input Monitoring) and `Accessibility` (inspecting other apps' UI). "APIs gated by `Accessibility` are incompatible with the App Sandbox"; `PostEvent` and `ListenEvent` are compatible. Also: `NSEvent.addGlobalMonitorForEvents` requires `Accessibility`, not `ListenEvent`. [High] [forum 820594](https://developer.apple.com/forums/thread/820594), [forum 780626](https://developer.apple.com/forums/thread/780626)
2. App Review rejects dictation and clipboard apps under Guideline 2.4.5 ("Apps may not use features designed to increase accessibility for other purposes") even when only `CGEvent.post` is used: clipboard manager rejected twice (Mar 2026), WhisperPad rejected (reported Jun 3 2026), Whisper Notes left the store (Mar 19 2026, cited "Accessibility features to create a hotkey" and insertion). Approval is inconsistent (Type Mac approved then frozen). [High] [forum 820594](https://developer.apple.com/forums/thread/820594), [mjtsai Jun 2026](https://mjtsai.com/blog/?p=52078), [Whisper Notes](https://whispernotes.app/en/blog/why-whisper-notes-left-mac-app-store)
3. Halo's context features (focused element, selected text, window titles, Electron `AXManualAccessibility`) are all Accessibility-gated, so they cannot work sandboxed. [High]
4. The agent must launch user-chosen MCP servers (`npx`, `uvx`, `docker`, arbitrary binaries). Child processes of a sandboxed app inherit the sandbox and cannot reach `~/.npm`, `~/.cache`, user repos, etc. [Medium, general sandbox behavior]
5. Browser URL via AppleScript in a sandbox needs per-target `com.apple.security.scripting-targets`, which most browsers do not define for "get URL". [Medium] [forum 790761](https://developer.apple.com/forums/thread/790761)

What a sandboxed "Lite" could still do (if ever wanted): Carbon hotkeys via KeyboardShortcuts (no permission; README says "fully sandboxed and Mac App Store compatible"), listen-only event taps with Input Monitoring, Core Audio taps, and "copy to clipboard, user presses Cmd+V" (the pattern Spokenly and Murmur use in their store builds). [Medium] [Spokenly docs](https://spokenly.app/docs/mac-app-store)

### Hardened Runtime configuration (Developer ID)

| Item | Value | Why |
|---|---|---|
| Entitlement `com.apple.security.device.audio-input` | `true` | Microphone with Hardened Runtime ("Audio Input" resource access). [High] Apple docs |
| Entitlement `com.apple.security.automation.apple-events` | `true` (only if browser URL via AppleScript) | Lets the app prompt for Automation. [High] |
| `NSMicrophoneUsageDescription` | purpose string | Mic prompt. |
| `NSAudioCaptureUsageDescription` | purpose string, **added directly to Info.plist** | System audio taps; without it recordings are silent. One report says Xcode ignores the `INFOPLIST_KEY_*` build setting for this key; verify with `plutil -p` on the built app. [Medium] [dev.to "2000 buffers of nothing"](https://dev.to/nickdelv/2000-buffers-of-nothing-3i8) |
| `NSAppleEventsUsageDescription` | purpose string (if AppleScript) | Automation prompt. |
| `LSUIElement` | `YES` | Agent app (no Dock icon by default); see section 10. |
| Accessibility, Input Monitoring, Core Audio taps | no entitlement | TCC-only. |

Development hygiene: sign every debug build with the same Apple Development identity and keep the bundle ID fixed, or TCC drops grants on each rebuild. On Tahoe the Accessibility picker reportedly rejects bare Mach-O binaries, so run as a `.app`. Reset with `tccutil reset <Service> <bundle-id>`; valid service names include `Accessibility`, `PostEvent`, `ListenEvent`, `Microphone`, `AudioCapture`, `ScreenCapture`, `AppleEvents`. Test onboarding on a fresh VM (DTS warns cached TCC state confuses dev-machine tests). [High for service names] [Apple: Resetting access to protected resources](https://developer.apple.com/documentation/xcode/resetting-access-to-protected-resources-in-macos), [forum 811443](https://developer.apple.com/forums/thread/811443)

---

## 3. Permissions (TCC) and onboarding

### 3.1 Matrix

| Permission (System Settings name) | TCC service | Halo needs it for | Check | Request | Notes |
|---|---|---|---|---|---|
| Microphone | `Microphone` | Dictation, meeting mic | `AVAudioApplication.shared.recordPermission` (14.0+) or `AVCaptureDevice.authorizationStatus(for: .audio)` | `await AVAudioApplication.requestRecordPermission()` | Required. [High] |
| Accessibility | `Accessibility` + `PostEvent` | Synthesized Cmd+V, AX insertion, AX context, event taps, NSEvent global monitors | `AXIsProcessTrusted()`, `CGPreflightPostEventAccess()` | `AXIsProcessTrustedWithOptions([prompt: true])`, `CGRequestPostEventAccess()` | Required. Wispr Flow documents only Microphone + Accessibility on Mac. [High] [Wispr docs](https://docs.wisprflow.ai/articles/6478598909-using-flow-with-linux-wsl-and-terminal-applications) |
| Input Monitoring | `ListenEvent` | Listen-only event taps | `CGPreflightListenEventAccess()` / `IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)` | `CGRequestListenEventAccess()` (or creating the tap) | Forum reports say Accessibility also lets taps be created without an Input Monitoring prompt; another open-source project says Accessibility is "not a reliable proxy". Treat as conditional: request only if tap creation fails or no events arrive. [Medium, conflicting] [forum search summary 828052](https://developer.apple.com/forums/thread/828052), [minutes-core](https://docs.rs/crate/minutes-core/0.9.4/source/src/hotkey_macos.rs) |
| Screen & System Audio Recording, "System Audio Recording Only" section | `AudioCapture` | Core Audio taps (meetings) | **No public API.** Denied = silent zeros, `noErr` everywhere | First `AudioDeviceStart` on an aggregate device containing a tap | Apple: "The system prompts the user ... the first time it starts recording from an aggregate device that contains a Core Audio tap." [High] [forum 771864](https://developer.apple.com/forums/thread/771864) |
| Screen Recording | `ScreenCapture` | Avoid. Only for ScreenCaptureKit, screen OCR context, or `CGWindowListCopyWindowInfo` window names | `CGPreflightScreenCaptureAccess()` | `CGRequestScreenCaptureAccess()` | Monthly re-approval prompts since 15.0; app restart needed after grant. [High] |
| Automation (per target app) | `AppleEvents` | Browser URL via AppleScript | `AEDeterminePermissionToAutomateTarget(..., askUserIfNeeded: false)` | same with `true`, or first script run | Optional, opt-in. [High] |
| Pasteboard (future) | `Pasteboard` (tccutil name per community) | Reading clipboard to restore it | `NSPasteboard.general.accessBehavior` | prompt on programmatic read when enforced | See 5.4. [Medium] |
| Login Items | Background Task Management | `SMAppService.mainApp` | `.status` (`.requiresApproval`) | `register()` | User gets a "background item added" notification. [High] |

### 3.2 Onboarding UX (recommended)

Pattern (used by Wispr Flow, VoiceInk, Hex): one full-window step per permission, a plain-language "why", one primary button that triggers the system prompt or opens the exact Settings pane, then **poll** status every 500 ms and auto-advance. Never block the whole app on optional permissions.

1. Welcome, choose hotkey (show the Fn/Globe default; detect external keyboard and suggest Right Option or Ctrl+Opt if Fn is not seen within a test press).
2. Microphone: call `requestRecordPermission()`; show a live level meter immediately after grant (instant proof it works).
3. Accessibility: call `AXIsProcessTrustedWithOptions(prompt: true)` once, then open the pane; show an animated hint "toggle Halo on". Poll `AXIsProcessTrusted()`. After it flips, recreate the event tap.
4. Hotkey test: "Hold Fn and say hello" into an embedded text field. If no `flagsChanged` arrives within a few seconds, fall back to requesting Input Monitoring (`CGRequestListenEventAccess()`), which usually needs "Quit and Reopen".
5. Globe key settings: deep-link to Keyboard settings and instruct "Press 🌐 key to: Do Nothing" and turn off Apple Dictation's Globe shortcut (Wispr's documented guidance). [Medium] [Wispr shortcuts troubleshooting via search result](https://docs.wisprflow.ai/troubleshooting/shortcuts)
6. Meetings (deferred until first use): explain system audio, then build the full tap pipeline (tap, aggregate, IOProc, `AudioDeviceStart`) for ~1 s to trigger the prompt, tear down, and verify by playing a short sound and checking for non-zero samples. [Medium] [dev.to](https://dev.to/nickdelv/2000-buffers-of-nothing-3i8)
7. Optional: browser URL context (Automation), launch at login.

```swift
import ApplicationServices
import AVFAudio
import CoreGraphics
import AppKit

enum PermissionKind: String, CaseIterable, Sendable { case microphone, accessibility, inputMonitoring }

enum Permissions {
    static func status(_ kind: PermissionKind) -> Bool {
        switch kind {
        case .microphone:      return AVAudioApplication.shared.recordPermission == .granted
        case .accessibility:   return AXIsProcessTrusted()
        case .inputMonitoring: return CGPreflightListenEventAccess()
        }
    }

    @MainActor
    static func request(_ kind: PermissionKind) async {
        switch kind {
        case .microphone:
            _ = await AVAudioApplication.requestRecordPermission()
        case .accessibility:
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
            openPane("Privacy_Accessibility")
        case .inputMonitoring:
            _ = CGRequestListenEventAccess()
            openPane("Privacy_ListenEvent")
        }
    }

    /// Anchors are community-documented, not Apple API; verify on each macOS release and fall back to the root pane.
    /// (A Nov 2026 forum post reports the Privacy_AllFiles anchor no longer deep-links on 27.3 betas.)
    @MainActor
    static func openPane(_ anchor: String) {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!
        if !NSWorkspace.shared.open(url) {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security")!)
        }
    }
}
```

Pitfalls:
- `AXIsProcessTrusted()` can keep returning `true` after the user removes the app from the list, and `CGPreflightPostEventAccess()` does not update while the process runs (DTS, Aug 2023). The reliable runtime probe is "try to create an active tap; NULL means no access". [Medium] [forum 735204](https://developer.apple.com/forums/thread/735204)
- Hex (MIT) observed `IOHIDCheckAccess` reporting denied while key events demonstrably flow (stale TCC cache) and treats delivered key events as proof of permission. [Medium] [Hex KeyEventMonitorClient.swift](https://github.com/kitlangton/Hex/blob/main/Hex/Clients/KeyEventMonitorClient.swift)
- macOS 27: do not read `TCC.db` to infer status; it is now blocked. [High] macOS 27 release notes.

---

## 4. Global hotkeys and recording modes

### 4.1 Mechanism comparison

| Mechanism | Permission | Modifier-only (Fn, Right Option) | Can swallow event | Works under Secure Event Input | Notes |
|---|---|---|---|---|---|
| Carbon `RegisterEventHotKey` (via **KeyboardShortcuts** 3.1.0, MIT, Sep 11 2026) | none | **No** | yes (hotkey consumed) | Untested, likely yes [Low] | Option/Shift-only combos restricted on 15.0. KeyboardShortcuts 3.0.0 (Jun 14 2026) is Swift 6, adds `events(for:)` streams and `repeatingKeyDownEvents`. Recorder warns about system conflicts. [High] [repo](https://github.com/sindresorhus/KeyboardShortcuts) |
| `CGEventTap`, `.listenOnly` | ListenEvent (or Accessibility, see 3.1) | **Yes** (`flagsChanged`) | no | Modifier-only `flagsChanged` still delivered; key combos blocked | Cannot cause system-wide input stalls. Recommended for Fn. [Medium] |
| `CGEventTap`, `.defaultTap` | Accessibility | Yes | yes (return `nil`) | same | A stalled callback delays every keystroke system-wide; revoking Accessibility while active has hung system input (Sequoia, Tahoe, Golden Gate; Sep 2026, FB24619068). [Medium] [forum 844416](https://developer.apple.com/forums/thread/844416) |
| `NSEvent.addGlobalMonitorForEvents` | Accessibility | Yes | no | same as tap | Only other apps' events; pair with a local monitor. Main-thread delivery. [High] DTS footnote in forum 820594 |

**Recommendation:** listen-only tap for Fn/modifier-only push-to-talk (default), KeyboardShortcuts for any user-recorded combo (toggle, hands-free, "paste last transcript", "open Halo"), and register Esc as a temporary KeyboardShortcuts hotkey only while recording so it is consumed instead of leaking to the target app (verify Esc-without-modifiers registration on 26.x). [Medium]

Secure Event Input evidence: Wispr's support doc states that when secure input is held (password field focused, Terminal "Secure Keyboard Entry", iTerm2, 1Password), Fn+Space and Escape stop working but **Fn hold-to-talk keeps working** "because Fn is a modifier key"; macOS can misattribute the holder app. This is a strong argument for a modifier-only default. [Medium, vendor doc] [Wispr secure input article](https://docs.wisprflow.ai/articles/8841649969-fix-flow-shortcuts-blocked-by-macos-secure-keyboard-entry-secure-event-input), [1Password community](https://www.1password.community/1password-at-work-58/secure-input-blocking-other-apps-event-taps-25015)

### 4.2 Fn / Globe specifics

- In `flagsChanged`, Fn arrives as keycode 63 (`kVK_Function`) with `CGEventFlags.maskSecondaryFn` (0x800000) set on press and cleared on release. Always gate on the keycode: `maskSecondaryFn` is also set for arrow and navigation keys. [High] [Apple CGEventFlags](https://developer.apple.com/documentation/coregraphics/cgeventflags), [keytap PR](https://gh.hhj520.top/jamiepine/keytap/pull/3)
- The system acts on Globe itself ("Press 🌐 key to" change input source / emoji / dictation, Fn-E emoji, double-Fn Apple Dictation). Consuming the event in a tap is not a documented way to stop that; instruct users to set "Do Nothing". [Medium]
- Many non-Apple keyboards never send Fn to the OS. Wispr falls back to Ctrl+Opt (hold) and Ctrl+Opt+Space (hands-free) "if your Mac doesn't use Fn". [Medium] [Wispr hands-free doc](https://docs.wisprflow.ai/articles/6391241694-use-flow-hands-free)
- Right-side modifiers: keycodes 61 (Right Option), 54 (Right Command), 62 (Right Control), 60 (Right Shift).
- Karabiner-Elements, BetterTouchTool, Raycast, Hammerspoon can grab Globe first. [Medium]

### 4.3 Recommended tap implementation (Swift 6 safe)

```swift
import CoreGraphics
import Carbon.HIToolbox   // kVK_* constants
import os

enum HotkeyError: Error { case tapCreateFailed }

/// Listen-only tap on a dedicated high-priority thread, so main-thread stalls (SwiftUI layout,
/// model loading) can never make macOS disable the tap or delay input.
final class ModifierHotkeyTap: @unchecked Sendable {
    enum Event: Sendable { case down, up, otherKeyWhileHeld, tapReenabled }

    let events: AsyncStream<Event>
    private let continuation: AsyncStream<Event>.Continuation
    private let keyCode: Int64
    private let flag: CGEventFlags
    private let isHeld = OSAllocatedUnfairLock(initialState: false)
    private let tapBox = OSAllocatedUnfairLock<CFMachPort?>(initialState: nil)

    /// Fn: keyCode kVK_Function (63), flag .maskSecondaryFn. Right Option: 61, .maskAlternate.
    init(keyCode: Int = kVK_Function, flag: CGEventFlags = .maskSecondaryFn) {
        self.keyCode = Int64(keyCode)
        self.flag = flag
        (events, continuation) = AsyncStream.makeStream(of: Event.self, bufferingPolicy: .bufferingNewest(64))
    }

    func start() throws {
        let mask: CGEventMask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue)
        // C function pointer: no captures allowed; pass self through userInfo.
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                let me = Unmanaged<ModifierHotkeyTap>.fromOpaque(refcon!).takeUnretainedValue()
                me.handle(type, event)
                return Unmanaged.passUnretained(event)   // ignored for listen-only taps
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { throw HotkeyError.tapCreateFailed }   // no Accessibility / Input Monitoring

        tapBox.withLock { $0 = tap }
        let thread = Thread {
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            CFRunLoopRun()
        }
        thread.name = "halo.hotkey-tap"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap = tapBox.withLock({ $0 }) { CGEvent.tapEnable(tap: tap, enable: true) }
            continuation.yield(.tapReenabled)
        case .flagsChanged:
            guard event.getIntegerValueField(.keyboardEventKeycode) == keyCode else { return }
            let down = event.flags.contains(flag)
            let changed = isHeld.withLock { held -> Bool in
                defer { held = down }
                return held != down
            }
            if changed { continuation.yield(down ? .down : .up) }
        case .keyDown:
            // Ignore our own synthetic events (see HaloSynthetic.marker in section 5).
            if event.getIntegerValueField(.eventSourceUserData) == HaloSynthetic.marker { return }
            if isHeld.withLock({ $0 }) { continuation.yield(.otherKeyWhileHeld) }
        default:
            break
        }
    }
}

enum HaloSynthetic { static let marker: Int64 = 0x48414C4F } // "HALO"
```

Watchdog (lessons from Hex issue #250 and minutes-core, both production code): re-enable on `tapDisabledBy*`; recreate the tap on `NSWorkspace.didWakeNotification` and `sessionDidBecomeActiveNotification` (taps die silently after sleep); every 1 to 2 s check `CGEvent.tapIsEnabled(tap:)` and that Accessibility is still granted; if access disappears, tear the tap down immediately (critical if any `.defaultTap` is used). [Medium] [Hex](https://github.com/kitlangton/Hex/blob/main/Hex/Clients/KeyEventMonitorClient.swift)

### 4.4 KeyboardShortcuts for combos

```swift
import KeyboardShortcuts

extension KeyboardShortcuts.Name {
    static let toggleDictation = Self("toggleDictation")   // user records it during onboarding
    static let handsFree       = Self("handsFree")
    static let pasteLast       = Self("pasteLastTranscript")
}

@MainActor
final class ComboHotkeys {
    private var escTask: Task<Void, Never>?

    init(controller: DictationController) {
        KeyboardShortcuts.onKeyDown(for: .toggleDictation) { controller.keyDown() }
        KeyboardShortcuts.onKeyUp(for: .toggleDictation)   { controller.keyUp() }
        KeyboardShortcuts.onKeyUp(for: .handsFree)         { controller.toggleHandsFree() }
    }

    /// Register Esc only while recording so it is consumed and does not reach the target app.
    func setEscapeActive(_ active: Bool, onCancel: @escaping @MainActor () -> Void) {
        escTask?.cancel(); escTask = nil
        guard active else { return }
        let esc = KeyboardShortcuts.Shortcut(.escape, modifiers: [])
        escTask = Task { @MainActor in
            for await e in KeyboardShortcuts.events(for: esc) where e == .keyDown { onCancel() }
        }
    }
}
```

Sindre's guidance: do not ship an `initial:` shortcut in a public app; let the user pick. KeyboardShortcuts cannot listen to modifier-only keys or Caps Lock (README FAQ). [High]

A permission-free complement: expose "Toggle Dictation" as an App Intent so users can bind it in Shortcuts or Spotlight (VoiceInk ships `ToggleMiniRecorderIntent`). [Medium]

### 4.5 Recording modes (state machine)

Reference timings: Hex uses a 0.3 s minimum hold for modifier-only hotkeys (shorter taps are silently discarded so Option-for-special-characters and Fn taps do not trigger) and cancels if another key is pressed early; Wispr uses double-tap within 0.5 s for hands-free, Fn+Space to start/stop hands-free, Esc to cancel, and caps hands-free at 20 minutes (warning at 19). [Medium] [Hex hotkey semantics](https://github.com/kitlangton/Hex/blob/main/docs/hotkey-semantics.md), [Wispr hands-free](https://docs.wisprflow.ai/articles/6391241694-use-flow-hands-free)

```swift
enum RecordingMode: String, Codable, Sendable { case pushToTalk, toggle, alwaysOnVAD }

@MainActor @Observable
final class DictationController {
    enum Phase: Equatable { case idle, recording(locked: Bool), paused, finishing }
    private(set) var phase: Phase = .idle
    var mode: RecordingMode = .pushToTalk

    private var pressStart: ContinuousClock.Instant?
    private var lastShortTapUp: ContinuousClock.Instant?
    private let minHold: Duration = .milliseconds(300)
    private let doubleTapWindow: Duration = .milliseconds(500)
    private let audio: AudioPipeline

    init(audio: AudioPipeline) { self.audio = audio }

    func keyDown(_ t: ContinuousClock.Instant = .now) {
        switch phase {
        case .idle:
            if let up = lastShortTapUp, t - up < doubleTapWindow {
                phase = .recording(locked: true)        // double-tap: hands-free lock
                lastShortTapUp = nil
            } else {
                phase = .recording(locked: false)
                pressStart = t
            }
            audio.startCapture()                        // start now so the first syllable is kept
        case .recording(locked: true), .paused:
            finish()                                    // any press ends a locked session
        default:
            break
        }
    }

    func keyUp(_ t: ContinuousClock.Instant = .now) {
        guard phase == .recording(locked: false), let start = pressStart else { return }
        if t - start < minHold {
            if mode == .toggle {
                phase = .recording(locked: true)        // toggle: tap to start, tap to stop
            } else {
                audio.cancelCapture()                   // accidental tap
                phase = .idle
                lastShortTapUp = t
            }
        } else {
            finish()                                    // push-to-talk release
        }
    }

    func otherKeyWhileHeld() {                          // e.g. Fn+Arrow = Page Up, not dictation
        guard phase == .recording(locked: false), let s = pressStart, .now - s < minHold else { return }
        audio.cancelCapture(); phase = .idle
    }

    func toggleHandsFree() { phase == .idle ? keyDown() : finish() }
    func togglePause() {
        switch phase {
        case .recording: audio.setPaused(true);  phase = .paused
        case .paused:    audio.setPaused(false); phase = .recording(locked: true)
        default: break
        }
    }
    func cancel() { audio.cancelCapture(); phase = .idle }

    private func finish() {
        phase = .finishing
        Task { await audio.finishAndDeliver(); phase = .idle }
    }
}

@MainActor protocol AudioPipeline {
    func startCapture(); func cancelCapture(); func setPaused(_ paused: Bool); func finishAndDeliver() async
}
```

Always-on with VAD: keep the engine running, segment with a VAD (Silero-class model, e.g. via FluidAudio, Apache-2.0), transcribe segments into Halo's own notes/timeline. Do **not** auto-insert always-on speech into whatever app is focused unless the user explicitly enables it per app; the orange mic indicator will stay on permanently, which users notice. [Medium, design judgment] [FluidAudio](https://github.com/FluidInference/FluidAudio)

---

## 5. Inserting text into any app

### 5.1 Methods

| Method | How | Pros | Cons |
|---|---|---|---|
| **A. Pasteboard + synthetic Cmd+V** (default) | Write string, post Cmd+V `CGEvent`s, restore previous clipboard | Works in nearly every app incl. Electron, browsers, terminals, IMEs; one atomic insert; fast for long text | Touches the clipboard (managers, Spotlight history, future pasteboard alert); timing races; layout-dependent keycode |
| **B. AX `kAXSelectedTextAttribute`** | Set selected text of focused element | No clipboard; precise | Chromium/WebKit contenteditable and Electron often return `.success` but insert nothing; needs verification [Medium] [Mozilla bug summary in search](https://bugzilla.mozilla.org/show_bug.cgi?id=1672700) |
| **C. CGEvent unicode typing** | `keyboardSetUnicodeString` in <= 20 UTF-16 unit chunks | Works where paste is blocked (some web forms, remote desktops, games) | Slow; IMEs and autocomplete interfere; newlines execute in terminals; ~20 code units per event practical limit [Medium] [Qt forum](https://forum.qt.io/topic/46579/cgeventkeyboardsetunicodestring-will-only-process-up-to-20-characters) |
| D. AppleScript menu "Edit > Paste" / `keystroke` | System Events | Fallback in Hex | Needs Automation of System Events; slow |

What competitors do: Wispr Flow inserts via the clipboard ("Flow uses the clipboard temporarily"), may leave dictation on the clipboard after a failed insert, does not preserve file contents, PDF, RTFD or sound when restoring, uses Shift+Insert in some coding apps, and offers "Paste last transcript" (Ctrl+Cmd+V). [Medium, vendor doc] [Wispr: fix text not pasting](https://docs.wisprflow.ai/articles/7971211038-fix-text-not-pasting-after-dictation). Hex (MIT) tries Cmd+V, then the Edit menu via AppleScript, then AX insertion, and restores the clipboard after 500 ms. [High, code] [Hex PasteboardClient.swift](https://github.com/kitlangton/Hex/blob/main/Hex/Clients/PasteboardClient.swift)

### 5.2 App compatibility matrix (hypotheses to verify in a test harness)

| Target class | A: Cmd+V | B: AX set | C: typing | Notes |
|---|---|---|---|---|
| Native AppKit (TextEdit, Notes, Mail, Xcode, Pages) | Works | Works (verify read-back) | Works | Prefer B to avoid clipboard churn |
| Browsers, plain `<input>`/`<textarea>` (Safari, Chrome, Arc, Edge) | Works | Sometimes | Works | Default A |
| Browser contenteditable / Google Docs (canvas) | Works | Fails or no-op | Works, slow | A only |
| Electron (Slack, VS Code, Cursor, Notion, Discord, Obsidian) | Works (a Cursor forum report notes that if Cmd+V is broken in the app, Wispr breaks too) | Fails unless `AXManualAccessibility`, still flaky | Works | A |
| Terminals (Terminal, iTerm2, Ghostty, Warp, kitty) | Works; bracketed paste in modern shells; macOS 26.4+ Terminal may show "Possible malware, Paste blocked" on first paste of commands | Not supported | Works but `\n` executes | Strip trailing newlines; never auto-press Return |
| JetBrains IDEs (Java) | Works | Limited | Works | A |
| Secure/password fields | Do not insert | AX refuses (`AXSecureTextField`) | Blocked by secure input | Detect and show "Halo won't type into password fields" |
| Remote desktop / VMs (Citrix, Parallels, Screens, Jump) | Inconsistent; Wispr warns of stray characters | n/a | Often best | Per-app override to C |
| IME active (Japanese, Chinese, Korean) | Works (bypasses composition) | Works | Breaks | Force A when input source is an input mode |

Sources: Wispr docs (above), [Cursor forum](https://forum.cursor.com/t/no-copy-paste-behavior/167611), Hex code, [9to5Mac Terminal warning](https://9to5mac.com/2026/03/25/macos-26-4-has-new-terminal-popup-warning-when-pasting-commands/). Overall confidence: Medium; Halo should ship a per-bundle-ID strategy table that users can override.

### 5.3 Paste with clipboard restore

```swift
import AppKit
import Carbon.HIToolbox
import Sauce   // Clipy/Sauce, MIT, v2.5.2 (Jul 20 2026): layout-aware keycodes (Dvorak, AZERTY, ...)

@MainActor
final class PasteInserter {
    /// Types worth restoring. Reading every type forces lazy providers (Excel ranges, file promises)
    /// to render data, which can be slow, and every read is a "programmatic pasteboard access".
    private let restorable: [NSPasteboard.PasteboardType] =
        [.string, .rtf, .html, .png, .tiff, .fileURL, .URL, .init("public.utf8-plain-text")]
    private let maxSnapshotBytes = 8 * 1024 * 1024

    func insert(_ text: String, modifiersReleased: () async -> Void) async -> Bool {
        let pb = NSPasteboard.general
        let snapshot = snapshotItems(pb)

        pb.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        // nspasteboard.org conventions: clipboard managers skip these; a macOS 26.0 beta test showed
        // Spotlight clipboard history also skips items declaring Concealed/Transient types.
        item.setData(Data(), forType: .init("org.nspasteboard.TransientType"))
        item.setData(Data(), forType: .init("org.nspasteboard.AutoGeneratedType"))
        item.setString(Bundle.main.bundleIdentifier ?? "Halo", forType: .init("org.nspasteboard.source"))
        pb.writeObjects([item])
        let ourChange = pb.changeCount

        await modifiersReleased()   // never fire Cmd+V while the user still holds Fn/Option
        postCommandV()

        try? await Task.sleep(for: .milliseconds(400))   // slow apps read the pasteboard late (Hex uses 500 ms)
        guard pb.changeCount == ourChange, let snapshot else { return true }  // user copied something new: keep it
        pb.clearContents()
        pb.writeObjects(snapshot.map { dict in
            let restored = NSPasteboardItem()
            for (type, data) in dict { restored.setData(data, forType: type) }
            return restored
        })
        return true
    }

    private func snapshotItems(_ pb: NSPasteboard) -> [[NSPasteboard.PasteboardType: Data]]? {
        guard let items = pb.pasteboardItems, !items.isEmpty else { return [] }
        var total = 0
        var out: [[NSPasteboard.PasteboardType: Data]] = []
        for item in items {
            var dict: [NSPasteboard.PasteboardType: Data] = [:]
            for type in restorable where item.types.contains(type) {
                guard let data = item.data(forType: type) else { continue }
                total += data.count
                if total > maxSnapshotBytes { return nil }   // too big: skip restore rather than stall
                dict[type] = data
            }
            out.append(dict)
        }
        return out
    }

    private func postCommandV() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let v = Sauce.shared.keyCode(for: .v)               // not hard-coded kVK_ANSI_V
        for keyDown in [true, false] {
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: keyDown) else { continue }
            e.flags = .maskCommand                            // explicit flags: physical modifiers must not leak in
            e.setIntegerValueField(.eventSourceUserData, value: HaloSynthetic.marker)
            e.post(tap: .cghidEventTap)
        }
    }
}
```

Pitfalls:
- **Target drift**: record `NSWorkspace.shared.frontmostApplication` and the focused AX element at recording start; at insert time, if focus changed, either insert into the new focus (Wispr's behavior) or hold the transcript in the HUD with a Copy button. Make this a setting.
- **HUD focus**: the HUD must never become key, or Cmd+V lands in Halo (see section 10).
- **Keyboard layout**: Wispr has a known issue page for non-QWERTY layouts; Sauce resolves the keycode for "v" in the current layout. [Medium]
- **Clipboard managers** may still record the transient item if they ignore the conventions (Maccy, MIT, is a good reference implementation of the conventions). [Low/Medium]
- **Failed insert**: always keep the last transcript in Halo and provide "Paste last transcript" and "Copy" in the HUD.

### 5.4 Pasteboard privacy risk

- `NSPasteboard.AccessBehavior` (macOS 15.4+): "The default behavior for the General pasteboard is to ask upon programmatic access ... Once programmatic pasteboard access triggers the first pasteboard access alert ... the app starts being shown in System Settings, where the user can toggle the behavior." Reads caused by user input on a paste-related UI element do not alert; the new `detect` methods inspect types without reading. [High] Apple docs; [mjtsai](https://mjtsai.com/blog/2025/05/12/pasteboard-privacy-preview-in-macos-15-4/)
- Status: announced for "macOS 16" (May 2025); secondary sources through mid-2026 say not enforced by default on 26.x; macOS 27.2 **removed** the developer-preview default (Oct 2026). Enforcement on 27.2+ is unverified. [Low]
- Impact on Halo: the **snapshot read** for clipboard restore is a programmatic read and could trigger the alert. Writing is not described as alerting. Mitigation: check `NSPasteboard.general.accessBehavior`; if `.alwaysDeny`, skip snapshot/restore; if prompts appear, onboarding should explain "Allow" for Halo; prefer AX insertion where it verifiably works. Test on macOS 27.2 early.

### 5.5 AX insertion with verification

```swift
import ApplicationServices

enum AXInsert {
    static func insert(_ text: String) -> Bool {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.25)          // AX is synchronous IPC; a hung app would block us
        guard let el = element(system, kAXFocusedUIElementAttribute) else { return false }
        if (string(el, kAXSubroleAttribute) == (kAXSecureTextFieldSubrole as String)) { return false }

        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(el, kAXSelectedTextAttribute as CFString, &settable) == .success,
              settable.boolValue else { return false }

        let before = int(el, kAXNumberOfCharactersAttribute)
        let selLen = selectedRange(el)?.length ?? 0
        guard AXUIElementSetAttributeValue(el, kAXSelectedTextAttribute as CFString, text as CFString) == .success
        else { return false }
        // Chromium/Electron/WebKit contenteditable can report success and insert nothing: verify.
        guard let b = before, let after = int(el, kAXNumberOfCharactersAttribute) else { return false }
        return after == b - selLen + text.utf16.count
    }

    static func element(_ el: AXUIElement, _ attr: String) -> AXUIElement? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success, let v,
              CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }
    static func string(_ el: AXUIElement, _ attr: String) -> String? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success ? v as? String : nil
    }
    static func int(_ el: AXUIElement, _ attr: String) -> Int? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success ? (v as? NSNumber)?.intValue : nil
    }
    static func selectedRange(_ el: AXUIElement) -> CFRange? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, &v) == .success,
              let v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var r = CFRange()
        return AXValueGetValue(v as! AXValue, .cfRange, &r) ? r : nil
    }
}
```

### 5.6 Unicode typing fallback

```swift
func typeText(_ text: String, interChunkDelay: useconds_t = 2_000) {
    let source = CGEventSource(stateID: .combinedSessionState)
    let units = Array(text.utf16)
    var i = 0
    while i < units.count {
        var end = min(i + 20, units.count)                       // practical per-event limit
        if end < units.count, UTF16.isLeadSurrogate(units[end - 1]) { end -= 1 }  // keep surrogate pairs together
        var chunk = Array(units[i..<end])
        for keyDown in [true, false] {
            let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: keyDown)
            e?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
            e?.setIntegerValueField(.eventSourceUserData, value: HaloSynthetic.marker)
            e?.post(tap: .cghidEventTap)
        }
        usleep(interChunkDelay)
        i = end
    }
}
```

Secure Event Input: before any insertion, call `IsSecureEventInputEnabled()` (Carbon). If true, assume a password field may be focused: do not insert, show the transcript in the HUD instead. [Medium] [TN2150](https://developer.apple.com/library/mac/technotes/tn2150/_index.html)

---

## 6. Reading context

| Context | API | Permission | Notes |
|---|---|---|---|
| Frontmost app, bundle ID, PID | `NSWorkspace.shared.frontmostApplication`; observe `didActivateApplicationNotification` | none | [High] |
| Focused window title | `AXUIElementCreateApplication(pid)` -> `kAXFocusedWindowAttribute` -> `kAXTitleAttribute` | Accessibility | `CGWindowListCopyWindowInfo` names need Screen Recording; avoid. [High] |
| Focused element role/subrole | `kAXFocusedUIElementAttribute`, `kAXRoleAttribute`, `kAXSubroleAttribute` | Accessibility | Never read values of `AXSecureTextField`. |
| Selected text | `kAXSelectedTextAttribute` | Accessibility | Electron needs `AXManualAccessibility = true` on the app element; Chromium uses `AXEnhancedUserInterface`. Enabling these makes those apps build full AX trees (CPU/memory cost) and `AXEnhancedUserInterface` is known to disturb window animations; enable lazily and only for allowlisted apps. [Medium] [Electron accessibility docs](https://electronjs.org/docs/latest/tutorial/accessibility), [Electron PR 38102](https://github.com/electron/electron/pull/38102) |
| Text before cursor | `kAXSelectedTextRangeAttribute` + parameterized `kAXStringForRangeParameterizedAttribute` | Accessibility | Bounded window (e.g. 500 chars) instead of `kAXValueAttribute` (can be megabytes). [High, API] |
| Browser URL | AppleScript per browser (`URL of active tab of front window` for Chromium family incl. Arc; `URL of current tab of front window` for Safari), or AX `AXWebArea` -> `kAXURLAttribute` (Safari; Chrome only with accessibility enabled) | Automation (per browser) or Accessibility | VoiceInk supports Safari, Arc, Dia, Chrome, Comet, Edge, Brave, Opera, Vivaldi, Orion, Yandex via its URL path; Firefox excluded; "macOS may ask for Automation permission". [Medium] [VoiceInk mode triggers docs](https://tryvoiceink.com/docs/mode-triggers), [forum 729975](https://developer.apple.com/forums/thread/729975) |

```swift
import AppKit
import ApplicationServices

struct FocusContext: Sendable {
    var bundleID: String?
    var appName: String?
    var windowTitle: String?
    var role: String?
    var selectedText: String?
    var textBeforeCursor: String?
    var isSecureField = false
}

/// Runs off the main actor: AX calls are blocking IPC into the target app.
actor ContextReader {
    private let electronLike: Set<String> = ["com.tinyspeck.slackmacgap", "com.microsoft.VSCode",
                                             "com.todesktop.230313mzl4w4u92" /* Cursor */, "notion.id", "com.hnc.Discord"]

    func capture(pid: pid_t, bundleID: String?, appName: String?, maxChars: Int = 500) -> FocusContext {
        var ctx = FocusContext(bundleID: bundleID, appName: appName)
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        if let b = bundleID, electronLike.contains(b) {
            AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
        if let window = AXInsert.element(app, kAXFocusedWindowAttribute) {
            ctx.windowTitle = AXInsert.string(window, kAXTitleAttribute)
        }
        guard let el = AXInsert.element(app, kAXFocusedUIElementAttribute) else { return ctx }
        ctx.role = AXInsert.string(el, kAXRoleAttribute)
        if AXInsert.string(el, kAXSubroleAttribute) == (kAXSecureTextFieldSubrole as String) {
            ctx.isSecureField = true
            return ctx                                     // never read secure content
        }
        ctx.selectedText = AXInsert.string(el, kAXSelectedTextAttribute)
        if let sel = AXInsert.selectedRange(el), sel.location > 0 {
            var want = CFRange(location: max(0, sel.location - maxChars), length: min(maxChars, sel.location))
            if let param = AXValueCreate(.cfRange, &want) {
                var out: CFTypeRef?
                if AXUIElementCopyParameterizedAttributeValue(el, kAXStringForRangeParameterizedAttribute as CFString,
                                                              param, &out) == .success {
                    ctx.textBeforeCursor = out as? String
                }
            }
        }
        return ctx
    }
}
```

Privacy: store context only with the dictation it belongs to, show it in history, and let users exclude apps. Context feeds the LLM cleanup prompt and the knowledge graph, so redact obvious secrets.

---

## 7. Microphone capture (16 kHz, low latency)

Facts:
- The input node's format is the hardware format (commonly 48 kHz Float32). Installing a tap with a different sample rate on the input node fails; convert after the tap. On macOS the requested `bufferSize` is a hint; one developer measured that anything under 4800 frames is ignored (about 100 ms at 48 kHz). Read `frameLength`, never assume. [Medium] [forum 797033](https://developer.apple.com/forums/thread/797033)
- `installTap(onBus:bufferSize:format:block:)`: "The framework may invoke the tapBlock on a thread other than the main thread." Deprecated in the macOS 27 SDK in favor of `installAudioTap(onBus:bufferSize:format:tapProvider:)`, whose "tap block is sendable and can be safely called from any isolation domain". [High] Apple docs
- `AVAudioEngine` follows the system default input. To pin a device without changing the system default, either set `kAudioOutputUnitProperty_CurrentDevice` on `inputNode.audioUnit` before starting, or use an AUHAL input unit directly (VoiceInk, GPL-3.0, switched to an "AUHAL-based recorder that does not change system default device"; study only, do not copy). [Medium] [VoiceInk CoreAudioRecorder.swift](https://github.com/Beingpax/VoiceInk/blob/main/VoiceInk/Infrastructure/Audio/CoreAudioRecorder.swift)
- Handle `AVAudioEngineConfigurationChange` (device unplugged, sample rate change): the engine stops; reinstall the tap and restart.
- After long uptime with many sleep/wake cycles, `coreaudiod` can wedge and `AudioOutputUnitStart` fails with `kAudioHardwareNotRunningError`; surface a clear message (VoiceInk commit, Oct 17 2026). [Low/Medium]
- Voice processing (`setVoiceProcessingEnabled(true)`) ducks other audio and changes formats; do not enable it for dictation. If ever enabled, set `voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)` (macOS 14+). [High, API]

```swift
import AVFAudio

/// Deliberately not MainActor. Under Xcode 26 "default actor isolation = MainActor", mark it `nonisolated`.
final class MicCapture: @unchecked Sendable {
    let samples: AsyncStream<[Float]>                      // 16 kHz mono Float32 chunks
    private let continuation: AsyncStream<[Float]>.Continuation
    private let engine = AVAudioEngine()
    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                                       channels: 1, interleaved: false)!
    private var converter: AVAudioConverter?

    init() {
        (samples, continuation) = AsyncStream.makeStream(of: [Float].self, bufferingPolicy: .bufferingNewest(512))
    }

    func start() throws {
        let input = engine.inputNode
        let hw = input.outputFormat(forBus: 0)              // e.g. 48 kHz; must be used for the tap
        guard hw.sampleRate > 0, hw.channelCount > 0 else { throw NSError(domain: "Halo.NoInput", code: 1) }
        let conv = AVAudioConverter(from: hw, to: target)
        conv?.downmix = true                                 // proper mono mix for multi-channel inputs
        converter = conv
        input.installTap(onBus: 0, bufferSize: 1024, format: hw, block: makeTapBlock())
        engine.prepare()
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    /// Built in a nonisolated method so the closure cannot inherit @MainActor isolation
    /// (Swift 6 inserts a runtime isolation check that traps on the audio thread).
    private nonisolated func makeTapBlock() -> AVAudioNodeTapBlock {
        { [weak self] buffer, _ in self?.convertAndYield(buffer) }
    }

    private func convertAndYield(_ buffer: AVAudioPCMBuffer) {
        guard let converter else { return }
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
        var supplied = false   // if the SDK marks the input block @Sendable, move this into a small final class box
        var error: NSError?
        _ = converter.convert(to: out, error: &error) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let ch = out.floatChannelData?[0], out.frameLength > 0 else { return }
        continuation.yield(Array(UnsafeBufferPointer(start: ch, count: Int(out.frameLength))))  // Sendable copy
    }
}
```

Latency strategy:
- Start capture on key-down, not after the hold threshold (discard if it was a tap).
- Cold start on the built-in mic is fast; with Bluetooth headsets macOS switches to the HFP call profile (8 to 24 kHz, playback quality drops until the mic closes) and start-up is slow. Wispr's picker warns "AirPods may be slow to start and have more errors in dictation" and recommends the built-in mic. **Default: when the default output is Bluetooth and the default input is the same device, capture from the built-in mic** (device pinning above), with a setting to override. [Medium] [Wispr AirPods doc](https://docs.wisprflow.ai/articles/8533503284-knwon-audio-playback-airpod-issues-ios-macos), [Apple discussions](https://discussions.apple.com/thread/8250939)
- Keeping the engine always running for zero-latency pre-roll keeps the orange privacy indicator on and pins AirPods in HFP; only do that in always-on mode.
- Some developers report intermittent all-zero input buffers with valid formats; detect sustained digital silence and restart the engine. [Low] [forum 836713](https://developer.apple.com/forums/thread/836713)

---

## 8. Capturing meeting audio (system + mic)

### 8.1 Core Audio taps vs ScreenCaptureKit

| | Core Audio process taps | ScreenCaptureKit audio |
|---|---|---|
| OS | 14.2+ (header); 14.4+ practical | 12.3+ (`capturesAudio` 13.0; `captureMicrophone` 15.0) |
| Permission | "System Audio Recording Only" (`AudioCapture`), prompt on first `AudioDeviceStart` | Screen Recording (monthly re-approval on 15.x, restart after grant) |
| Granularity | Global, per process (`processes`), per bundle ID (26.0 `bundleIDs`, with `isProcessRestoreEnabled` to survive app relaunch), exclude list, mute while tapped | Per app/window/display content filters |
| Gotchas | Denial is silent; needs aggregate device; Info.plist key | Misses audio from background daemons such as `callservicesd`/`avconferenced` (FaceTime-style calls) per one developer |
| Apple guidance | Apple Media Engineer (Jun 2026): use Core Audio taps for audio from other apps | |

Recommendation: Core Audio taps. [High] [forum 832345](https://developer.apple.com/forums/thread/832345), [Apple sample "Capturing system audio with Core Audio taps"](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps). One SDK vendor states that on macOS 26+ a Screen Recording grant also covers Core Audio system audio. [Low/Medium] [RecordKit](https://nonstrict.eu/recordkit/guides/system-audio-recording.html)

Browser meetings: Chrome/Safari play audio from helper processes, so tapping the main browser PID can miss audio. A global tap excluding Halo is the robust default for meetings; per-app taps (bundle IDs on 26.0) are a refinement. [Medium]

### 8.2 Tap pipeline (pattern from AudioCap, BSD-2-Clause, and Apple's sample)

```swift
import CoreAudio
import AudioToolbox

final class SystemAudioTap: @unchecked Sendable {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private let ioQueue = DispatchQueue(label: "halo.system-audio.io", qos: .userInteractive)

    /// `onAudio` runs on ioQueue at IO cadence: copy samples out and return quickly (no locks, no awaits).
    func start(onAudio: @escaping @Sendable (UnsafePointer<AudioBufferList>, AudioStreamBasicDescription) -> Void) throws {
        // 1. Global stereo tap that excludes Halo's own output (chimes, TTS) to avoid feedback.
        let exclude = Self.processObject(for: getpid()).map { [$0] } ?? []
        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: exclude)
        desc.uuid = UUID()
        desc.isPrivate = true
        desc.muteBehavior = .unmuted
        try check(AudioHardwareCreateProcessTap(desc, &tapID))

        // 2. Private aggregate device hosting the tap. Host it on the built-in output if possible:
        //    the default output changes when headphones connect or Bluetooth switches profiles.
        let outputUID = try (AudioHardwareSystem.shared.defaultOutputDevice?.uid) ?? ""
        let composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Halo System Audio",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true,
                                               kAudioSubTapUIDKey: desc.uuid.uuidString]],
        ]
        try check(AudioHardwareCreateAggregateDevice(composition as CFDictionary, &aggregateID))

        // 3. Tap format (typically 48 kHz Float32 stereo); resample to 16 kHz downstream.
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        try check(AudioObjectGetPropertyData(tapID, &addr, 0, nil, &size, &asbd))
        let format = asbd

        // 4. First start triggers the System Audio Recording prompt. Denied => zeros, no error.
        try check(AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, ioQueue) { _, input, _, _, _ in
            onAudio(input, format)
        })
        try check(AudioDeviceStart(aggregateID, ioProcID))
    }

    func stop() {
        if let ioProcID {
            AudioDeviceStop(aggregateID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
        }
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        ioProcID = nil; aggregateID = AudioObjectID(kAudioObjectUnknown); tapID = AudioObjectID(kAudioObjectUnknown)
    }

    static func processObject(for pid: pid_t) -> AudioObjectID? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var qualifier = pid
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let err = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr,
                                             UInt32(MemoryLayout<pid_t>.size), &qualifier, &size, &object)
        return err == noErr && object != kAudioObjectUnknown ? object : nil
    }

    private func check(_ status: OSStatus) throws {
        guard status == noErr else { throw AudioHardwareError(status) }
    }
}
```

Pitfalls (mostly from the "2000 buffers of nothing" write-up, 2026, and AudioCap): [Medium]
- Tap creation does not prompt; `AudioDeviceStart` does. Silence detection is the only denial signal (one forum reply reports `kAudioDevicePermissionsError` when updating `kAudioTapPropertyDescription` while denied; unverified).
- A tap alone delivers nothing; it must be inside an aggregate device.
- Bluetooth ordering: opening the mic can flip AirPods to HFP; if the aggregate started first, the mic channel can fail silently. Start the mic first, then the tap.
- Test with speakers muted: acoustic bleed into the mic can make a broken tap look like it works.
- No public preflight API; AudioCap's permission check uses private TCC SPI (acceptable outside the store but fragile).

### 8.3 Mic + system alignment and echo

- v1: two independent streams (mic via `MicCapture`, system via tap), each chunk stamped with host time (`AVAudioTime.hostTime` / `AudioTimeStamp.mHostTime`), channel-labelled "me" vs "others". This gives free speaker separation for summaries.
- v2: one aggregate device containing the input device, the output device and the tap with drift compensation, giving one synchronized multi-channel IOProc.
- If the user is on speakers, the mic also hears remote participants. Dedupe in post-processing (drop mic segments whose text and timing match the system channel), or recommend headphones. Voice-processing AEC uses its own engine output as the echo reference, so it will not cancel Zoom's playback by default. [Low]

---

## 9. Detecting that a meeting started

Signals, cheapest first:

1. **Mic in use anywhere**: `kAudioDevicePropertyDeviceIsRunningSomewhere` on input devices (listener via `AudioObjectAddPropertyListenerBlock`). Tells you that some process uses the mic, not which. [High]
2. **Which process**: enumerate `kAudioHardwarePropertyProcessObjectList`; for each, `kAudioProcessPropertyIsRunningInput == 1`, then `kAudioProcessPropertyBundleID` and `kAudioProcessPropertyPID`. The 26 SDK also exposes a Swift wrapper, `AudioHardwareSystem.shared.processes` with `isRunningInput`, `bundleID`, `pid` (annotated macOS 15.0+). One developer reports listeners on `IsRunningInput` not firing (macOS 15.0.1), so listen on the process list and device "running somewhere" and re-scan, plus a 2 s poll as a backstop. [High for API, Medium for listener caveat] [forum 770348](https://developer.apple.com/forums/thread/770348)
3. **Confirm with window titles via AX** (no Screen Recording): Zoom "Zoom Meeting"/"Zoom Webinar", Meet tab titles beginning "Meet", Teams meeting windows. Recap (MIT) does title matching but via `SCShareableContent`, which needs Screen Recording; AX titles avoid that. [Medium] [Recap detectors](https://github.com/RecapAI/Recap/tree/main/Recap/Services/MeetingDetection)
4. Optional: calendar (EventKit) for meeting names and attendees.

Bundle IDs (verified locally or in Recap): Zoom `us.zoom.xos` (local Info.plist), Slack `com.tinyspeck.slackmacgap` (local), Teams `com.microsoft.teams2` (new) and `com.microsoft.teams` (classic), Chrome `com.google.Chrome`, Safari `com.apple.Safari`, Edge `com.microsoft.edgemac`, Firefox `org.mozilla.firefox`. Browser mic capture may be attributed to a helper process whose bundle ID extends the browser's (match by prefix). [Medium]

```swift
import CoreAudio

struct MicUser: Sendable, Hashable { let pid: pid_t; let bundleID: String? }

/// macOS 15+ Swift Core Audio API (present in the 26 SDK).
func currentMicUsers() -> [MicUser] {
    guard let processes = try? AudioHardwareSystem.shared.processes else { return [] }
    return processes.compactMap { p in
        guard (try? p.isRunningInput) == true, let pid = try? p.pid, pid != getpid() else { return nil }
        return MicUser(pid: pid, bundleID: (try? p.bundleID) ?? nil)
    }
}

let meetingApps: [String: String] = [
    "us.zoom.xos": "Zoom", "com.microsoft.teams2": "Teams", "com.microsoft.teams": "Teams",
    "com.tinyspeck.slackmacgap": "Slack huddle", "com.apple.FaceTime": "FaceTime",
]
let browserPrefixes = ["com.google.Chrome", "com.apple.Safari", "company.thebrowser.Browser",
                       "com.microsoft.edgemac", "com.brave.Browser", "org.mozilla.firefox"]
// If a mic user matches meetingApps, or a browser prefix AND an AX window title matches a meeting pattern,
// show a HUD prompt: "Zoom meeting detected. Record notes?" Exclude Halo's own dictation capture.
// Meeting end: no matching process has isRunningInput for ~20 s.
```

Product guidance: prompt rather than auto-record (consent laws differ by jurisdiction; Granola-style "always ask" is the safer default).

---

## 10. Floating HUD, menu bar, launch at login, activation policy

### 10.1 HUD panel

Apple DTS (May 2026, tested on macOS 26 with Safari, QuickTime and full-screen YouTube): use `NSApp.setActivationPolicy(.accessory)` (or `LSUIElement`), an `NSPanel` with `.nonactivatingPanel`, `isFloatingPanel = true`, `hidesOnDeactivate = false`, `level = .screenSaver` ("`.floating` (3) and `.statusBar` (25) both sit below full-screen content"), and `collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .stationary]`; then no Space-change observers are needed. "Regular foreground apps don't layer above other apps' full-screen Spaces." [High] [forum 826308](https://developer.apple.com/forums/thread/826308)

```swift
import AppKit
import SwiftUI

final class HUDPanel: NSPanel {
    init<Content: View>(@ViewBuilder content: () -> Content) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 380, height: 64),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary,
                              .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false                      // the glass draws its own depth
        isMovableByWindowBackground = true
        becomesKeyOnlyIfNeeded = true
        contentView = FirstMouseHostingView(rootView: content())
    }
    // Never take focus: the dictation target app must stay key so Cmd+V lands there.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Buttons in a non-key panel must act on the first click.
final class FirstMouseHostingView<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// Show without activating Halo:  hud.orderFrontRegardless()
// Position: bottom-center of the screen containing the mouse (NSScreen.screens + NSEvent.mouseLocation).
```

### 10.2 Agent vs regular app

- Run as an agent (`LSUIElement = YES`, menu bar extra, no Dock icon). This is what makes the HUD float over other apps' full-screen Spaces.
- When the user opens the main Halo window: `NSApp.setActivationPolicy(.regular)`, `NSApp.activate()` (cooperative activation, macOS 14+), open the window; when the last main window closes, return to `.accessory`.
- **Open question**: while `.regular`, the HUD may not appear over another app's full-screen Space (per the DTS statement). Spike it. If it fails, split into Halo.app (regular UI) plus an embedded LSUIElement helper (login item via `SMAppService.loginItem(identifier:)`) that owns hotkeys, audio and HUD, talking over XPC. Tradeoff: TCC grants then attach to the helper, and Tahoe's "Allow in the Menu Bar" list shows the helper bundle's name. [Medium] [forum 794920](https://developer.apple.com/forums/thread/794920)

### 10.3 Scenes, menu bar, login

```swift
import SwiftUI
import ServiceManagement

@main
struct HaloApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("Halo", id: "main") { MainView() }
            .defaultLaunchBehavior(.suppressed)      // macOS 15+: do not open the window at login
        MenuBarExtra("Halo", systemImage: "waveform") { MenuBarPanel() }
            .menuBarExtraStyle(.window)
        Settings { SettingsView() }
    }
}

enum LaunchAtLogin {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }
    static func set(_ on: Bool) throws {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }
}
```

Pitfalls:
- `MenuBarExtra` cannot be opened or closed programmatically; `orchetect/MenuBarExtraAccess` (MIT, updated Aug 2026) adds that. [Medium]
- Tahoe lets users hide menu bar items ("Allow in the Menu Bar"); Halo must stay reachable when hidden: handle `applicationShouldHandleReopen` (Spotlight or Finder launch) by showing the main window. DTS ties missing entries to apps that bypass `NSApplicationMain`. [Medium]
- macOS 27 hides most menu item symbol images by default; use `.labelStyle(.titleAndIcon)` where an icon matters. [High] macOS 27 notes.
- `SMAppService` requires macOS 13+; registering shows a system "background item" notification. [High]

---

## 11. Liquid Glass (macOS 26) for a high-tech look

APIs (all macOS 26.0+): `View.glassEffect(_:in:)` (default `.regular` in a `Capsule`), `Glass.regular/.clear/.identity`, `.tint(_:)`, `.interactive(_:)`, `GlassEffectContainer(spacing:)` (merges and morphs nearby glass shapes and improves performance), `glassEffectID(_:in:)`, `glassEffectUnion(id:namespace:)`, `glassEffectTransition(_:)`, `.buttonStyle(.glass)` / `.glassProminent`, `backgroundExtensionEffect()`; AppKit `NSGlassEffectView` (`contentView`, `cornerRadius`, `tintColor`, `style`) and `NSGlassEffectContainerView`. [High] Apple docs ([glassEffect](https://developer.apple.com/documentation/swiftui/view/glasseffect(_:in:)), [GlassEffectContainer](https://developer.apple.com/documentation/swiftui/glasseffectcontainer), [NSGlassEffectView](https://developer.apple.com/documentation/appkit/nsglasseffectview))

```swift
import SwiftUI

struct DictationHUD: View {
    @Bindable var model: HUDModel
    @Namespace private var glass

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 8) {
                LevelMeter(levels: model.levels)                     // 24-bar waveform, 30 fps
                    .frame(width: 150, height: 22)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .glassEffect(.regular.tint(model.isRecording ? .red.opacity(0.22) : nil).interactive(),
                                 in: .capsule)
                    .glassEffectID("meter", in: glass)

                if model.showControls {
                    Button { model.togglePause() } label: {
                        Image(systemName: model.isPaused ? "play.fill" : "pause.fill")
                    }
                    .buttonStyle(.glass)
                    .glassEffectID("pause", in: glass)

                    Button { model.hide() } label: { Image(systemName: "eye.slash") }
                        .buttonStyle(.glass)
                        .glassEffectID("hide", in: glass)
                }
            }
            .padding(8)
        }
        .animation(.spring(duration: 0.35, bounce: 0.2), value: model.showControls)
    }
}
```

HUD-specific caveats:
- Developers report that only the key window shows the "active" glass look; a non-key panel (our HUD by design) renders the inactive, foggier style, with no Apple workaround posted (Mar 2026). If that looks wrong, fall back to `NSVisualEffectView(material: .hudWindow, blendingMode: .behindWindow, state: .active)` for the HUD background and keep Liquid Glass for the main window. [Medium] [forum 818901](https://developer.apple.com/forums/thread/818901)
- 26.2 regression (glass backdrop in transparent windows not updating) is addressed by the 26.4 SwiftUI fix quoted in section 1. Dev machine on 26.1 should update. [High]
- Glass belongs on the control/navigation layer, not on content (HIG); `NavigationSplitView` sidebars and toolbars adopt it automatically. Respect Reduce Transparency (`NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency`) in custom fallbacks.
- macOS 27.0 fixed `.glass`/`.glassProminent` buttons missing hover outside toolbars. [High] macOS 27 notes.

---

## 12. Swift 6 strict concurrency pitfalls (audio callbacks, CGEventTap, AX)

1. **Inherited isolation traps.** A closure written inside a `@MainActor` type (or any file when Xcode 26's "Default Actor Isolation = MainActor" is on) is MainActor-isolated. When Core Audio, AVAudioEngine or a run loop calls it on another thread, Swift 6 inserts a runtime check that crashes (`dispatch_assert_queue_fail`). Fix: create callbacks in `nonisolated` functions or `nonisolated` types; mark audio/hotkey/AX classes `nonisolated` explicitly. [High] [forum 793455](https://developer.apple.com/forums/thread/793455), [Swift forums](https://forums.swift.org/t/crash-when-running-in-swift-6-language-mode/72431)
2. **Set project concurrency settings explicitly** (`SWIFT_VERSION = 6`, `SWIFT_DEFAULT_ACTOR_ISOLATION`, `SWIFT_APPROACHABLE_CONCURRENCY`) rather than relying on Xcode template defaults; sources disagree on what new Xcode 26 projects get. Known issue: default MainActor isolation wrongly adds `@MainActor` to Sendables (FB23264607). [Medium] [forum 836052](https://developer.apple.com/forums/thread/836052)
3. **SE-0461 (Swift 6.2)**: with `NonisolatedNonsendingByDefault` / approachable concurrency, `nonisolated async` functions run on the caller's actor. Mark ASR/LLM/graph work `@concurrent` or put it in its own actor so it never runs on the main actor. [High] [SE-0461 acceptance](https://forums.swift.org/t/accepted-with-modifications-se-0461-run-nonisolated-async-functions-on-the-caller-s-actor-by-default/79117)
4. **C callbacks** (`CGEventTapCallBack`, `AXObserverCallback`, `AudioObjectPropertyListenerProc`) cannot capture context: pass `Unmanaged.passUnretained(self).toOpaque()` in `userInfo`, keep the object alive for the tap's lifetime, and remember the callback runs on the thread whose run loop holds the source. If you add the source to the main run loop, use `MainActor.assumeIsolated { }` inside.
5. **Realtime discipline**: in IOProcs and render callbacks, no locks that can block, no allocation-heavy work, no `await`. Copy into a preallocated ring buffer or yield a `[Float]` copy (AVAudioEngine's tap thread is not the IO thread, so `AsyncStream.yield` is acceptable there; for HAL IOProcs prefer a lock-free ring buffer).
6. **Non-Sendable framework types** (`AVAudioPCMBuffer`, `AXUIElement`, `CGEvent`) must not cross actors; convert to value types first.
7. **State shared with callback threads**: `OSAllocatedUnfairLock` (macOS 13+) or `Synchronization.Mutex` (macOS 15+); atomics (swift-atomics) for meters.
8. **NotificationCenter closures** (`queue: .main`) are `@Sendable`; hop with `MainActor.assumeIsolated` or `Task { @MainActor in }`.
9. **macOS 27 SDK**: migrate `installTap` to `installAudioTap(...)` (sendable block) when moving to Xcode 27. [High]
10. KeyboardShortcuts 3.x is Swift 6 and its handlers run on the main actor; the Core Audio Swift classes are `@unchecked Sendable`. [High]

---

## 13. Audio ducking (lowering other audio while dictating)

- Do not pause media with synthesized media keys: since macOS 15.4 third-party apps cannot read Now Playing state through MediaRemote (entitlement-gated), so a "pause" can accidentally start playback. The `mediaremote-adapter` workaround runs through `/usr/bin/perl` (entitled) and is a fragile private-API hack. [Medium] [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter)
- Recommended: lower the default output device's volume during dictation and restore it after (skip when output is Bluetooth HFP or the property is not settable). The header documents `kAudioHardwareServiceDeviceProperty_VirtualMainVolume` as a 0.0 to 1.0 control "only when accessed via the Audio Hardware Service API", whose functions are marked deprecated since 10.11; verify `AudioObjectGetPropertyData`/`SetPropertyData` with this selector on target hardware, else fall back to per-channel `kAudioDevicePropertyVolumeScalar`. [Medium]
- Alternative with System Audio permission already granted (meetings users): a global tap with `muteBehavior = .mutedWhenTapped` silences other processes' output while active. [Medium, API exists; UX untested]
- Never enable voice processing just to duck; it changes input formats and ducks heavily by default.

```swift
import CoreAudio
import AudioToolbox

struct OutputDucker {
    private var saved: (device: AudioObjectID, volume: Float32)?

    mutating func duck(to level: Float32 = 0.3) {
        guard saved == nil, let dev = try? AudioHardwareSystem.shared.defaultOutputDevice else { return }
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                              mScope: kAudioDevicePropertyScopeOutput,
                                              mElement: kAudioObjectPropertyElementMain)
        var vol: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(dev.id, &addr, 0, nil, &size, &vol) == noErr, vol > level else { return }
        var newVol = level
        if AudioObjectSetPropertyData(dev.id, &addr, 0, nil, size, &newVol) == noErr { saved = (dev.id, vol) }
    }

    mutating func restore() {
        guard var s = saved else { return }
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                              mScope: kAudioDevicePropertyScopeOutput,
                                              mElement: kAudioObjectPropertyElementMain)
        AudioObjectSetPropertyData(s.device, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &s.volume)
        saved = nil
    }
}
```

---

## 14. Test matrix and pitfall checklist

Automate what can be automated (unit tests for the hotkey state machine with injected clocks, as Hex does in `HotKeyProcessorTests`); keep a manual matrix for TCC and app compatibility.

- [ ] Fn hold, Fn tap (discarded), Fn double-tap (hands-free), Fn+Arrow (cancelled), Esc cancel, Right Option fallback, external keyboard without Fn.
- [ ] Secure input on (Terminal Secure Keyboard Entry, focused password field, 1Password): Fn still works, insertion refused with HUD notice.
- [ ] Insertion into: TextEdit, Notes, Mail, Safari input, Safari contenteditable, Chrome, Google Docs, Slack, VS Code, Cursor, Notion, Terminal (26.4+ paste warning), iTerm2, Ghostty, JetBrains, Word, a remote desktop client, Japanese IME active, Dvorak layout.
- [ ] Clipboard: previous rich content (image, RTF, files) restored; user copies during the 400 ms window (not clobbered); clipboard managers ignore the transient item; macOS 27.2 pasteboard alert behavior.
- [ ] Sleep/wake, fast user switching, display changes: tap recreated, engine restarted, HUD on the right screen.
- [ ] Accessibility revoked while running: Halo tears down taps, no input hang.
- [ ] AirPods connected: built-in mic chosen by default; music quality not degraded during push-to-talk when pinned to built-in mic.
- [ ] Meetings: Zoom app, Meet in Chrome and Arc, Teams, FaceTime; permission denied path (silence detected); headphones vs speakers; device switch mid-meeting.
- [ ] HUD over full-screen Safari/Keynote/video, across Spaces, with Halo `.accessory` and `.regular`.
- [ ] Liquid Glass HUD appearance as a non-key panel; Reduce Transparency on.
- [ ] Fresh VM onboarding pass (no cached TCC state).

---

## 15. Open questions / spikes

1. Does the pasteboard access alert fire by default on macOS 27.2+ for snapshot reads? (Removal of the preview default suggests change.)
2. Does the HUD float over other apps' full-screen Spaces while Halo is `.regular`? If not, single process with policy switching vs helper agent.
3. On 26.x, does a listen-only tap receive `flagsChanged` with only Accessibility granted (no Input Monitoring)? Sources conflict.
4. Does the "System Audio Recording Only" grant re-prompt periodically like Screen Recording?
5. Is a Carbon hotkey for bare Escape reliable, and do Carbon hotkeys fire under Secure Event Input?
6. Can a non-key nonactivating panel render "active" Liquid Glass?
7. Minimum OS: macOS 26 only (recommended) vs 15 with fallbacks.
8. Toolchain: machine has Xcode 26.0.1 on macOS 26.1 while Xcode 26.4/26.5 and 27.x exist; decide when to move (Xcode 27 deprecates `installTap`).
9. Echo handling when users take meetings on speakers.
10. Policy for terminals (paste allowed, never press Return) and for always-on mode (Halo notes only by default).

---

## 16. Suggested additions for the project CLAUDE.md and README (for the orchestrator to merge)

The repo currently has no `CLAUDE.md` or `README.md` (only `openspec/` and `docs/research/`). The user asked for both to exist and stay current. Suggested content from this report:

**CLAUDE.md (platform constraints section):**
- Halo is distributed via Developer ID + notarization + Hardened Runtime; never enable App Sandbox (Accessibility, MCP subprocesses).
- Required TCC: Microphone, Accessibility. Conditional: Input Monitoring, System Audio Recording Only, Automation. Never require Screen Recording.
- Info.plist must contain `NSMicrophoneUsageDescription`, `NSAudioCaptureUsageDescription` (added directly), `LSUIElement = YES`; entitlement `com.apple.security.device.audio-input`.
- Audio, hotkey and AX types are `nonisolated`; callbacks are built in nonisolated factories; no MainActor closures handed to Core Audio, AVAudioEngine, CGEventTap or AX.
- Text insertion order: AX (allowlisted, verified) then paste (with restore) then typing; refuse when `IsSecureEventInputEnabled()`.
- Debug builds must use a stable signing identity; reset TCC with `tccutil reset <Accessibility|ListenEvent|PostEvent|Microphone|AudioCapture> <bundle-id>`.
- Keep `README.md` and this file updated in the same commit as any change to permissions, entitlements, hotkeys or build settings.

**README.md:** requirements (macOS 26+, Apple Silicon), permissions with one-line reasons, default shortcuts (Fn hold, Fn double-tap, Esc, Ctrl+Cmd+V paste last), Globe key setup ("Press 🌐 key to: Do Nothing"), troubleshooting (secure input, AirPods, terminals), build/signing steps.

---

## 17. Open-source references and licenses

| Project | License | Use |
|---|---|---|
| [sindresorhus/KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts) 3.1.0 (Sep 11 2026) | MIT | Dependency |
| [Clipy/Sauce](https://github.com/Clipy/Sauce) 2.5.2 (Jul 20 2026) | MIT | Dependency (layout-aware keycodes) |
| [insidegui/AudioCap](https://github.com/insidegui/AudioCap) | BSD-2-Clause | Core Audio tap reference; adaptable with attribution |
| [kitlangton/Hex](https://github.com/kitlangton/Hex) (archived; successor [anomalyco/hex](https://github.com/anomalyco/hex) is Rust) | MIT | Paste, event tap watchdog, hotkey semantics reference |
| [orchetect/MenuBarExtraAccess](https://github.com/orchetect/MenuBarExtraAccess) | MIT | Optional dependency |
| [RecapAI/Recap](https://github.com/RecapAI/Recap) | MIT | Meeting detection reference |
| [FluidInference/FluidAudio](https://github.com/FluidInference/FluidAudio) | Apache-2.0 | VAD / ASR (other report) |
| [cjpais/Handy](https://github.com/cjpais/Handy), [OpenWhispr](https://github.com/OpenWhispr/openwhispr), [Meetily](https://github.com/Zackriya-Solutions/meetily) | MIT | Cross-platform references |
| [p0deje/Maccy](https://github.com/p0deje/Maccy) | MIT | Pasteboard conventions reference |
| [Beingpax/VoiceInk](https://github.com/Beingpax/VoiceInk), [altic-dev/FluidVoice](https://github.com/altic-dev/FluidVoice), [lwouis/alt-tab-macos](https://github.com/lwouis/alt-tab-macos) | GPL-3.0 | **Study techniques only; do not copy code** |

## 18. Sources (primary first)

- Apple docs: [CGEventFlags](https://developer.apple.com/documentation/coregraphics/cgeventflags), [tapCreate](https://developer.apple.com/documentation/coregraphics/cgevent/tapcreate(tap:place:options:eventsofinterest:callback:userinfo:)), [NSPasteboard.AccessBehavior](https://developer.apple.com/documentation/appkit/nspasteboard/accessbehavior-swift.enum), [Capturing system audio with Core Audio taps](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps), [CATapDescription](https://developer.apple.com/documentation/coreaudio/catapdescription), [installAudioTap](https://developer.apple.com/documentation/avfaudio/avaudionode/installaudiotap(onbus:buffersize:format:tapprovider:)), [installTap](https://developer.apple.com/documentation/avfaudio/avaudionode/installtap(onbus:buffersize:format:block:)), [SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice), [MenuBarExtra](https://developer.apple.com/documentation/swiftui/menubarextra), [glassEffect](https://developer.apple.com/documentation/swiftui/view/glasseffect(_:in:)), [GlassEffectContainer](https://developer.apple.com/documentation/swiftui/glasseffectcontainer), [NSGlassEffectView](https://developer.apple.com/documentation/appkit/nsglasseffectview), [Resetting access to protected resources](https://developer.apple.com/documentation/xcode/resetting-access-to-protected-resources-in-macos), [Audio Input entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.device.audio-input), [NSAudioCaptureUsageDescription](https://developer.apple.com/documentation/bundleresources/information-property-list/nsaudiocaptureusagedescription).
- Apple release notes: [macOS 26.4](https://developer.apple.com/documentation/macos-release-notes/macos-26_4-release-notes), [macOS 27](https://developer.apple.com/documentation/macos-release-notes/macos-27-release-notes), [macOS 27.2](https://developer.apple.com/documentation/macos-release-notes/macos-27_2-release-notes), [What's new for enterprise in macOS Golden Gate 27](https://support.apple.com/en-us/148830).
- SDK headers inspected locally (Xcode 26.0.1, MacOSX26.0.sdk): `AudioHardwareTapping.h`, `AudioHardware.h`, `CATapDescription.h`, `AVAudioIONode.h`, `AudioHardwareService.h`, `CoreAudio.swiftmodule/arm64e-apple-macos.swiftinterface`.
- Apple Developer Forums: [820594](https://developer.apple.com/forums/thread/820594), [780626](https://developer.apple.com/forums/thread/780626), [811443](https://developer.apple.com/forums/thread/811443), [763878](https://developer.apple.com/forums/thread/763878), [844416](https://developer.apple.com/forums/thread/844416), [735204](https://developer.apple.com/forums/thread/735204), [734237](https://developer.apple.com/forums/thread/734237), [826308](https://developer.apple.com/forums/thread/826308), [800091](https://developer.apple.com/forums/thread/800091), [818901](https://developer.apple.com/forums/thread/818901), [810314](https://developer.apple.com/forums/thread/810314), [794920](https://developer.apple.com/forums/thread/794920), [794798](https://developer.apple.com/forums/thread/794798), [832345](https://developer.apple.com/forums/thread/832345), [771864](https://developer.apple.com/forums/thread/771864), [770348](https://developer.apple.com/forums/thread/770348), [797033](https://developer.apple.com/forums/thread/797033), [836713](https://developer.apple.com/forums/thread/836713), [732811](https://developer.apple.com/forums/thread/732811), [793455](https://developer.apple.com/forums/thread/793455), [836052](https://developer.apple.com/forums/thread/836052), [729975](https://developer.apple.com/forums/thread/729975), [790761](https://developer.apple.com/forums/thread/790761).
- Vendor docs (marketing-adjacent, used for behavior descriptions only): [Wispr Flow hands-free](https://docs.wisprflow.ai/articles/6391241694-use-flow-hands-free), [Wispr paste troubleshooting](https://docs.wisprflow.ai/articles/7971211038-fix-text-not-pasting-after-dictation), [Wispr secure input](https://docs.wisprflow.ai/articles/8841649969-fix-flow-shortcuts-blocked-by-macos-secure-keyboard-entry-secure-event-input), [Wispr AirPods](https://docs.wisprflow.ai/articles/8533503284-knwon-audio-playback-airpod-issues-ios-macos), [VoiceInk mode triggers](https://tryvoiceink.com/docs/mode-triggers), [RecordKit system audio](https://nonstrict.eu/recordkit/guides/system-audio-recording.html), [Spokenly MAS](https://spokenly.app/docs/mac-app-store).
- Press and blogs: [mjtsai pasteboard preview](https://mjtsai.com/blog/2025/05/12/pasteboard-privacy-preview-in-macos-15-4/), [mjtsai WhisperPad](https://mjtsai.com/blog/?p=52078), [Whisper Notes](https://whispernotes.app/en/blog/why-whisper-notes-left-mac-app-store), [Eternal Storms](https://blog.eternalstorms.at/2024/09/23/keyboard-shortcuts-using-option-and-or-shift-modifiers-only-no-longer-allowed-on-macos-sequoia/), [9to5Mac Terminal paste warning](https://9to5mac.com/2026/03/25/macos-26-4-has-new-terminal-popup-warning-when-pasting-commands/), [9to5Mac screen recording prompts](https://9to5mac.com/2024/08/14/macos-sequoia-screen-recording-prompt-monthly/), [MacRumors 27 release](https://www.macrumors.com/2026/09/10/macos-27-golden-gate-release-date/), [Mr. Macintosh 27.2](https://mrmacintosh.com/macos-golden-gate-27-2-update-everything-you-need-to-know/), [dev.to 2000 buffers of nothing](https://dev.to/nickdelv/2000-buffers-of-nothing-3i8), [TidBITS Fn key](https://tidbits.com/2023/11/16/the-hidden-secrets-of-the-fn-key/).

---

## Independent verification

Verifier pass on 2026-11-30 (adversarial re-check against primary sources: Apple docs JSON at developer.apple.com/tutorials/data, local SDK headers in Xcode 26.0.1 `MacOSX26.0.sdk`, Apple Developer Forums threads read in full, GitHub repos via `gh`, Mozilla Bugzilla REST). The body above is unchanged. Statuses: **Confirmed** (primary source matches), **Confirmed with correction** (core claim holds, a detail is wrong or overstated), **Unverifiable**, **Outdated**, **Refuted**.

### Verdict table

| # | Claim (short) | Verdict | Evidence checked | Correction or nuance |
|---|---|---|---|---|
| 1 | AX-gated APIs incompatible with App Sandbox; PostEvent/ListenEvent allowed; App Review still rejects under 2.4.5 | Confirmed with correction | [Forum 820594](https://developer.apple.com/forums/thread/820594): Quinn (DTS, Mar 2026) "The APIs gated by the `Accessibility` privileged are not compatible with the App Sandbox ... The APIs gated by the other two privileges _are_ compatible". OP's sandboxed clipboard manager used only `CGEvent.post` (no AX calls) and was rejected twice under 2.4.5; later posters (Jun, Sep 2026) report the same. [mjtsai, Jun 3 2026](https://mjtsai.com/blog/?p=52078): WhisperPad update rejected under 2.4.5. [Whisper Notes](https://whispernotes.app/en/blog/why-whisper-notes-left-mac-app-store) (Mar 19 2026, updated Nov 10 2026). | (a) The current text of [Guideline 2.4.5](https://developer.apple.com/app-store/review/guidelines/) (sub-items i to ix) contains no accessibility wording; "Apps may not use features designed to increase accessibility for other purposes" is rejection-notice language, not guideline text (Tsai makes the same point). (b) DTS explicitly declined to speak for App Review. (c) Report omits that Whisper Notes **returned to the Mac App Store in June 2026** without system-wide Fn voice typing. High confidence. |
| 2 | Fn = keycode 63 + `.maskSecondaryFn` in `flagsChanged`; must gate on keycode (flag also set for arrows); under secure input modifier-only presses still arrive, Fn+Space/Esc do not | Confirmed | SDK `Events.h`: `kVK_Function = 0x3F`. `CGEventTypes.h`: `kCGEventFlagMaskSecondaryFn = NX_SECONDARYFNMASK` (`0x00800000` in `IOLLEvent.h`). Apple doc abstract: "Indicates that the Fn (Function) key is down for a keyboard, mouse, or flag-changed event." `NSEvent.h`: function flag "Set if any function key is pressed"; [Cocoa-dev 2012](https://lists.apple.com/archives/cocoa-dev/2012/Jan/msg00247.html) notes arrows/PageUp/Home set it. [Hex KeyEventMonitorClient.swift](https://github.com/kitlangton/Hex/blob/main/Hex/Clients/KeyEventMonitorClient.swift) (MIT, archived) does `guard keyCode == kVK_Function` before reading `.maskSecondaryFn`. [Wispr secure-input doc](https://docs.wisprflow.ai/articles/8841649969-fix-flow-shortcuts-blocked-by-macos-secure-keyboard-entry-secure-event-input): Fn+Space and Escape stop, Fn hold and Fn double-press keep working; "secure input blocks Ctrl+Opt+Space but not the Ctrl+Opt hold". | Secure-input behavior rests on a vendor doc (undated, "last updated 1 month ago"); no Apple doc states that `flagsChanged` reaches taps under Secure Event Input. Keep as Medium and spike it. |
| 3 | macOS 15.0 Carbon hotkeys with only Option/Shift fail, intentional; reportedly relaxed in 15.2 for sandboxed apps; KeyboardShortcuts cannot do modifier-only | Confirmed with correction | [Forum 763878](https://developer.apple.com/forums/thread/763878): Apple Frameworks Engineer (Sep 2024) "intentional change ... There is no workaround; macOS Sequoia now requires that a hotkey registration use at least one modifier that is not shift or option." Same thread, Apple Frameworks Engineer (Nov 2024): "addressed in macOS 15.2 Beta 2 (Build: 24C5073e). The hotkey API now allows hotkeys with only Option (or Option-Shift)". [Eternal Storms](https://blog.eternalstorms.at/2024/09/23/keyboard-shortcuts-using-option-and-or-shift-modifiers-only-no-longer-allowed-on-macos-sequoia/) update note. KeyboardShortcuts [issue #65](https://github.com/sindresorhus/KeyboardShortcuts/issues/65) (Jan 2022) and [#206](https://github.com/sindresorhus/KeyboardShortcuts/issues/206) (Mar 18 2025). Releases: 3.0.0 (Jun 14 2026), 3.0.1 (Jun 17 2026), 3.1.0 (Sep 11 2026). | (a) The 15.2 relaxation is **Apple-confirmed**, not just "reported". (b) "Only sandboxed apps" is Sindre Sorhus's claim; Apple never mentioned sandboxing. A Nov 2025 forum reply still reports intermittent failures. (c) The README FAQ only says **Caps Lock** cannot be listened to; the modifier-only limitation comes from issue #65 ("not something I want to support") and #206 ("You cannot add global keyboard shortcuts without a modifier"). |
| 4 | Core Audio taps since 14.2; need `NSAudioCaptureUsageDescription`; prompt on first `AudioDeviceStart` of aggregate with tap; no public check API; denial = silence; Apple recommends taps over SCK (Jun 2026) | Confirmed with correction | SDK `AudioHardwareTapping.h`: `AudioHardwareCreateProcessTap ... API_AVAILABLE(macos(14.2))`. Apple doc for the plist key: introducedAt macOS 14.2. [Apple sample doc](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps): "you need to include the `NSAudioCaptureUsageDescription` key" and "The first time you start recording from an aggregate device that contains a tap, the system prompts you". [Forum 771864](https://developer.apple.com/forums/thread/771864): Apple Engineer (Jan 2025) same statement. No-check-API and silence-on-denial: community reply in 771864 (May 2025) and [AudioCap README](https://github.com/insidegui/AudioCap) ("There's no public API to request audio recording permission or to check"). | [Forum 832345](https://developer.apple.com/forums/thread/832345) (Media Engineer, Jun 2026) says only "Core Audio **also** offers a direct system audio capture API" plus a link. It does not explicitly compare with or recommend over ScreenCaptureKit. Treat "Apple recommends taps" as an implicit pointer (Medium). No-check-API and silent denial are community findings, not Apple statements (Medium/High, consistent across sources). AudioCap says 14.4; SDK says 14.2. |
| 5 | Core Audio lists mic-using processes with PID/bundle ID; 26 SDK Swift wrapper `AudioHardwareSystem.shared.processes` (macOS 15+); listeners may not fire, re-scan | Confirmed with correction | SDK `AudioHardware.h`: `kAudioHardwarePropertyProcessObjectList`, `kAudioProcessPropertyIsRunningInput = 'piri'`, `kAudioProcessPropertyBundleID = 'pbid'`. SDK `CoreAudio.swiftmodule/arm64e-apple-macos.swiftinterface`: `@available(macOS 15.0, *) open class AudioHardwareSystem ... @unchecked Sendable` with `open var processes: [AudioHardwareProcess]`; `AudioHardwareProcess` has throwing `pid`, `bundleID`, `isRunningInput`. [Forum 770348](https://developer.apple.com/forums/thread/770348) (Dec 2024, macOS 15.0.1, 0 replies): IsRunningInput/IsRunningOutput listeners never fire. | The Swift wrapper is not new in the 26 SDK: the 770348 poster was already calling `AudioHardwareSystem.shared.processes` with Xcode 16.1 (macOS 15 SDK). The listener caveat is a single unanswered report (Low/Medium); polling as a backstop remains sensible. |
| 6 | `NSPasteboard.AccessBehavior` (15.4+) default = ask on programmatic read; 27.2 removed the preview default; on-by-default status unconfirmed | Confirmed | Apple doc JSON (`AccessBehavior.default`, introducedAt 15.4): "The default behavior for the General pasteboard is to ask upon programmatic access. All other pasteboards default to always allow access." [macOS 27.2 release notes](https://developer.apple.com/documentation/macos-release-notes/macos-27_2-release-notes), AppKit > Deprecations: "The `EnablePasteboardPrivacyDeveloperPreview` user default has been removed. (186955507)". No other pasteboard text in the 27.2 notes; my searches found no primary source on default enforcement. | None to the claim. Still Low on meaning. Additional open question in "Missed" below (synthetic Cmd+V and the target app's read). |
| 7 | HUD over others' full screen requires `.accessory` + non-activating `NSPanel` at `.screenSaver` with canJoinAllSpaces/fullScreenAuxiliary/stationary; regular apps cannot | Confirmed with correction | [Forum 826308](https://developer.apple.com/forums/thread/826308), DTS Engineer accepted answer (May 2026), tested on macOS 26 with Safari, QuickTime Player and full-screen YouTube: "macOS doesn't layer regular foreground apps above other apps' full-screen Spaces"; `.screenSaver` (1000) because `.floating` (3) and `.statusBar` (25) "both sit below full-screen content"; behavior `[.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .stationary]`. | The claim's flag list omits **`.canJoinAllApplications`**, which DTS calls "the right option for spanning other apps' Spaces". SDK `NSWindow.h` (macOS 13+): "able to join all applications, allowing it to join other apps' sets and full screen spaces when eligible ... commonly be used for floating windows and system overlays." The report body (section 10.1 and the code) includes it; the TL;DR HUD row and the claim summary do not. DTS did not mention LSUIElement (the OP said it seemed equivalent). Single DTS source, so the `.regular` spike in section 10.2 is still required. |
| 8 | Cmd+V paste works almost everywhere (Wispr uses clipboard); AX `kAXSelectedTextAttribute` often reports success without inserting in Chromium/WebKit contenteditable/Electron | Confirmed with correction | [Wispr paste doc](https://docs.wisprflow.ai/articles/7971211038-fix-text-not-pasting-after-dictation): "Flow temporarily uses the clipboard"; "Mac does not preserve file contents, PDF, RTFD, or sound"; "A failed insertion can leave the dictation on the clipboard"; Paste last transcript Ctrl+Cmd+V. [Hex PasteboardClient.swift](https://github.com/kitlangton/Hex/blob/main/Hex/Clients/PasteboardClient.swift): `PasteStrategy` order `cmdV`, `menuItem`, `accessibility`; restore after 500 ms. [Mozilla bug 1672700](https://bugzilla.mozilla.org/show_bug.cgi?id=1672700), comment by Eitan Isaacson (Nov 19 2020). | The Mozilla comment says the AXSelectedText / AXSelectedTextRange setters "don't work in Chrome or Safari with aria textboxes"; it does **not** say they return success. "Reports success but inserts nothing" is supported only by community reports (e.g. r/MacOSApps, Mar 2025), so Low/Medium. The read-back verification in section 5.5 is still the right design. Also: the report's statement that Wispr "uses Shift+Insert in some coding apps" is not in the current Wispr doc (it mentions Ctrl+Shift+V for some terminals/IDEs, in a Windows context). |
| 9 | Revoking Accessibility with an active `.defaultTap` can hang input until restart (Sequoia/Tahoe/Golden Gate, Sep 2026, FB24619068; also 2023); `AXIsProcessTrusted` can stay true | Confirmed with correction | [Forum 844416](https://developer.apple.com/forums/thread/844416) (Sep 2026, FB24619068): `.defaultTap` returning events unchanged; "reproduces on macOS Sequoia, Tahoe, and Golden Gate"; "A forced restart is required when no remote session is available"; no `tapDisabledBy*` callback before the hang. Quinn (DTS) asked for a sysdiagnose; no mitigation given. [Forum 735204](https://developer.apple.com/forums/thread/735204) (Aug 2023): OP reports clicks blocked until restart and "AXIsProcessTrusted() continues to return true" after removal; Quinn agrees `CGPreflightPostEventAccess` does not update and suggests quit and relaunch. | `AXIsProcessTrusted` staleness is the OP's report, not a DTS statement (Medium). See "Missed" for why a polling watchdog does not mitigate this. |
| 10 | `installTap` deprecated in macOS 27 SDK for `installAudioTap` (sendable, any thread); Swift 6 MainActor-created closures crash on audio thread | Confirmed (with additions) | Apple doc JSON: `installTap(onBus:bufferSize:format:block:)` `deprecatedAt: 27.0` on all platforms; [`installAudioTap`](https://developer.apple.com/documentation/avfaudio/avaudionode/installaudiotap(onbus:buffersize:format:tapprovider:)) introducedAt macOS 27.0: "The tap block is sendable and can be safely called from any isolation domain." [Forum 793455](https://developer.apple.com/forums/thread/793455) (Jul 2025): crash inside the installTap block with `_swift_task_checkIsolatedSwift`; DTS (Kevin Elliott) explains capture in one context and call in another; fix `@Sendable` block plus copy samples. | Additions: `installAudioTap` needs a **macOS 27 runtime**, not just the 27 SDK, so with a macOS 26 minimum Halo must keep `installTap` behind `if #available(macOS 27, *)`. It `throws`, delivers `AVReadOnlyAudioPCMBuffer`, and documents bufferSize "Supported range is [100, 400] ms". The trap signature in 793455 is `_swift_task_checkIsolatedSwift` (SE-0423 dynamic isolation check), not `dispatch_assert_queue_fail` as section 12 suggests (both occur in the wild). |
| 11 | 26.2 glass backdrops in transparent windows stopped updating; 26.4 SwiftUI fix for non-opaque inactive windows; non-key panels show inactive glass | Confirmed with correction | [Forum 810314](https://developer.apple.com/forums/thread/810314) (Dec 2025, 0 replies): AppKit `NSGlassEffectView` in a borderless transparent, dock-level, canJoinAllSpaces window; worked on 26.0/26.1, cached backdrop on 26.2. [macOS 26.4 release notes](https://developer.apple.com/documentation/macos-release-notes/macos-26_4-release-notes), SwiftUI > Resolved Issues: "Fixed: On macOS, a non-opaque window that hosts glass content will correctly update the backdrop content behind the glass even if the window is inactive. (166828089) (FB21375029)". [Forum 818901](https://developer.apple.com/forums/thread/818901) (Mar 2026): non-key `NSPanel` renders "foggy" inactive look; DTS only asked for a sample. | The 810314 report is AppKit `NSGlassEffectView`, the 26.4 fix is listed under **SwiftUI**; nothing ties FB21375029 to that thread. Section 11 marks "addressed by the 26.4 SwiftUI fix" as [High]; it should be Medium (plausible inference). The 818901 poster was using `NSVisualEffectView`, so the suggested fallback only helps if `state = .active` is set explicitly (the report does specify it). |

### Missed or under-weighted items

1. **Bare Esc as a KeyboardShortcuts hotkey is likely unsupported.** Sindre Sorhus (issue #206, Mar 18 2025): "You cannot add global keyboard shortcuts without a modifier." Section 4.4's `Shortcut(.escape, modifiers: [])` plan may simply not register. The alternatives are a tradeoff: (a) observe Esc in the existing listen-only tap (works, but cannot swallow it, so Esc also reaches the target app), (b) call Carbon `RegisterEventHotKey` directly (a Hammerspoon thread on macOS 15.3.1 reports bare Escape still binds; weak evidence), or (c) a short-lived active tap (exposed to the claim 9 hang). Spike (b) first.
2. **The revocation hang cannot be prevented by polling.** In FB24619068 input stops as soon as TCC modifies the record, with no `tapDisabledBy*` callback, and `AXIsProcessTrusted` can stay stale. A 1 to 2 s watchdog (section 4.3) will not reliably beat it. Safer rule: never keep a `.defaultTap` alive; use listen-only taps for everything. Also, no source shows listen-only taps are immune: FB24619068 only tested `.defaultTap`, so the table's "Cannot cause system-wide input stalls" for listen-only is unverified (Medium at best). Add a revocation test with a listen-only tap to the test matrix.
3. **`installAudioTap` constraints** (macOS 27.0+ runtime, `throws`, read-only buffers, 100 to 400 ms bufferSize) should be in section 7 and the minimum-OS decision. The 100 ms floor is similar to the ~4800-frame floor the report already cites for `installTap`.
4. **Whisper Notes is back on the Mac App Store** (June 2026) without system-wide Fn typing: evidence that a store "lite" without AX insertion is viable, which supports the "sandboxed Lite" idea in section 2.
5. **Apple confirmed the Option-only hotkey fix in 15.2 beta 2 (Nov 2024)**, so section 1's "reportedly" and Medium can be raised for the fix itself; flakiness reports continue to Nov 2025.
6. **Synthetic Cmd+V and pasteboard privacy.** No primary source says whether a target app's pasteboard read triggered by a *synthesized* Cmd+V counts as user-initiated paste. If it does not, the alert would name the target app (Slack, Chrome), not Halo, once enforcement lands. Add this to open question 1 and the 27.2 test.
7. **Guideline citation accuracy.** Section 2 item 2 presents the 2.4.5 rejection wording as if it were the guideline; the published 2.4.5 has no accessibility clause. This matters if Halo ever appeals a rejection.
8. **Unsupported Wispr detail.** "Uses Shift+Insert in some coding apps" (section 5.1) could not be found in the cited Wispr doc; drop it or find a source.
9. **Confidence downgrades suggested:** section 11 "26.2 regression ... addressed by the 26.4 SwiftUI fix" from High to Medium; section 8.1 "Apple Media Engineer (Jun 2026): use Core Audio taps" reworded to "pointed to Core Audio taps as an alternative".

Overall reliability of the report: **high**. Every decision-critical claim held up against primary sources; the corrections are attribution and confidence fixes, plus the bare-Esc and `installAudioTap` availability gaps that affect implementation.
