import AVFoundation
import AppKit
import ApplicationServices
import CoreGraphics
import HaloCore
import UniformTypeIdentifiers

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
                    "Privacy & Security › \(regime.typingListName)",
                    "Select \(appName) or click + to add it",
                    "Use Choose Apps and select only the app you want. If unavailable, cancel and paste with ⌘V.",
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
    /// Returns false when no Settings pane should be shown, including after a targeted native prompt.
    @discardableResult @MainActor public func requestAndOpen() -> Bool {
        switch self {
        case .microphone where PermissionProbes.live.microphone() == .notDetermined:
            Task {
                _ = await PermissionRequests.microphone()
                open()
            }
            return true
        case .typing where ControlPermission.liveScope() != .full:
            switch PermissionRequests.promptTyping() {
            case .cancelled: return false
            case .prompted where PermissionRegime.current == .protectionOverride: return false
            case .prompted, .settings: break
            }
        case .inputMonitoring where !CGPreflightListenEventAccess():
            PermissionRequests.requestListen()
        default: break
        }
        open()
        return true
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

    public enum TypingRequest: Sendable {
        case cancelled, prompted, settings
    }

    /// A targetless request is only valid before per-app access exists. Never combine the two prompts.
    public static func promptTyping() -> TypingRequest {
        #if HALO_APP_STORE
            guard PermissionRegime.current != .protectionOverride else { return .cancelled }
            _ = CGRequestPostEventAccess()
            return .prompted
        #else
            if PermissionRegime.current == .protectionOverride {
                return requestScopedTyping(
                    chooseApp: chooseTypingApp,
                    prompt: { options in
                        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
                    })
            }
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            return .prompted
        #endif
    }

    #if !HALO_APP_STORE
        private static func chooseTypingApp() -> String? {
            let picker = NSOpenPanel()
            picker.allowedContentTypes = [.applicationBundle]
            picker.allowsMultipleSelection = false
            picker.canChooseDirectories = false
            picker.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
            picker.message = "Choose one app where Halo can type and read text near the cursor."
            picker.prompt = "Choose App"
            guard picker.runModal() == .OK, let url = picker.url, let app = Bundle(url: url),
                app.object(forInfoDictionaryKey: "CFBundlePackageType") as? String == "APPL",
                let executable = app.executableURL, FileManager.default.isExecutableFile(atPath: executable.path)
            else { return nil }
            return app.bundleIdentifier
        }

        /// Treat the selected app's Info.plist as untrusted. Never pass a wildcard or Halo's own identifier.
        static func requestScopedTyping(
            key: String? = ControlPermission.targetKey, all: String? = ControlPermission.allApplications,
            ownID: String? = Bundle.main.bundleIdentifier, chooseApp: () -> String?, prompt: ([String: Any]) -> Void
        ) -> TypingRequest {
            guard let key, let all else { return .settings }
            guard let bundleID = chooseApp(), let ownID, bundleID.caseInsensitiveCompare(ownID) != .orderedSame,
                bundleID.caseInsensitiveCompare(all) != .orderedSame,
                bundleID.wholeMatch(of: /[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*/) != nil
            else { return .cancelled }
            prompt(["AXTrustedCheckOptionPrompt": true, key: bundleID])
            return .prompted
        }
    #endif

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
