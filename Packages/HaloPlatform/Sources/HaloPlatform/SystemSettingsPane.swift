import AVFoundation
import AppKit
import ApplicationServices
import CoreGraphics
import HaloCore

/// The System Settings panes Halo deep-links to (design.md D5). The anchors are undocumented, so every pane
/// also has a written path for the Settings guide (D7, K5).
public enum SystemSettingsPane: String, Sendable, CaseIterable {
    case microphone, typing, inputMonitoring, keyboard, sound
    /// Screen & System Audio Recording, whose System Audio Recording Only list holds Meeting audio
    /// (add-meeting-capture D14). The anchor is unverified until the idle-Mac run (task 12.8); `open()` falls back
    /// to `root`.
    case systemAudio
    /// Calendars (add-meeting-capture D13).
    case calendars

    /// The Privacy & Security root, opened when no handler takes a pane's URL.
    public static let root = URL(string: "x-apple.systempreferences:com.apple.preference.security")!

    private static let endLine = "If Settings shows another page, close any open sheet."

    public var url: URL {
        let security = "x-apple.systempreferences:com.apple.preference.security"
        return switch self {
        case .microphone: URL(string: "\(security)?Privacy_Microphone")!
        // On macOS 27.3 this anchor opens the System & App Protection Override list (gap-macos-27-3 section 6).
        case .typing: URL(string: "\(security)?Privacy_Accessibility")!
        case .inputMonitoring: URL(string: "\(security)?Privacy_ListenEvent")!
        case .keyboard: URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!
        case .sound: URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension")!
        case .systemAudio: URL(string: "\(security)?Privacy_AudioCapture")!
        case .calendars: URL(string: "\(security)?Privacy_Calendars")!
        }
    }

    /// The Settings guide's numbered lines (design.md D13), with `appName` as macOS shows it. Sound has no guide
    /// in D13, so its list is empty and no guide is shown for it.
    public func guideLines(regime: PermissionRegime, appName: String) -> [String] {
        let lines: [String] =
            switch self {
            case .microphone:
                ["Privacy & Security › Microphone", "Turn on \(appName)"]
            case .typing where regime == .protectionOverride:
                [
                    "Click + below the list", "Choose \(appName) under Recently Requested or in Applications",
                    "Choose the option that lets \(appName) control all apps", "Click Allow and enter your password",
                ]
            case .typing:
                [
                    "Privacy & Security › \(regime.typingListName)", "Turn on \(appName)",
                    "Confirm with Touch ID or your password",
                ]
            case .inputMonitoring:
                ["Privacy & Security › Input Monitoring", "Turn on \(appName), or click + and choose it"]
            case .keyboard:
                [
                    "Keyboard › Press 🌐 key to › Do Nothing",
                    "Keyboard › Dictation › Shortcut: a choice other than the 🌐 key",
                ]
            case .sound:
                []
            case .systemAudio:
                [
                    "Privacy & Security › Screen & System Audio Recording",
                    "Under System Audio Recording Only, turn on \(appName)",
                ]
            case .calendars:
                ["Privacy & Security › Calendars", "Turn on \(appName)"]
            }
        return lines.isEmpty ? [] : lines + [Self.endLine]
    }

    /// The typing guide for Allow All Apps when macOS 27.3 granted only chosen apps (design.md D13).
    public static func allAppsGuideLines(appName: String) -> [String] {
        [
            "Click (i) next to \(appName), then choose the option that lets it control all apps.",
            "If you don't see it, remove \(appName) with − and add it again with +.", endLine,
        ]
    }

    /// Paste from Other Apps, whose Allow lets Halo read the clipboard from macOS 27 (add-voice-commands round 3). The
    /// anchor is unverified until the owner's run (task 2.7); `openPasteFromOtherApps()` falls back to `root`.
    public static let pasteFromOtherApps = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard")!

    /// Opens Paste from Other Apps, or the Privacy & Security root when no handler takes its URL.
    @MainActor public static func openPasteFromOtherApps() {
        if !NSWorkspace.shared.open(pasteFromOtherApps) {
            NSWorkspace.shared.open(root)
        }
    }

