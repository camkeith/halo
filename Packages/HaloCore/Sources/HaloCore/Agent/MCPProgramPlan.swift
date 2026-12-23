import Foundation

/// How a program on this Mac is started and read (add-agent-tools D13, slice 7). Pure: it starts nothing. The spawn,
/// the pipes and `responsibility_spawnattrs_setdisclaim` are in `App/MCP/MCPProgram.swift`.
public enum MCPProgramPlan {
    /// Connecting waits this long, because the first start may fetch the program's packages (15 to 43 s measured).
    public static let startSeconds = MCPProtocol.startSeconds
    /// It stops after this long without a call.
    public static let idleSeconds = 10.0 * 60
    /// After the input is closed, and again after SIGTERM.
    public static let stopSeconds = 3.0
    /// One message from a program. A pipe hands over 64 KB at a time, so a longer line arrives in pieces.
    public static let lineBytes = MCPProtocol.answerBytes

    /// A Finder app has a short PATH, so a program started from one cannot find `node` under a version manager. These
    /// come after the app's own PATH.
    public static let extraPath = ["/opt/homebrew/bin", "/usr/local/bin"]

    /// The whole environment the program gets: four variables of the Mac's, plus the owner's own. Nothing of Halo's.
    /// - Parameters:
    ///   - owner: the variables the owner typed, secret values already read from the keychain.
    ///   - inherited: the app's own environment, for `HOME`, `TMPDIR`, `LANG` and `PATH`.
    ///   - folder: the program's own folder, added to `PATH`.
    public static func environment(
        owner: [String: String], inherited: [String: String], folder: String?
    ) -> [String: String] {
        var environment: [String: String] = [:]
        for name in ["HOME", "TMPDIR", "LANG"] {
            if let value = inherited[name] { environment[name] = value }
        }
        var path = (inherited["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
        for extra in extraPath + [folder].compactMap({ $0 }) where !path.contains(extra) {
            path.append(extra)
        }
        environment["PATH"] = path.joined(separator: ":")
        // The owner's own variables come last, so they can replace even PATH if that is what they chose.
        for (name, value) in owner where isUsableName(name) { environment[name] = value }
        return environment
    }

    /// A variable name a program may be given. It holds no `=` and no control character.
    public static func isUsableName(_ name: String) -> Bool {
        !name.isEmpty && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
    }

    /// `sandbox-exec` denies Halo's own folder, the keychains and the SSH keys, and allows the rest. Halo does not
    /// claim more than that: the program still runs with the owner's rights and can reach the internet. Paths are as
    /// the kernel sees them, without links in them. The folders above a denied one cannot be renamed or removed,
    /// because a rule names a path and a moved folder has another one.
    /// - Parameter closed: the folders the program may not open. A rule without a folder closes everything, so an empty
    ///   list starts no program.
    public static func sandboxProfile(closed: [String]) -> String {
        let folders = closed.map { "    (subpath \(quoted($0)))" }
        let above = Set(
            closed.flatMap { path in
                sequence(first: (path as NSString).deletingLastPathComponent) {
                    ($0 as NSString).deletingLastPathComponent
                }
                .prefix { $0 != "/" && !$0.isEmpty }
            }
        ).sorted().map { "    (literal \(quoted($0)))" }
        return
            (["(version 1)", "(allow default)", "(deny file-read* file-write*"] + folders + [")"]
            + ["(deny file-write-unlink file-write-create"] + above + [")"]).joined(separator: "\n")
    }

    /// The folders closed to every program: Halo's library, the keychains and the SSH keys.
    public static func closedFolders(store: String, home: String) -> [String] {
        [store, home + "/Library/Keychains", home + "/.ssh"]
    }

    /// A path inside a sandbox profile, as its own string literal.
    public static func quoted(_ path: String) -> String {
        "\"" + path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Reads newline-delimited JSON from a program's output. One message may arrive in many pieces, and a line past
    /// `lineBytes` ends the program rather than filling memory.
    public struct LineReader: Sendable {
        private var line = Data()
        private let limit: Int

        public init(limit: Int = MCPProgramPlan.lineBytes) {
            self.limit = limit
        }

        public mutating func read(_ bytes: Data) throws(MCPFailure) -> [Data] {
            var lines: [Data] = []
            var rest = bytes[...]
            while let end = rest.firstIndex(of: UInt8(ascii: "\n")) {
                line += rest[..<end]
                rest = rest[(end + 1)...]
                guard line.count <= limit else { throw .tooLarge }
                // A program may write a blank line between messages.
                if !line.isEmpty { lines.append(line) }
                line = Data()
            }
            line += rest
            guard line.count <= limit else { throw .tooLarge }
            return lines
        }
    }
}
