// Fake LaunchServices types used by latency.py selftest. All PIDs are inert.
import Foundation

@MainActor
final class NSWorkspace {
    final class OpenConfiguration {
        var arguments: [String] = []
        var createsNewApplicationInstance = false
        var activates = true
        var addsToRecentItems = true
        var promptsUserIfNeeded = true
    }

    static let shared = NSWorkspace()
    let testCase = ProcessInfo.processInfo.environment["LATENCY_TEST_CASE"]!
    private let trace = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LATENCY_TEST_TRACE"]!)
    var application: NSRunningApplication?
    var lookups = 0
    var transcript: URL?
    var marker: URL?

    var runningApplications: [NSRunningApplication] {
        switch testCase {
        case "preexisting":
            [
                NSRunningApplication(
                    processIdentifier: 42, executable: ProcessInfo.processInfo.environment["LATENCY_TEST_EXECUTABLE"]!)
            ]
        case "old-pid":
            [NSRunningApplication(processIdentifier: 42, executable: "/another/Halo")]
        default:
            []
        }
    }

    func openApplication(at url: URL, configuration: OpenConfiguration) async throws -> NSRunningApplication {
        precondition(configuration.createsNewApplicationInstance)
        precondition(!configuration.activates && !configuration.addsToRecentItems && !configuration.promptsUserIfNeeded)
        let arguments = configuration.arguments
        func argument(_ flag: String) -> String? {
            arguments.firstIndex(of: flag).map { arguments[$0 + 1] }
        }
        transcript = URL(fileURLWithPath: argument("-HaloTranscribeFile")! + ".txt")
        marker = argument("-HaloTranscribeInsertRefusal").map { URL(fileURLWithPath: $0) }
        precondition((marker != nil) == (testCase != "diagnostic"))
        let executable =
            testCase == "wrong-executable" ? "/another/Halo" : url.appending(path: "Contents/MacOS/Halo").path
        let date = testCase == "stale-date" ? Date.distantPast : Date()
        let app = NSRunningApplication(processIdentifier: 42, executable: executable, launchDate: date)
        application = app

        if let marker {
            switch testCase {
            case "refused":
                try Data("refused".utf8).write(to: marker)
            case "missing":
                try FileManager.default.removeItem(at: marker)
            case "replaced", "completed":
                let replacement = marker.deletingLastPathComponent().appending(path: "replacement")
                try Data("foreign".utf8).write(to: replacement)
                try FileManager.default.removeItem(at: marker)
                try FileManager.default.moveItem(at: replacement, to: marker)
            case "directory":
                let directory = marker.deletingLastPathComponent()
                try FileManager.default.moveItem(at: directory, to: directory.appendingPathExtension("saved"))
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            case "linked":
                try FileManager.default.linkItem(
                    at: marker, to: trace.deletingLastPathComponent().appending(path: "link"))
            default:
                break
            }
        }

        if ["pending", "diagnostic", "completed", "force", "stubborn", "reused-before-stop", "lost-marker-at-stop"]
            .contains(testCase)
        {
            try Data("synthetic".utf8).write(to: transcript!)
        }
        if testCase == "replaced-launcher-directory" {
            let directory = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
            try FileManager.default.moveItem(at: directory, to: directory.appendingPathExtension("saved"))
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            for name in ["launch", "lease", "pid"] {
                try Data("foreign".utf8).write(to: directory.appending(path: name))
            }
        }
        record("launch")
        if testCase == "interrupt-opening" { try await Task.sleep(for: .milliseconds(300)) }
        return app
    }

    func record(_ event: String) {
        let text = (try? String(contentsOf: trace, encoding: .utf8)) ?? ""
        try! Data((text + event + "\n").utf8).write(to: trace, options: .atomic)
    }
}

@MainActor
final class NSRunningApplication {
    let processIdentifier: pid_t
    let executableURL: URL?
    let launchDate: Date?
    var isTerminated = false

    init(processIdentifier: pid_t, executable: String, launchDate: Date = .now) {
        self.processIdentifier = processIdentifier
        executableURL = URL(fileURLWithPath: executable)
        self.launchDate = launchDate
    }

    convenience init?(processIdentifier: pid_t) {
        let workspace = NSWorkspace.shared
        guard let original = workspace.application, original.processIdentifier == processIdentifier else { return nil }
        workspace.lookups += 1
        let reuse = ["reused", "reused-before-stop"].contains(workspace.testCase) && workspace.lookups >= 2
        self.init(
            processIdentifier: processIdentifier, executable: original.executableURL!.path,
            launchDate: reuse ? .now : original.launchDate!)
        if workspace.testCase == "exited" && workspace.lookups >= 2 {
            original.isTerminated = true
        }
        isTerminated = original.isTerminated
    }

    func isEqual(_ other: NSRunningApplication) -> Bool {
        processIdentifier == other.processIdentifier && executableURL == other.executableURL
            && launchDate == other.launchDate
    }

    func terminate() {
        let workspace = NSWorkspace.shared
        workspace.record("terminate")
        if workspace.testCase == "lost-marker-at-stop", let marker = workspace.marker {
            try! FileManager.default.removeItem(at: marker)
        }
        isTerminated = !["force", "stubborn"].contains(workspace.testCase)
    }

    func forceTerminate() {
        let workspace = NSWorkspace.shared
        workspace.record("force")
        isTerminated = workspace.testCase != "stubborn"
    }
}
