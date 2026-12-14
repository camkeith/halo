#if DEBUG
    import AppKit
    import Foundation
    import HaloCore
    import HaloModels

    /// Debug-only self-test probe (add-model-self-test D13): runs supported checks on installed models with the real
    /// speech service, writes one JSON line per check and exits. It opens no encrypted store, drives no input, keeps
    /// its records in memory (nothing is written to `models.selfTest`) and runs with the quiet gate open.
    @MainActor
    enum SelfTestProbe {
        /// The longest the probe waits for every check: the 180 s load ceiling per model plus the sample runs.
        private static let ceiling: Duration = .seconds(900)

        /// Runs when launched with `-HaloSelfTestProbe <absolute file>`; launch arguments only, so a stored preference
        /// with the same name never starts it. The run ends the process.
        static func runIfRequested() -> Bool {
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: "-HaloSelfTestProbe") else { return false }
            let path = arguments.indices.contains(index + 1) ? arguments[index + 1] : ""
            guard path.hasPrefix("/") else { fail("relativePath") }
            let url = URL(fileURLWithPath: path)
            guard FileManager.default.createFile(atPath: path, contents: nil) else { fail("writeFailed") }
            Task {
                await run(writingTo: url)
                // Launched through `open`, which hides the exit status, so the caller checks this line.
                print("probe done")
                exit(0)
            }
            return true
        }

        private static func run(writingTo url: URL) async {
            // The probe only reads the store (`refresh()` makes no request), under the app's own Offline setting (D18).
            let egress = ModelEgressSettings(defaults: .standard).policy
            let coordinator = ResourceCoordinator(store: .live(egress: egress))
            await coordinator.refresh()
            let installed = ModelSelfTests.installedCheckIDs(readiness: coordinator.readiness)
            let speech = SpeechServiceClient.embedded()
            let checks = ModelSelfTests(
                installs: coordinator, service: .live(speech), store: .inMemory(), quiet: .alwaysOpen(),
                speechPin: { nil }, language: { .en })
            checks.start()
            // Lines are written as checks finish, so their order is the D6 run order.
            var pending = installed
            let clock = ContinuousClock()
            let deadline = clock.now + ceiling
            while !pending.isEmpty {
                for id in pending {
                    guard let line = line(for: id, checks: checks, final: clock.now >= deadline) else { continue }
                    append(line, to: url)
                    pending.removeAll { $0 == id }
                }
                try? await clock.sleep(for: .milliseconds(250))
            }
        }

        /// The finished check's JSON line (codes, ids and milliseconds only, D12), or nil while it runs; `final`
        /// reports a check still running at the ceiling as `probeTimeout`.
        private static func line(for id: String, checks: ModelSelfTests, final: Bool) -> [String: Any]? {
            var line: [String: Any] = ["model": id]
            if let load = checks.loadMilliseconds[id] { line["loadMs"] = load }
            switch checks.checks[id] {
            case .passed(let milliseconds, let engine)?:
                line["ok"] = true
                if let milliseconds { line["ms"] = milliseconds }
                if let engine { line["engine"] = engine.rawValue }
            case .failed(let failure)?:
                line["ok"] = false
                line["code"] = failure.rawValue
            default:
                guard final else { return nil }
                line["ok"] = false
                line["code"] = "probeTimeout"
            }
            return line
        }

        private static func append(_ line: [String: Any], to url: URL) {
            guard let data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]),
                let handle = try? FileHandle(forWritingTo: url)
            else { fail("writeFailed") }
            defer { try? handle.close() }
            do {
                try handle.seekToEnd()
                try handle.write(contentsOf: data + Data("\n".utf8))
            } catch {
                fail("writeFailed")
            }
        }

        private static func fail(_ reason: String) -> Never {
            print("probe failed: \(reason)")
            exit(1)
        }
    }
#endif
