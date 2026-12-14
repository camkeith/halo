#if DEBUG
    import AVFoundation
    import AppKit
    import ApplicationServices
    import HaloPlatform

    /// Debug-only permission probe: writes the app's current TCC state as one JSON object and exits, so an agent can
    /// show that a grant survives a rebuild under the self-signed Debug identity (add-permissions-onboarding D1).
    /// It reads the system calls directly and requests nothing.
    @MainActor
    enum PermissionProbe {
        /// Runs when launched with `-HaloPermissionProbe <absolute file>`; launch arguments only, so a stored
        /// preference with the same name never starts it. The run ends the process.
        static func runIfRequested() -> Bool {
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: "-HaloPermissionProbe") else { return false }
            let path = arguments.indices.contains(index + 1) ? arguments[index + 1] : ""
            guard path.hasPrefix("/") else { fail("relativePath") }
            let state: [String: Any] = [
                "accessibilityTrusted": AXIsProcessTrusted(),
                "keyboards": keyboardsLine(),
                "listenEventPreflight": CGPreflightListenEventAccess(),
                "microphone": microphoneState(),
                "postEventPreflight": CGPreflightPostEventAccess(),
            ]
            do {
                let data = try JSONSerialization.data(withJSONObject: state, options: [.sortedKeys])
                try data.write(to: URL(fileURLWithPath: path), options: .atomic)
            } catch {
                fail("writeFailed")
            }
            // Launched through `open`, which hides the exit status, so the caller checks this line.
            print("probe done")
            exit(0)
        }

        /// Codes only (add-onboarding-shortcuts spike S2): how many keyboards the IORegistry lists, whether one is
        /// built in, and the Fn decision.
        private static func keyboardsLine() -> String {
            let keyboards = KeyboardInventory.attached()
            let fn = KeyboardInventory.hasFnKeyboard(keyboards).map { $0 ? "1" : "0" } ?? "unknown"
            let builtIn = keyboards.contains(where: \.builtIn) ? 1 : 0
            return "keyboards=\(keyboards.count) builtIn=\(builtIn) fn=\(fn)"
        }

        private static func microphoneState() -> String {
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: "authorized"
            case .denied: "denied"
            case .restricted: "restricted"
            case .notDetermined: "notDetermined"
            @unknown default: "notDetermined"
            }
        }

        private static func fail(_ reason: String) -> Never {
            print("probe failed: \(reason)")
            exit(1)
        }
    }
#endif
