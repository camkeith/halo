#if DEBUG
    import AppKit
    import HaloPlatform

    /// Debug-only Meeting audio probe (add-meeting-capture D3, K1, task 12.8): runs the self-probe once, writes
    /// `{"buffers":n,"verdict":"granted|notGranted"}` and exits. Launch it through `open` so macOS attributes the
    /// tap, and any System Audio Recording prompt, to Halo, as `-HaloPermissionProbe` does.
    @MainActor
    enum TapProbeLaunch {
        /// Runs when launched with `-HaloTapProbe <absolute file>`; launch arguments only. The run ends the process.
        static func runIfRequested() -> Bool {
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: "-HaloTapProbe") else { return false }
            let path = arguments.indices.contains(index + 1) ? arguments[index + 1] : ""
            guard path.hasPrefix("/") else { fail("relativePath") }
            Task {
                let reading: TapProbeReading
                do {
                    reading = try await SystemAudioTap.Probe().run()
                } catch {
                    fail("probeFailed")
                }
                let result: [String: Any] = ["buffers": reading.buffers, "verdict": reading.verdict.rawValue]
                do {
                    let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
                    try data.write(to: URL(fileURLWithPath: path), options: .atomic)
                } catch {
                    fail("writeFailed")
                }
                print("probe done")
                exit(0)
            }
            return true
        }

        private static func fail(_ reason: String) -> Never {
            print("probe failed: \(reason)")
            exit(1)
        }
    }
#endif
