import Foundation

/// The log lines of connected tools (add-agent-tools D16). A server's name, address, token, the tool's name, its
/// arguments and its result are never logged, and neither are their lengths: counts, codes and milliseconds only.
public enum MCPLogLine {
    public static func connect(ok: Bool, milliseconds: Int) -> String {
        "mcp connect ok=\(ok ? 1 : 0) ms=\(max(0, milliseconds))"
    }

    /// `reason` is an `MCPFailure.code`, or nil when the call worked.
    public static func call(ok: Bool, milliseconds: Int, reason: String? = nil) -> String {
        "mcp call ok=\(ok ? 1 : 0) ms=\(max(0, milliseconds)) reason=\(reason ?? "none")"
    }

    /// How many tools one server offered and how many Halo will not offer.
    public static func tools(count: Int, withheld: Int) -> String {
        "mcp tools count=\(max(0, count)) withheld=\(max(0, withheld))"
    }

    /// Why a card ended without a send.
    public enum CardEnd: String, Sendable, CaseIterable {
        case declined, timedOut, stopped, offline
    }

    public static func card(_ end: CardEnd) -> String { "mcp card end=\(end.rawValue)" }

    /// How a call ended could not be written. Its row then counts as unknown.
    public static let recordFailed = "mcp record failed"

    /// A program's life. `code` is its exit status, or -1 when Halo killed it.
    public static func program(started: Bool, milliseconds: Int) -> String {
        "mcp program started=\(started ? 1 : 0) ms=\(max(0, milliseconds))"
    }

    public static func programEnded(code: Int32, killed: Bool) -> String {
        "mcp program ended code=\(code) killed=\(killed ? 1 : 0)"
    }

    public static func signIn(ok: Bool, reason: String? = nil) -> String {
        "mcp sign-in ok=\(ok ? 1 : 0) reason=\(reason ?? "none")"
    }
}
