#if DEBUG
    import AppKit

    /// `-HaloCalendarWriteProbe <absolute output file>` (add-calendar-editing 1.1, check P1): a person's check of what
    /// EventKit does on a throwaway calendar, before Halo is trusted with real events. It starts nothing else.
    enum CalendarWriteProbe {
        static let argument = "-HaloCalendarWriteProbe"

        static func outputFile(in arguments: [String]) -> URL? {
            guard let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1),
                arguments[index + 1].hasPrefix("/")
            else { return nil }
            return URL(filePath: arguments[index + 1])
        }

        static func runIfRequested(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
            guard arguments.contains(argument) else { return false }
            guard let file = outputFile(in: arguments) else {
                NSApp.terminate(nil)
                return true
            }
            Task {
                let report = await run()
                if let data = try? JSONSerialization.data(
                    withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                {
                    try? data.write(to: file, options: .atomic)
                }
                NSApp.terminate(nil)
            }
            return true
        }

        @concurrent private nonisolated static func run() async -> [String: String] {
            let backend = EventKitBackend()
            if backend.authorizationStatus() != .fullAccess { _ = try? await backend.requestFullAccess() }
            guard backend.authorizationStatus() == .fullAccess else { return ["refused": "noFullAccess"] }
            return backend.writeProbe()
        }
    }
#endif
