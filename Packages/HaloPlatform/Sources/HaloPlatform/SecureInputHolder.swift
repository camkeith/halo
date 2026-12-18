import AppKit
import IOKit

#if !HALO_APP_STORE
    /// Which process holds Secure Input (add-dictation design.md D13). macOS reports the holder in the
    /// `kCGSSessionSecureInputPID` key of its `IOConsoleUsers` entry on a best-effort basis, so the copy says the app
    /// "has secure input on", never that it is at fault. The key is undocumented, so the store edition leaves it out and
    /// says "An app" (add-macos-testflight D10).
    public enum SecureInputHolder {
        static let pidKey = "kCGSSessionSecureInputPID"

        /// The holder's pid from the `IOConsoleUsers` array, nil when no session names one.
        public static func pid(from consoleUsers: [[String: Any]]) -> pid_t? {
            for user in consoleUsers {
                if let number = user[pidKey] as? NSNumber, number.int32Value > 0 { return number.int32Value }
            }
            return nil
        }

        /// The live read of `IOConsoleUsers` from the IORegistry root (no entitlement).
        public static func currentPID() -> pid_t? {
            let root = IORegistryGetRootEntry(kIOMainPortDefault)
            defer { IOObjectRelease(root) }
            guard
                let value = IORegistryEntryCreateCFProperty(root, "IOConsoleUsers" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue(),
                let users = value as? [[String: Any]]
            else { return nil }
            return pid(from: users)
        }

        /// The holder's localized name, nil when there is none or it is not a running app. Main actor, like every
        /// `NSRunningApplication` read here.
        @MainActor public static func currentAppName() -> String? {
            currentPID().flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName }
        }
    }
#endif
