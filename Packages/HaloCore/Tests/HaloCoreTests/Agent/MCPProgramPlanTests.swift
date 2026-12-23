import Foundation
import HaloCore
import Testing

/// How a program on this Mac is started and read (add-agent-tools D13, slice 7).
@Suite struct MCPProgramPlanTests {
    private static let inherited = [
        "PATH": "/usr/bin:/bin", "HOME": "/Users/cameron", "TMPDIR": "/tmp/x", "LANG": "en_US.UTF-8",
        "HALO_SECRET": "never", "XPC_SERVICE_NAME": "io.github.camkeith.halo",
    ]

    @Test func onlyFourVariablesOfTheMacsOwnAreHandedOn() {
        let environment = MCPProgramPlan.environment(owner: [:], inherited: Self.inherited, folder: nil)
        #expect(Set(environment.keys) == ["PATH", "HOME", "TMPDIR", "LANG"])
        #expect(environment["HOME"] == "/Users/cameron")
    }

    @Test func homebrewAndTheProgramsOwnFolderJoinThePath() {
        let environment = MCPProgramPlan.environment(
            owner: [:], inherited: Self.inherited, folder: "/Users/cameron/tools")
        let path = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        #expect(path.prefix(2) == ["/usr/bin", "/bin"])
        #expect(path.contains("/opt/homebrew/bin") && path.contains("/usr/local/bin"))
        #expect(path.last == "/Users/cameron/tools")
        // Nothing is added twice.
        #expect(Set(path).count == path.count)
    }

    @Test func theOwnersOwnVariablesComeLast() {
        let environment = MCPProgramPlan.environment(
            owner: ["TOKEN": "abc", "PATH": "/only/this"], inherited: Self.inherited, folder: nil)
        #expect(environment["TOKEN"] == "abc")
        #expect(environment["PATH"] == "/only/this")
    }

    @Test func aVariableNameThatCouldBreakTheEnvironmentIsDropped() {
        let environment = MCPProgramPlan.environment(
            owner: ["A=B": "x", "ok": "1", "with space": "x", "": "x"], inherited: Self.inherited, folder: nil)
        #expect(environment["ok"] == "1")
        #expect(Set(environment.keys) == ["PATH", "HOME", "TMPDIR", "LANG", "ok"])
        #expect(!MCPProgramPlan.isUsableName("A=B") && !MCPProgramPlan.isUsableName(""))
    }

    /// Runs a shell command under the profile, as Halo runs a program. Nil is a command that worked.
    private static func failure(of command: String, profile: String) throws -> String? {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/sandbox-exec")
        process.arguments = ["-p", profile, "/bin/sh", "-c", command]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        let text = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return process.terminationStatus == 0 ? nil : text
    }

    /// The real sandbox over a made-up home: the closed folders stay closed, also by way of a link or a moved parent,
    /// and everything else is open.
    @Test func theSandboxClosesHalosLibraryTheKeychainsAndTheSSHKeys() throws {
        let files = FileManager.default
        let made = files.temporaryDirectory.appending(path: "halo-mcp-\(UUID().uuidString)")
        defer { try? files.removeItem(at: made) }
        let store = "/Library/Application Support/io.example.halo/HaloData.noindex"
        for folder in [store, "/Library/Keychains", "/.ssh", "/Documents"] {
            try files.createDirectory(atPath: made.path + folder, withIntermediateDirectories: true)
            try Data("words".utf8).write(to: URL(filePath: made.path + folder + "/file"))
        }
        // As the kernel sees it: /var is a link to /private/var.
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let home = String(cString: try #require(realpath(made.path, &buffer)))
        let closed = MCPProgramPlan.closedFolders(store: home + store, home: home)
        #expect(closed == [home + store, home + "/Library/Keychains", home + "/.ssh"])
        let profile = MCPProgramPlan.sandboxProfile(closed: closed)

        #expect(
            try Self.failure(of: "cat '\(home)/Documents/file' && echo x > '\(home)/Documents/new'", profile: profile)
                == nil)
        for folder in closed {
            #expect(try Self.failure(of: "cat '\(folder)/file'", profile: profile)?.contains("not permitted") == true)
            #expect(
                try Self.failure(of: "echo x > '\(folder)/new'", profile: profile)?.contains("not permitted") == true)
        }
        #expect(
            try Self.failure(of: "ln -s '\(home)/.ssh' '\(home)/a' && cat '\(home)/a/file'", profile: profile) != nil)
        #expect(
            try Self.failure(
                of: "mv '\(home)/Library' '\(home)/b' && cat '\(home)/b/Keychains/file'", profile: profile) != nil)
        #expect(files.fileExists(atPath: home + "/Library/Keychains/file"))
    }

    @Test func aPathWithAQuoteCannotEndItsStringInTheProfile() {
        #expect(MCPProgramPlan.quoted(#"/a"b"#) == #""/a\"b""#)
        #expect(MCPProgramPlan.quoted(#"/a\b"#) == #""/a\\b""#)
    }

    @Test func aMessageLongerThanOnePipeReadIsPutTogether() throws {
        var reader = MCPProgramPlan.LineReader()
        let long = String(repeating: "x", count: 200 * 1_024)
        let message = #"{"jsonrpc":"2.0","id":1,"result":{"text":"\#(long)"}}"#
        var lines: [Data] = []
        // A pipe hands over 64 KB at a time.
        var rest = Substring(message + "\n")
        while !rest.isEmpty {
            let piece = rest.prefix(64 * 1_024)
            rest = rest.dropFirst(piece.count)
            lines += try reader.read(Data(piece.utf8))
        }
        #expect(lines.count == 1)
        #expect(lines.first.map { String(decoding: $0, as: UTF8.self) } == message)
    }

    @Test func twoMessagesInOneReadAreTwoLinesAndABlankLineIsNeither() throws {
        var reader = MCPProgramPlan.LineReader()
        let lines = try reader.read(Data("{\"a\":1}\n\n{\"b\":2}\n".utf8))
        #expect(lines.map { String(decoding: $0, as: UTF8.self) } == [#"{"a":1}"#, #"{"b":2}"#])
    }

    @Test func aLineThatNeverEndsStopsAtTheLimit() {
        var reader = MCPProgramPlan.LineReader(limit: 1_024)
        #expect(throws: MCPFailure.tooLarge) {
            try reader.read(Data(String(repeating: "x", count: 2_048).utf8))
        }
    }

    @Test func theTimesAreTheOnesTheDesignNames() {
        #expect(MCPProgramPlan.startSeconds == 120)
        #expect(MCPProgramPlan.idleSeconds == 600)
        #expect(MCPProgramPlan.stopSeconds == 3)
    }
}
