#if !HALO_APP_STORE
    import Darwin
    import Foundation
    import HaloCore
    import Synchronization

    /// One running program: its process, its three pipes and its end (add-agent-tools D13). It is started in a process
    /// group of its own, without Halo's macOS permissions and inside a sandbox that closes Halo's library.
    nonisolated final class MCPChild: Sendable {
        /// Whether the process is gone and collected.
        private final class Ended: Sendable {
            private let state = Mutex(false)
            var value: Bool {
                get { state.withLock { $0 } }
                set { state.withLock { $0 = newValue } }
            }
        }

        enum Event: Sendable {
            /// One line of its output, without the line end.
            case line(Data)
            /// A line that is longer than Halo reads.
            case tooLong
            /// The process is gone.
            case ended
        }

        /// `responsibility_spawnattrs_setdisclaim`. macOS counts a child as part of its parent, so without this call the
        /// program would hold Halo's Microphone and Accessibility permission. It is private, so it is looked up.
        typealias Disclaim = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32

        static let disclaim: Disclaim? = dlsym(
            UnsafeMutableRawPointer(bitPattern: -2), "responsibility_spawnattrs_setdisclaim"
        ).map { unsafeBitCast($0, to: Disclaim.self) }

        let processID: pid_t
        private let input: Mutex<FileHandle?>
        /// Writing waits when the program does not read, so it has a queue of its own.
        private let writing = DispatchQueue(label: "halo.mcp.program.write")
        private let ended: Ended

        /// Starts `program`. Throws `MCPFailure.notStarted` when it cannot be started without Halo's permissions.
        init(
            program: String, arguments: [String], environment: [String: String], profile: String,
            disclaim: Disclaim? = MCPChild.disclaim, events: @escaping @Sendable (Event) -> Void
        ) throws(MCPFailure) {
            guard let disclaim else { throw .notStarted }
            var pipes: [[Int32]] = []
            func closeAll() { for descriptor in pipes.joined() { Darwin.close(descriptor) } }
            for _ in 0..<3 {
                var pair: [Int32] = [-1, -1]
                guard pipe(&pair) == 0 else {
                    closeAll()
                    throw .notStarted
                }
                // Another process that Halo starts must not hold this program's input open.
                for descriptor in pair { _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC) }
                pipes.append(pair)
            }

            var attributes: posix_spawnattr_t?
            posix_spawnattr_init(&attributes)
            defer { posix_spawnattr_destroy(&attributes) }
            var defaults = sigset_t()
            sigfillset(&defaults)
            var mask = sigset_t()
            sigemptyset(&mask)
            posix_spawnattr_setsigdefault(&attributes, &defaults)
            posix_spawnattr_setsigmask(&attributes, &mask)
            posix_spawnattr_setpgroup(&attributes, 0)
            let flags =
                POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT
            posix_spawnattr_setflags(&attributes, Int16(flags))

            var actions: posix_spawn_file_actions_t?
            posix_spawn_file_actions_init(&actions)
            defer { posix_spawn_file_actions_destroy(&actions) }
            posix_spawn_file_actions_adddup2(&actions, pipes[0][0], 0)
            posix_spawn_file_actions_adddup2(&actions, pipes[1][1], 1)
            posix_spawn_file_actions_adddup2(&actions, pipes[2][1], 2)
            // An app's own folder is "/", where no program can write.
            if let home = environment["HOME"] { posix_spawn_file_actions_addchdir(&actions, home) }

            let words = ["/usr/bin/sandbox-exec", "-p", profile, program] + arguments
            var argv: [UnsafeMutablePointer<CChar>?] = words.map { strdup($0) } + [nil]
            var envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0)=\($1)") } + [nil]
            defer { for pointer in argv + envp { free(pointer) } }

            var pid: pid_t = 0
            guard disclaim(&attributes, 1) == 0, posix_spawn(&pid, words[0], &actions, &attributes, &argv, &envp) == 0
            else {
                closeAll()
                throw .notStarted
            }
            for descriptor in [pipes[0][0], pipes[1][1], pipes[2][1]] { Darwin.close(descriptor) }
            // A program that has ended must not end Halo with SIGPIPE.
            _ = fcntl(pipes[0][1], F_SETNOSIGPIPE, 1)

            let ended = Ended()
            let reading = DispatchQueue(label: "halo.mcp.program.read")
            let process = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: reading)
            let output = Self.source(for: pipes[1][0], on: reading)
            let errors = Self.source(for: pipes[2][0], on: reading)
            let reader = Mutex(MCPProgramPlan.LineReader())
            output.setEventHandler {
                guard let bytes = Self.bytes(from: output) else { return }
                do {
                    for line in try reader.withLock({ try $0.read(bytes) }) { events(.line(line)) }
                } catch {
                    output.cancel()
                    events(.tooLong)
                }
            }
            // Its words for people. Nobody reads them, but a full pipe would stop the program.
            errors.setEventHandler { _ = Self.bytes(from: errors) }
            process.setEventHandler {
                // What it started may still run. Its group is reserved until the process is collected below.
                kill(-pid, SIGKILL)
                // Its last lines can still be in the pipe.
                while let bytes = Self.bytes(from: output), !bytes.isEmpty {
                    for line in (try? reader.withLock { try $0.read(bytes) }) ?? [] { events(.line(line)) }
                }
                var status: Int32 = 0
                waitpid(pid, &status, 0)
                for source in [output, errors] { source.cancel() }
                process.cancel()
                ended.value = true
                events(.ended)
            }
            processID = pid
            input = Mutex(FileHandle(fileDescriptor: pipes[0][1], closeOnDealloc: true))
            self.ended = ended
            // Each source keeps itself until it is cancelled, which the end of the process does.
            process.activate()
            output.activate()
            errors.activate()
        }

        /// Reading never waits, so one queue serves all three sources.
        private static func source(for descriptor: Int32, on queue: DispatchQueue) -> any DispatchSourceRead {
            _ = fcntl(descriptor, F_SETFL, O_NONBLOCK)
            let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
            source.setCancelHandler { Darwin.close(descriptor) }
            return source
        }

        /// What is there now. Nil when there is nothing or the other end is closed.
        private static func bytes(from source: any DispatchSourceRead) -> Data? {
            guard !source.isCancelled else { return nil }
            var buffer = [UInt8](repeating: 0, count: 64 * 1_024)
            let count = read(Int32(source.handle), &buffer, buffer.count)
            if count == 0 { source.cancel() }
            return count > 0 ? Data(buffer[..<count]) : nil
        }

        /// Sends one message. A program that has ended reads nothing, and its end is reported anyway.
        func write(_ message: Data) {
            let handle = input.withLock { $0 }
            writing.async { try? handle?.write(contentsOf: message + [UInt8(ascii: "\n")]) }
        }

        // MARK: The end

        /// Closes its input and gives it time to finish, then asks its group to stop, then ends the group.
        func stop(grace: Duration = .seconds(MCPProgramPlan.stopSeconds)) async {
            closeInput()
            for signal in [SIGTERM, SIGKILL] {
                if await hasEnded(within: grace) { return }
                kill(-processID, signal)
            }
            _ = await hasEnded(within: grace)
        }

        /// Quit: the group has `seconds` to end by itself, and no program is left after that.
        func stopNow(seconds: Double = 0.5) {
            closeInput()
            guard !ended.value else { return }
            kill(-processID, SIGTERM)
            let end = Date(timeIntervalSinceNow: seconds)
            while !ended.value, Date() < end { usleep(10_000) }
            if !ended.value { kill(-processID, SIGKILL) }
        }

        private func closeInput() {
            let handle = input.withLock { $0.take() }
            // Behind the last message, which may still be on its way.
            writing.async { try? handle?.close() }
        }

        /// Looks every 20 ms, and only while Halo stops the program. A cancelled caller goes on at once.
        private func hasEnded(within time: Duration) async -> Bool {
            let end = ContinuousClock.now + time
            while !ended.value, ContinuousClock.now < end {
                guard (try? await Task.sleep(for: .milliseconds(20))) != nil else { break }
            }
            return ended.value
        }
    }
#endif
