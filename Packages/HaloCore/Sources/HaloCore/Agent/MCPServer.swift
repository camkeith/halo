import CryptoKit
import Foundation

/// A server the owner connected (add-agent-tools D11). These are settings, not library items: they are not journaled
/// and Reset Settings keeps them, as it keeps the Exa key.
public enum MCPServerKind: String, CaseIterable, Sendable {
    /// An address Halo calls over HTTPS.
    case http
    /// A program on this Mac (slice 7, direct edition only).
    case program
}

/// What the owner chose for one tool. A new tool starts at `chat`.
public enum MCPToolChoice: String, CaseIterable, Sendable {
    case off
    /// Ask every time.
    case every
    /// Ask once per chat.
    case chat
    /// Always allow. Outside text still brings the card back (D6).
    case always

    public var title: String {
        switch self {
        case .off: "Off"
        case .every: "Ask every time"
        case .chat: "Ask once per chat"
        case .always: "Always allow"
        }
    }
}

public struct MCPServerRecord: Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var kind: MCPServerKind
    /// An HTTPS address, or a program's absolute path.
    public var address: String
    /// A program's arguments, in order. Empty for an address.
    public var arguments: [String]
    public var createdAt: Date
    /// When the handshake last succeeded. Nil means it was never reached.
    public var connectedAt: Date?

    public init(
        id: String, name: String, kind: MCPServerKind, address: String, arguments: [String] = [],
        createdAt: Date, connectedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.address = address
        self.arguments = arguments
        self.createdAt = createdAt
        self.connectedAt = connectedAt
    }
}

/// One tool of one server, as the owner last saw it. `changed` means the server sent something else since, so it is
/// not offered until the owner looks at it again.
public struct MCPToolRecord: Equatable, Sendable {
    public var serverID: String
    public var name: String
    public var description: String
    /// The `inputSchema` text. `icons`, `outputSchema`, `annotations` and `_meta` are never kept.
    public var schema: String
    /// SHA-256 of name, description and schema together.
    public var digest: String
    public var choice: MCPToolChoice
    public var changed: Bool
    /// The server no longer lists it. It is remembered for its choice and its mark, and never shown, offered or called.
    public var isAbsent: Bool

    public init(
        serverID: String, name: String, description: String, schema: String, digest: String,
        choice: MCPToolChoice = .chat, changed: Bool = false, isAbsent: Bool = false
    ) {
        self.serverID = serverID
        self.name = name
        self.description = description
        self.schema = schema
        self.digest = digest
        self.choice = choice
        self.changed = changed
        self.isAbsent = isAbsent
    }

    /// What the prompt costs.
    public var tokens: Int { MCPText.tokens(name + description + schema) }

    /// What the model is told about the tool.
    public var offered: LLMTool { LLMTool(name: name, description: description, parameters: schema) }
}

/// The SHA-256 that catches a server changing a tool under the owner (D11).
public enum MCPDigest {
    public static func of(name: String, description: String, schema: String) -> String {
        // The lengths keep one field's end from looking like the next field's start.
        let parts = [name, description, schema]
        var text = ""
        for part in parts { text += "\(part.utf8.count):\(part)" }
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public static func of(_ tool: MCPToolRecord) -> String {
        of(name: tool.name, description: tool.description, schema: tool.schema)
    }
}

/// Where a server may be reached. HTTPS only, no user name or password, and a redirect is refused by the transport, so
/// a token never reaches another host (D12).
public enum MCPAddress {
    /// The address as Halo will call it, or nil when it may not be called.
    public static func valid(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed, encodingInvalidCharacters: false),
            let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
            parts.scheme?.lowercased() == "https", parts.host?.isEmpty == false,
            parts.user == nil, parts.password == nil, parts.fragment == nil
        else { return nil }
        return url
    }

    /// Scheme, host and port, lower-cased: what a token may be sent to. Nil when the address may not be called.
    public static func origin(_ text: String) -> String? {
        guard let url = valid(text), let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
            let host = parts.host?.lowercased()
        else { return nil }
        return parts.port.flatMap { $0 == 443 ? nil : "https://\(host):\($0)" } ?? "https://\(host)"
    }

    /// Whether two addresses are the same origin, so a sign-in token stays with its own server.
    public static func sameOrigin(_ one: String, _ other: String) -> Bool {
        guard let first = origin(one), let second = origin(other) else { return false }
        return first == second
    }
}