    /// User-initiated repairs outside onboarding, which manages its own prompt and guide sequence.
    @MainActor public func requestAndOpen() {
        switch self {
        case .microphone where PermissionProbes.live.microphone() == .notDetermined:
            Task {
                _ = await PermissionRequests.microphone()
                open()
            }
            return
        case .typing where ControlPermission.liveScope() == .notGranted:
            #if !HALO_APP_STORE
                if PermissionRegime.current == .protectionOverride { PermissionRequests.requestPostEvent() }
            #endif
            PermissionRequests.promptTyping()
        case .inputMonitoring where !CGPreflightListenEventAccess():
            PermissionRequests.requestListen()
        default: break
        }
        open()
    }

    /// Opens the pane, or the Privacy & Security root when no handler takes the pane's URL.
    @MainActor public func open() {
        if !NSWorkspace.shared.open(url) {
            NSWorkspace.shared.open(Self.root)
        }
    }
}

/// The calls that ask macOS for a permission (design.md D5). Only onboarding and Diagnostics call them, on a
/// user's click; no test does.
@MainActor public enum PermissionRequests {
    /// Shows the system Microphone alert when the status is not determined; returns whether access is granted.
    public static func microphone() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    /// Shows the system alert that adds Halo to the typing list (Accessibility before 27.3).
    public static func promptTyping() {
        #if HALO_APP_STORE
            requestPostEvent()
        #else
            var options: [String: Any] = ["AXTrustedCheckOptionPrompt": true]
            if let key = ControlPermission.targetKey, let all = ControlPermission.allApplications {
                options[key] = all
            }
            _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
        #endif
    }

    /// Asks for event posting; on 27.3 it may list Halo under "Recently Requested".
    public static func requestPostEvent() {
        _ = CGRequestPostEventAccess()
    }

    /// Asks for Input Monitoring (listen-only events).
    public static func requestListen() {
        _ = CGRequestListenEventAccess()
    }
}

/// Quit and Reopen for checks macOS caches until relaunch (design.md D5, K16).
public enum Relaunch {
    /// Launches a new instance of this app, then terminates this one. Stays running if the launch fails.
    @MainActor public static func quitAndReopen() {
        quitAndReopen(
            open: {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.createsNewApplicationInstance = true
                _ = try await NSWorkspace.shared.openApplication(
                    at: Bundle.main.bundleURL, configuration: configuration)
            },
            terminate: { NSApplication.shared.terminate(nil) })
    }

    /// Quits Halo from the main run loop's next pass, for code running inside a main-actor task, where a direct
    /// `terminate` would hang once a delegate answers `.terminateLater` (see below).
    @MainActor public static func terminate() {
        onRunLoop { NSApplication.shared.terminate(nil) }
    }

    /// `terminate` runs from a run loop callout in the default mode, never inside the task that waited for the launch:
    /// AppKit runs a quit answered `.terminateLater` in a nested modal loop, and from inside a main-actor job that loop
    /// would block every later main-actor task, including the one that replies, so the quit would hang (add-voice-commands
    /// round 4). A menu item and Command-Q quit from such a callout too.
    @MainActor static func quitAndReopen(
        open: @escaping @MainActor () async throws -> Void, terminate: @escaping @MainActor () -> Void,
        perform: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void = Relaunch.onRunLoop
    ) {
        Task { @MainActor in
            do {
                try await open()
                perform(terminate)
            } catch {
                HaloLog.app.error("relaunch failed")
            }
        }
    }

    /// Runs `body` from the main run loop's next pass in the default mode, outside any task.
    @MainActor static func onRunLoop(_ body: @escaping @MainActor () -> Void) {
        let call = UncheckedCall(body)
        RunLoop.main.perform(inModes: [.default]) { MainActor.assumeIsolated { call.body() } }
    }

    private struct UncheckedCall: @unchecked Sendable {
        let body: @MainActor () -> Void
        init(_ body: @escaping @MainActor () -> Void) { self.body = body }
    }
}
