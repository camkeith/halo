#if !HALO_APP_STORE
    import Darwin
    import Foundation
    import HaloCore
    import HaloModels
    import Synchronization
    import Testing

    @testable import Halo

    /// Programs on this Mac, with real processes made of small shell scripts (add-agent-tools D13, task 7.1).
    @MainActor @Suite(.timeLimit(.minutes(3)), .serialized) struct MCPProgramTests {
        /// Answers the handshake, a tool list and calls, one line for each line it reads.
        private static let server = """
            #!/bin/sh
            while IFS= read -r line; do
              id=$(printf '%s' "$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
              case "$line" in
                *'"initialize"'*) echo 'starting up'; echo "words for people" >&2
                  echo '{"jsonrpc":"2.0","id":"p1","method":"ping"}'
                  echo "{\\"jsonrpc\\":\\"2.0\\",\\"id\\":$id,\\"result\\":{\\"protocolVersion\\":\\"2024-11-05\\"}}" ;;
                *'"id":"p1"'*) echo "$line" >> "$OUT" ;;
                *'tools/call'*) \(call)
                  echo "{\\"jsonrpc\\":\\"2.0\\",\\"id\\":$id,\\"result\\":{\\"content\\":[{\\"type\\":\\"text\\",\\"text\\":\\"$text\\"}]}}" ;;
              esac
            done
            echo ended >> "$OUT"
            """
        private static let call = "text=$(eval \"$DO\")"

        private struct Folder {
            let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
                .appending(path: "halo-mcp-program-\(UUID().uuidString)")

            init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }

            func script(_ text: String) throws -> String {
                let file = url.appending(path: "program")
                try Data(text.utf8).write(to: file)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
                return file.path
            }

            /// What the script wrote to `$OUT`.
            var output: String { (try? String(contentsOf: url.appending(path: "out"), encoding: .utf8)) ?? "" }

            func remove() { try? FileManager.default.removeItem(at: url) }
        }

        /// The process ids that were started.
        private final class Started: Sendable {
            private let children = Mutex<[MCPChild]>([])
            func add(_ child: MCPChild) { children.withLock { $0.append(child) } }
            var pid: pid_t { children.withLock { $0.last?.processID } ?? 0 }
            var count: Int { children.withLock { $0.count } }
        }

        private struct Program {
            let folder: Folder
            let network: ModelEgressSettings
            let started = Started()
            let program: MCPProgram

            @MainActor init(
                _ script: String = MCPProgramTests.server, does command: String = "echo done",
                closed: [String] = ["/private/var/empty/halo"],
                startTime: Duration = .seconds(120), callTime: Duration = .seconds(60),
                disclaim: MCPChild.Disclaim? = MCPChild.disclaim
            ) throws {
                let folder = try Folder()
                self.folder = folder
                let path = try folder.script(script)
                let suite = "halo-mcp-program-\(UUID().uuidString)"
                network = ModelEgressSettings(defaults: UserDefaults(suiteName: suite) ?? .standard)
                let environment = MCPProgramPlan.environment(
                    owner: ["OUT": folder.url.path + "/out", "DO": command], inherited: ["HOME": folder.url.path],
                    folder: folder.url.path)
                program = MCPProgram(egress: network.policy, startTime: startTime, callTime: callTime) {
                    [started] events in
                    let child = try MCPChild(
                        program: path, arguments: ["one", "two words"], environment: environment,
                        profile: MCPProgramPlan.sandboxProfile(closed: closed), disclaim: disclaim, events: events)
                    started.add(child)
                    return child
                }
            }

            func connection() -> MCPConnection {
                MCPConnection(transport: program, accepted: MCPProtocol.programAccepted)
            }

            func close() async {
                await program.close(headers: [:])
                folder.remove()
            }
        }

        private static let none = try! MCPArguments("{}", schema: "{}")

        private static func isRunning(_ pid: pid_t) -> Bool { pid > 0 && kill(pid, 0) == 0 }

        private static func failure(_ connection: MCPConnection) async -> MCPCallError? {
            do {
                _ = try await connection.call(name: "t", arguments: none)
                return nil
            } catch {
                return error
            }
        }

        @Test func aProgramConnectsAnswersAndEndsWhenItsInputCloses() async throws {
            let one = try Program()
            let connection = one.connection()
            #expect(try await connection.connect() == "2024-11-05")
            #expect(try await connection.call(name: "t", arguments: Self.none).text == "done")
            // It started once, and the words it printed for people did not disturb anything.
            #expect(one.started.count == 1)
            // Its ping was answered.
            try await mcpWait { one.folder.output.contains(#"{"jsonrpc":"2.0","id":"p1","result":{}}"#) }
            await connection.close()
            #expect(one.folder.output.hasSuffix("ended\n"))
            #expect(!Self.isRunning(one.started.pid))
            await one.close()
        }

        @Test func aLongAnswerArrivesWhole() async throws {
            let one = try Program(does: "head -c 200000 /dev/zero | tr '\\0' x")
            #expect(try await one.connection().call(name: "t", arguments: Self.none).text.count == 200_000)
            await one.close()
        }

        @Test func anAnswerWithoutAnEndStopsTheProgram() async throws {
            let one = try Program(does: "head -c 3000000 /dev/zero | tr '\\0' x")
            #expect(await Self.failure(one.connection()) == MCPCallError(.tooLarge, reach: .unknown))
            try await mcpWait { !Self.isRunning(one.started.pid) }
            await one.close()
        }

        /// The first start may download packages, so it has more time than a call.
        @Test func theStartAndTheCallHaveTheirOwnLimits() async throws {
            #expect(MCPProtocol.startSeconds == 120 && MCPProtocol.callSeconds == 60)
            let slow = Self.server.replacingOccurrences(of: "#!/bin/sh\n", with: "#!/bin/sh\nsleep 1\n")
            let one = try Program(slow, does: "sleep 5", callTime: .milliseconds(300))
            let connection = one.connection()
            try await connection.connect()
            #expect(await Self.failure(connection) == MCPCallError(.timedOut, reach: .unknown))
            #expect(Self.isRunning(one.started.pid))
            await one.close()

            let late = try Program(slow, startTime: .milliseconds(200))
            #expect(await Self.failure(late.connection()) == MCPCallError(.timedOut, reach: .notSent))
            await late.close()
        }

        @Test func aProgramThatIgnoresItsEndIsKilledWithWhatItStarted() async throws {
            let script =
                "#!/bin/sh\ntrap '' TERM\n(trap '' TERM; sleep 60) & echo $! > \"$OUT\"\nwhile :; do sleep 1; done\n"
            let one = try Program(script, startTime: .milliseconds(500))
            _ = try? await one.connection().connect()
            let pid = one.started.pid
            let child = try #require(pid_t(one.folder.output.trimmingCharacters(in: .whitespacesAndNewlines)))
            #expect(Self.isRunning(pid) && Self.isRunning(child))
            await one.close()
            try await mcpWait { !Self.isRunning(pid) && !Self.isRunning(child) }
        }

        @Test func quitLeavesNoProgram() async throws {
            let script = "#!/bin/sh\ntrap '' TERM\nwhile :; do sleep 1; done\n"
            let one = try Program(script, startTime: .milliseconds(200))
            _ = try? await one.connection().connect()
            let pid = one.started.pid
            #expect(Self.isRunning(pid))
            one.program.closeNow()
            try await mcpWait { !Self.isRunning(pid) }
            one.folder.remove()
        }

        /// Remove gives a program some seconds to end. Quit during that time does not.
        @Test func quitWhileAProgramIsStoppingLeavesNoneEither() async throws {
            let script = "#!/bin/sh\ntrap '' TERM\nwhile :; do sleep 1; done\n"
            let one = try Program(script, startTime: .milliseconds(200))
            _ = try? await one.connection().connect()
            let pid = one.started.pid
            let program = one.program
            let stopping = Task { await program.close(headers: [:]) }
            try await mcpWait { program.isOver }
            #expect(Self.isRunning(pid))
            program.closeNow()
            // Far less than the six seconds that closing alone takes.
            try await mcpWait { !Self.isRunning(pid) }
            await stopping.value
            one.folder.remove()
        }

        @Test func aProgramThatEndsDuringACallIsUnknownAndOneThatNeverSpokeDidNotStart() async throws {
            let one = try Program(does: "kill -9 $$")
            #expect(await Self.failure(one.connection()) == MCPCallError(.dropped, reach: .unknown))
            await one.close()
            let other = try Program("#!/bin/sh\nexit 3\n")
            #expect(await Self.failure(other.connection()) == MCPCallError(.notStarted, reach: .notSent))
            await other.close()
        }

        @Test func offlineKeepsAProgramFromStartingAndEndsACall() async throws {
            let one = try Program()
            one.network.setOffline(true)
            #expect(await Self.failure(one.connection()) == MCPCallError(.offline, reach: .notSent))
            #expect(one.started.count == 0)
            await one.close()

            let other = try Program(does: "echo called >> \"$OUT\"; sleep 60")
            let connection = other.connection()
            let running = Task { await Self.failure(connection) }
            try await mcpWait { other.folder.output.contains("called") }
            other.network.setOffline(true)
            #expect(await running.value == MCPCallError(.cancelled, reach: .unknown))
            await other.close()
        }

        // MARK: What a program may do

        /// Without the function that takes Halo's permissions away, nothing starts.
        @Test func aMissingSafeguardStartsNothing() async throws {
            let one = try Program(disclaim: nil)
            #expect(await Self.failure(one.connection()) == MCPCallError(.notStarted, reach: .notSent))
            #expect(one.started.count == 0)
            await one.close()
        }

        /// macOS asks who is responsible for a process before it grants it anything. For a program that must be the program
        /// itself, and never Halo, also for what the program starts. A person still checks the microphone (task 7.3).
        @Test func macOSHoldsTheProgramAndNotHaloResponsible() async throws {
            typealias Responsible = @convention(c) (pid_t) -> pid_t
            let symbol = try #require(
                dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid"))
            let responsible = unsafeBitCast(symbol, to: Responsible.self)
            let one = try Program(does: "sleep 20 >/dev/null 2>&1 & echo $!")
            let text = try await one.connection().call(name: "t", arguments: Self.none).text
            let pid = one.started.pid
            let child = try #require(pid_t(text))
            #expect(responsible(pid) == pid)
            // Only a program that was started without Halo's permissions answers for its own child: a plain child inherits
            // whoever answers for Halo.
            #expect(responsible(child) == pid && child != pid)
            await one.close()
        }

        @Test func theClosedFolderStaysClosedAndTheEnvironmentHoldsNothingOfHalos() async throws {
            let secret = try Folder()
            defer { secret.remove() }
            try Data("library".utf8).write(to: secret.url.appending(path: "file"))
            let one = try Program(
                does:
                    "{ cat '\(secret.url.path)/file' 2>&1 | grep -c library; env | cut -d= -f1; pwd; } | tr '\\n' ' '",
                closed: [ConnectedTools.resolved(secret.url.path)])
            let text = try await one.connection().call(name: "t", arguments: Self.none).text
            #expect(text.hasPrefix("0"))
            for name in ["PATH", "HOME", "OUT", "DO"] { #expect(text.contains(name)) }
            for name in ["__XCODE", "XPC_", "DYLD_", "XCTest", "SSH_"] { #expect(!text.contains(name)) }
            #expect(text.contains(one.folder.url.path))
            await one.close()
        }

        /// The sandbox knows a folder only by the path the kernel has for it.
        @Test func aLinkedFolderIsClosedUnderItsRealPath() throws {
            let folder = try Folder()
            defer { folder.remove() }
            let link = folder.url.appending(path: "link").path
            try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "/usr/bin")
            #expect(ConnectedTools.resolved(link + "/") == "/usr/bin")
            // One that is not there yet: a program must not be able to make it.
            #expect(ConnectedTools.resolved(link + "/new/one") == "/usr/bin/new/one")
            #expect(ConnectedTools.resolved("/var/tmp") == "/private/var/tmp")
            #expect(ConnectedTools.resolved("/") == "/")
        }
    }
#endif
