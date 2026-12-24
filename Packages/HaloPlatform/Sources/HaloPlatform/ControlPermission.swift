import ApplicationServices
import Foundation

/// What Halo may do in other apps (design.md D6).
public enum ControlScope: String, Sendable, Codable, CaseIterable {
    /// Not trusted: Halo copies the words and the user pastes them.
    case notGranted
    /// macOS 27.3 Choose Apps: trusted, but only for the apps the user picked.
    case chosenAppsOnly
    /// Trusted for every app (always the case once trusted before 27.3).
    case full
}

/// The control scope check (design.md D6). Written from Apple's API and the behavior in
/// gap-macos-27-3 section 4; no code is copied from other projects.
public enum ControlPermission {
    #if !HALO_APP_STORE
        /// The 27.3 trust option key that names a target bundle id, present only on macOS 27.3 and
        /// later. Resolved by name, because the macOS 26.0 SDK does not declare it.
        public static let targetKey: String? = constant(named: "kAXTrustedCheckOptionTargetBundleIdentifier")
        /// `kAXTrustedCheckTargetAllApplications`, present only on macOS 27.3 and later.
        public static let allApplications: String? = constant(named: "kAXTrustedCheckTargetAllApplications")

        /// Reads a `CFStringRef` constant exported by a loaded image, or nil when no image exports it.
        private static func constant(named name: String) -> String? {
            guard let handle = dlopen(nil, RTLD_NOW), let symbol = dlsym(handle, name) else { return nil }
            return symbol.assumingMemoryBound(to: CFString.self).pointee as String
        }
    #endif

    /// The D6 table: not trusted is `notGranted`; trusted with no all-apps answer (before 27.3) is `full`;
    /// otherwise the all-apps answer decides between `full` and `chosenAppsOnly`.
    public static func scope(trusted: Bool, allAppsTrusted: Bool?) -> ControlScope {
        guard trusted else { return .notGranted }
        guard let allAppsTrusted else { return .full }
        return allAppsTrusted ? .full : .chosenAppsOnly
    }

    /// The scope of the running process, asking nothing of the user.
    public static func liveScope() -> ControlScope {
        let trusted = processTrusted()
        return scope(trusted: trusted, allAppsTrusted: trusted ? allAppsTrusted() : nil)
    }

    #if HALO_APP_STORE
        /// The store edition only sends Command-V, which macOS gates on event posting (add-macos-testflight D3). macOS
        /// keeps the launch-time answer until Halo reopens, and gives no per-app answer.
        public static func processTrusted() -> Bool { CGPreflightPostEventAccess() }
        public static func allAppsTrusted() -> Bool? { nil }
        public static func trusted(forBundleID _: String) -> Bool { processTrusted() }
    #else
        /// `AXIsProcessTrusted()`.
        public static func processTrusted() -> Bool { AXIsProcessTrusted() }

        /// Whether the process is trusted for all applications (27.3 and later), asking nothing; nil before 27.3.
        public static func allAppsTrusted() -> Bool? {
            guard let targetKey, let allApplications else {
                return PermissionRegime.current == .protectionOverride ? false : nil
            }
            let options = ["AXTrustedCheckOptionPrompt": false, targetKey: allApplications] as [String: Any]
            return AXIsProcessTrustedWithOptions(options as CFDictionary)
        }

        /// Whether the process may control the app with this bundle id (add-dictation design.md
        /// D8): on 27.3 and later the per-target answer, asking nothing; before 27.3 the global trust.
        public static func trusted(forBundleID bundleID: String) -> Bool {
            guard let targetKey else {
                return PermissionRegime.current != .protectionOverride && AXIsProcessTrusted()
            }
            let options = ["AXTrustedCheckOptionPrompt": false, targetKey: bundleID] as [String: Any]
            return AXIsProcessTrustedWithOptions(options as CFDictionary)
        }
    #endif
}
