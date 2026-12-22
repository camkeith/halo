import Foundation

/// Which connected tools one run offers the model (add-agent-tools D11). Real tool lists are far larger than a prompt
/// can hold, so a run offers at most `tokens` of them and at most `count`. Pure.
public enum MCPOffer {
    /// All connected tools of one run together.
    public static let tokens = 2_000
    public static let count = 12
    /// One tool this large is never offered: it would crowd out everything else.
    public static let largestTool = 1_000

    /// The sentence Settings shows for a tool Halo will not put in a prompt.
    public static let tooLargeText = "Too large for the model on this Mac."

    public static func isTooLarge(_ tool: MCPToolRecord) -> Bool { tool.tokens > largestTool }

    /// Why a tool is not offered, for Settings. Nil means it is offered when there is room.
    public static func withheld(_ tool: MCPToolRecord) -> String? {
        if tool.isAbsent { return "The server no longer has it." }
        if tool.choice == .off { return "Off." }
        if tool.changed { return "Changed. Check it again." }
        if isTooLarge(tool) { return tooLargeText }
        return nil
    }

    /// The tools to offer, best first. `message` is what the owner wrote, and `servers` maps a server id to its name.
    public static func choose(
        from tools: [MCPToolRecord], message: String, servers: [String: String]
    ) -> [MCPToolRecord] {
        let asked = words(message)
        let named = Set(
            servers.filter { _, name in
                let parts = words(name)
                return !parts.isEmpty && parts.allSatisfy { asked.contains($0) }
            }.keys)
        let ranked =
            tools
            .filter { withheld($0) == nil }
            .map { tool -> (tool: MCPToolRecord, score: Int, named: Bool) in
                (tool, shared(asked, words(tool.name + " " + tool.description)), named.contains(tool.serverID))
            }
            .sorted {
                if $0.named != $1.named { return $0.named }
                if $0.score != $1.score { return $0.score > $1.score }
                if $0.tool.serverID != $1.tool.serverID { return $0.tool.serverID < $1.tool.serverID }
                return $0.tool.name < $1.tool.name
            }
        var chosen: [MCPToolRecord] = []
        var names: Set<String> = []
        var room = tokens
        for entry in ranked {
            guard chosen.count < count else { break }
            // Two servers may name a tool the same. The model sees one name once, so the lower-ranked one waits.
            guard names.insert(entry.tool.name).inserted else { continue }
            let cost = entry.tool.tokens
            guard cost <= room else { continue }
            room -= cost
            chosen.append(entry.tool)
        }
        return chosen
    }

    /// The server a chosen tool belongs to, by the name the model used.
    public static func server(of name: String, in tools: [MCPToolRecord]) -> String? {
        tools.first { $0.name == name }?.serverID
    }

    private static func words(_ text: String) -> Set<String> {
        Set(
            text.lowercased()
                .split { !($0.isLetter || $0.isNumber) }
                .map(String.init)
                .filter { $0.count > 2 })
    }

    private static func shared(_ asked: Set<String>, _ offered: Set<String>) -> Int {
        asked.intersection(offered).count
    }
}
