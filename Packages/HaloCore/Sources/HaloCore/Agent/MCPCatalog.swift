import Foundation

/// Reads what a server answered: the handshake, its tool list and the result of one call (add-agent-tools D11, D12).
/// Pure, so the tests read recorded bytes.
public enum MCPCatalog {
    /// A tool name Halo will offer. It may not shadow one of Halo's own, and it holds only the characters the
    /// specification allows, so no name can carry a control mark into the prompt.
    public static func isUsableName(_ name: String) -> Bool {
        guard (1...128).contains(name.count), AgentToolName(rawValue: name) == nil else { return false }
        return name.allSatisfy { character in
            character.isASCII && (character.isLetter || character.isNumber || "_-.".contains(character))
        }
    }

    /// The version in an `initialize` result, when Halo accepts it.
    public static func version(
        initialize json: String, accepted: [String] = MCPProtocol.accepted
    ) throws(MCPFailure) -> String {
        guard let object = object(json) else { throw MCPFailure.malformed }
        guard let version = object["protocolVersion"] as? String else { throw MCPFailure.malformed }
        guard accepted.contains(version) else { throw MCPFailure.unknownVersion }
        return version
    }

    public struct Page: Equatable, Sendable {
        public var tools: [MCPToolRecord]
        public var cursor: String?
        /// Tools the server sent that Halo will not offer: a name it cannot use, or no object schema.
        public var skipped: Int

        public init(tools: [MCPToolRecord], cursor: String? = nil, skipped: Int = 0) {
            self.tools = tools
            self.cursor = cursor
            self.skipped = skipped
        }
    }

    /// One page of `tools/list`. `icons`, `outputSchema`, `annotations` and `_meta` are dropped here and never stored.
    public static func page(tools json: String, serverID: String) throws(MCPFailure) -> Page {
        guard let object = object(json), let list = object["tools"] as? [Any] else { throw MCPFailure.malformed }
        var tools: [MCPToolRecord] = []
        var skipped = 0
        for any in list {
            guard let tool = any as? [String: Any], let name = tool["name"] as? String,
                isUsableName(name),
                let schema = tool["inputSchema"] as? [String: Any],
                (schema["type"] as? String) == "object",
                let schemaData = try? JSONSerialization.data(withJSONObject: schema, options: [.sortedKeys])
            else {
                skipped += 1
                continue
            }
            let description = (tool["description"] as? String) ?? ""
            let schemaText = String(decoding: schemaData, as: UTF8.self)
            tools.append(
                MCPToolRecord(
                    serverID: serverID, name: name, description: description, schema: schemaText,
                    digest: MCPDigest.of(name: name, description: description, schema: schemaText)))
        }
        let cursor = object["nextCursor"] as? String
        return Page(tools: tools, cursor: cursor?.isEmpty == true ? nil : cursor, skipped: skipped)
    }

    /// How many tools that a server no longer has are remembered, when the owner never chose anything for them.
    public static let rememberedAbsent = MCPProtocol.tools

    /// The list to store after a server sent its tools again. A tool the owner has seen keeps its choice. One whose
    /// words or inputs differ from those the owner saw is marked, and stays marked until the owner turns it on again,
    /// also when the server changes it back (D11).
    ///
    /// A tool the server no longer has is kept as absent, without its words. Otherwise a server could drop a tool that
    /// is off and list it again as a new one, which is on. Only the oldest absent ones that hold no choice and no mark
    /// are forgotten.
    /// - Parameter stored: every row, the absent ones too, oldest first.
    public static func merged(_ fetched: [MCPToolRecord], over stored: [MCPToolRecord]) -> [MCPToolRecord] {
        let known = Dictionary(stored.map { ($0.name, $0) }) { first, _ in first }
        let present = fetched.map { tool in
            guard let old = known[tool.name] else { return tool }
            var tool = tool
            tool.choice = old.choice
            tool.changed = old.changed || old.digest != tool.digest
            return tool
        }
        let names = Set(fetched.map(\.name))
        var absent = stored.filter { !names.contains($0.name) }.map { tool in
            var tool = tool
            tool.isAbsent = true
            tool.description = ""
            tool.schema = "{}"
            return tool
        }
        var spare = absent.count { $0.choice == .chat && !$0.changed } - rememberedAbsent
        absent.removeAll { tool in
            guard spare > 0, tool.choice == .chat, !tool.changed else { return false }
            spare -= 1
            return true
        }
        return present + absent
    }

    /// What one call gave back. Text only: an image, an audio clip or a link in a result is never loaded (D11).
    public struct CallResult: Equatable, Sendable {
        public var text: String
        /// The server said the tool failed. The words still go to the model, as the specification intends.
        public var isError: Bool
        /// Parts that were not text, so the owner's card can say that something was left out.
        public var leftOut: Int

        public init(text: String, isError: Bool = false, leftOut: Int = 0) {
            self.text = text
            self.isError = isError
            self.leftOut = leftOut
        }

        /// What the model reads: the text, cut to `tokens`, and a note for all that is missing.
        public func prompt(tokens: Int = AgentRun.pageTokens) -> String {
            var notes: [String] = []
            if leftOut > 0 { notes.append("(\(leftOut) parts that are not text were left out)") }
            let room = Int(Double(tokens) * AskPrompt.charactersPerToken)
            let whole = ([text] + notes).joined(separator: "\n")
            guard whole.utf8.count > room else { return whole }
            notes.append("(cut here, the result is longer)")
            let note = "\n" + notes.joined(separator: "\n")
            return MCPText.cut(text, bytes: room - note.utf8.count) + note
        }
    }

    public static func result(call json: String) throws(MCPFailure) -> CallResult {
        guard let object = object(json) else { throw MCPFailure.malformed }
        var parts: [String] = []
        var leftOut = 0
        for any in (object["content"] as? [Any]) ?? [] {
            guard let part = any as? [String: Any] else {
                leftOut += 1
                continue
            }
            if (part["type"] as? String) == "text", let text = part["text"] as? String {
                parts.append(text)
            } else {
                leftOut += 1
            }
        }
        // A server may answer with structured content alone. Its JSON is text to the model, never a second schema.
        if parts.isEmpty, let structured = object["structuredContent"] as? [String: Any],
            let data = try? JSONSerialization.data(withJSONObject: structured, options: [.sortedKeys])
        {
            parts.append(String(decoding: data, as: UTF8.self))
        }
        let isError = (object["isError"] as? Bool) ?? false
        // Many tools that only change something answer with no content at all, so an empty list is a result.
        guard object["content"] is [Any] || !parts.isEmpty || isError else { throw MCPFailure.malformed }
        return CallResult(text: parts.joined(separator: "\n"), isError: isError, leftOut: leftOut)
    }

    private static func object(_ json: String) -> [String: Any]? {
        guard let data = json.data(using: .utf8),
            let value = try? JSONSerialization.jsonObject(with: data, options: [])
        else { return nil }
        return value as? [String: Any]
    }
}
