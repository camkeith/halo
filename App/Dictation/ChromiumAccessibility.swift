import AppKit
import HaloPlatform

/// Chromium and Electron build their AX tree only after a client asks for it (add-dictation design.md D8 "Chromium
/// and Electron"): when an app of class `chromium` becomes active and typing is allowed for it, Halo reads the app
/// element's `AXRole` once, on the AX queue. It never sets an attribute on the app, neither the manual nor the
/// enhanced accessibility switch (lint guard 9 rejects both names).
final class ChromiumAccessibility {
    private let accessibility: any AccessibilityClient
    private let typingAllowed: (FrontmostApp) -> Bool
    private var observer: (any NSObjectProtocol)?

    init(accessibility: any AccessibilityClient, typingAllowed: @escaping (FrontmostApp) -> Bool) {
        self.accessibility = accessibility
        self.typingAllowed = typingAllowed
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let frontmost = app.map {
                FrontmostApp(
                    pid: $0.processIdentifier, bundleID: $0.bundleIdentifier, name: $0.localizedName,
                    bundleURL: $0.bundleURL)
            }
            MainActor.assumeIsolated { if let frontmost { self?.activated(frontmost) } }
        }
    }

    isolated deinit {
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }

    private func activated(_ app: FrontmostApp) {
        guard Self.isChromium(app), typingAllowed(app) else { return }
        Task { [accessibility] in await accessibility.readRole(pid: app.pid) }
    }

    /// The app bundle carries one of the Chromium or Electron frameworks (`AppClass.chromiumFrameworks`).
    static func isChromium(_ app: FrontmostApp) -> Bool {
        guard let bundleURL = app.bundleURL else { return false }
        let path = bundleURL.appendingPathComponent("Contents/Frameworks").path
        let frameworks = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
        return frameworks.contains(where: AppClass.chromiumFrameworks.contains)
    }
}
