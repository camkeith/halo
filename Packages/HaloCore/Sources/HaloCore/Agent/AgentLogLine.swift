import Foundation

/// The log lines of Ask's tools (add-agent-tools D16): names, counts, milliseconds and codes only. A connected tool's
/// name, server, address, arguments and result are never logged.
public enum AgentLogLine {
    /// Why a call did not run.
    public enum Refusal: String, Sendable, CaseIterable {
        case unreadable, unknownTool, invalidArguments, unknownItem, changesOff, erased, titleTaken, recovery
        case tooManyItems, tooManyCards, notFound, severalMatches, memoryOff, other
    }

    /// `tool` is nil for a connected tool.
    public static func step(tool: AgentToolName?, ok: Bool, milliseconds: Int) -> String {
        "agent step tool=\(tool?.rawValue ?? "connected") ok=\(ok ? 1 : 0) ms=\(max(0, milliseconds))"
    }

    public static func run(rounds: Int, steps: Int, cards: Int) -> String {
        "agent run rounds=\(rounds) steps=\(steps) cards=\(cards)"
    }

    public static func refused(_ reason: Refusal) -> String {
        "agent refused reason=\(reason.rawValue)"
    }
}
