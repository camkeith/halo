import Darwin
import Foundation
import Synchronization

#if !LATENCY_LAUNCH_TEST
    import AppKit
#endif

private struct LaunchError: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}

private struct ScratchMarker {
    let directory: String
    let directoryID: String
    let marker: String
    let markerID: String

    func check() throws {
        var folder = stat()
        var file = stat()
        guard lstat(directory, &folder) == 0, lstat(marker, &file) == 0,
            folder.st_uid == getuid(), file.st_uid == getuid(),
            folder.st_mode & (S_IFMT | 0o7777) == S_IFDIR | 0o700,
            file.st_mode & (S_IFMT | 0o7777) == S_IFREG | 0o600,
            folderID(folder) == directoryID, folderID(file) == markerID, file.st_nlink == 1
        else { throw LaunchError("TextEdit scratch refusal marker unavailable") }
        guard file.st_size == 0 else { throw LaunchError("Halo refused the TextEdit scratch target") }
    }

    private func folderID(_ info: stat) -> String {
        "\(info.st_dev):\(info.st_ino)"
    }
}

private func leaseEnded() -> Bool {
    var lease = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
    return poll(&lease, 1, 0) != 0
}

@MainActor
private struct InstanceIdentity: Equatable {
    let pid: pid_t
    let executable: String
    let launched: Date

    init?(application: NSRunningApplication) {
        guard application.processIdentifier > 0,
            let executable = application.executableURL?.resolvingSymlinksInPath().path,
            let launched = application.launchDate
        else { return nil }
        self.pid = application.processIdentifier
        self.executable = executable
        self.launched = launched
    }

    func matchesLaunch(executable: String, started: Date, alreadyRunning: Set<pid_t>) -> Bool {
        self.executable == executable && launched >= started && !alreadyRunning.contains(pid)
    }
}

@MainActor
private struct OwnedLaunch {
    let identity: InstanceIdentity
    let application: NSRunningApplication

    /// The retained LaunchServices application is the authority. Never send a signal to a numeric PID.
    func isRunning() throws -> Bool {
        if application.isTerminated { return false }
        guard let current = NSRunningApplication(processIdentifier: identity.pid),
            current.isEqual(application), InstanceIdentity(application: current) == identity
        else {
            if application.isTerminated { return false }
            throw LaunchError("lost Halo launch identity")
        }
        return true
    }

    func stop() async throws {
        guard try isRunning() else { return }
        application.terminate()
        if try await waitForExit(seconds: 5) { return }
        guard try isRunning() else { return }
        application.forceTerminate()
        guard try await waitForExit(seconds: 5) else {
            throw LaunchError("owned Halo instance did not exit")
        }
    }

    private func waitForExit(seconds: Int) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while try isRunning() {
            if ContinuousClock.now >= deadline { return false }
            try await Task.sleep(for: .milliseconds(100))
        }
        return true
    }
}

@MainActor
private func waitForTranscript(
    _ transcript: String, marker: ScratchMarker?, isRunning: () throws -> Bool, cancelled: () -> Bool,
    deadline: ContinuousClock.Instant
) async throws {
    while true {
        if cancelled() { throw LaunchError("latency launch interrupted") }
        try marker?.check()
        guard ContinuousClock.now < deadline else { throw LaunchError("Halo timed out waiting for a transcript") }
        if FileManager.default.fileExists(atPath: transcript) { return }
        guard try isRunning() else { throw LaunchError("Halo exited before producing a transcript") }
        try await Task.sleep(for: .milliseconds(200))
    }
}

@MainActor
private func run(_ args: [String]) async throws {
    guard args.count >= 2 else { throw LaunchError("expected check or run followed by Halo.app") }
    let operation = args[0]
    let url = URL(fileURLWithPath: args[1]).resolvingSymlinksInPath()
    let executable = url.appending(path: "Contents/MacOS/Halo").resolvingSymlinksInPath().path
    let workspace = NSWorkspace.shared

    func checkRunning() throws -> [NSRunningApplication] {
        let running = workspace.runningApplications
        guard
            !running.contains(where: {
                $0.executableURL?.resolvingSymlinksInPath().path == executable
            })
        else { throw LaunchError("Halo from this build is running; quit it") }
        return running
    }
    if operation == "check" {
        _ = try checkRunning()
        return
    }
    guard operation == "run" else { throw LaunchError("expected check or run") }
    let arguments = Array(args.dropFirst(2))
    func argument(_ flag: String) -> String? {
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }
    guard let wav = argument("-HaloTranscribeFile") else { throw LaunchError("expected fixture WAV path") }
    var marker: ScratchMarker?
    if argument("-HaloTranscribeInsert") == "YES" {
        guard let path = argument("-HaloTranscribeInsertRefusal"),
            let directoryID = argument("-HaloTranscribeInsertDirectoryIdentity"),
            let markerID = argument("-HaloTranscribeInsertRefusalIdentity")
        else { throw LaunchError("expected TextEdit scratch refusal marker identity") }
        let directory = URL(fileURLWithPath: path).deletingLastPathComponent().path
        marker = ScratchMarker(directory: directory, directoryID: directoryID, marker: path, markerID: markerID)
    }
    try marker?.check()

    let interrupted = Mutex(false)
    let signalSources = [SIGHUP, SIGINT, SIGTERM].map { number in
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
        source.setEventHandler { interrupted.withLock { $0 = true } }
        source.resume()
        return source
    }
    defer {
        for source in signalSources { source.cancel() }
    }
    func cancelled() -> Bool { interrupted.withLock { $0 } || leaseEnded() }
    guard !cancelled() else { throw LaunchError("latency launch interrupted") }

    let configuration = NSWorkspace.OpenConfiguration()
    configuration.arguments = arguments
    configuration.createsNewApplicationInstance = true
    configuration.activates = false
    configuration.addsToRecentItems = false
    configuration.promptsUserIfNeeded = false

    let alreadyRunning = Set(try checkRunning().map(\.processIdentifier))
    let started = Date()
    let deadline = ContinuousClock.now + .seconds(1800)
    let application = try await workspace.openApplication(at: url, configuration: configuration)
    guard let identity = InstanceIdentity(application: application),
        identity.matchesLaunch(executable: executable, started: started, alreadyRunning: alreadyRunning)
    else { throw LaunchError("LaunchServices did not return a new Halo from this build") }

    let launch = OwnedLaunch(identity: identity, application: application)
    // Revalidate the launch before accepting a transcript or signaling the returned application.
    do {
        guard try launch.isRunning() else { throw LaunchError("Halo exited during launch") }
        try await waitForTranscript(
            wav + ".txt", marker: marker, isRunning: launch.isRunning, cancelled: cancelled, deadline: deadline)
    } catch let trialError {
        do {
            try await launch.stop()
        } catch let cleanupError {
            throw LaunchError("\(trialError) (\(cleanupError))")
        }
        throw trialError
    }
    try await launch.stop()
    guard !cancelled() else { throw LaunchError("latency launch interrupted") }
    try marker?.check()
    print(identity.pid)
}

do {
    try await run(Array(CommandLine.arguments.dropFirst()))
} catch {
    FileHandle.standardError.write(Data("error: \(error)\n".utf8))
    exit(1)
}
