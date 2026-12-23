import Foundation

/// One call to a connected tool as the library keeps it (record-ask-outcomes D1 to D3). It is written before the first
/// byte leaves, so a call that left the Mac never looks unsent, also after a crash.
public struct MCPCallRecord: Equatable, Sendable {
    public enum State: String, Equatable, Sendable {
        /// A card waits for the owner.
        case proposed
        /// It may have left. After a crash it stays like this, and that counts as unknown.
        case sending
        case sent, refused, unknown
        /// It was allowed and never left.
        case failed
        /// The card was closed and nothing left.
        case declined
    }

    /// Where the call goes, as the card shows it. The owner can remove or rename the server later.
    public struct Destination: Codable, Equatable, Sendable {
        public var name: String
        public var address: String
        public var kind: String

        public init(name: String, address: String, kind: MCPServerKind) {
            self.name = name
            self.address = address
            self.kind = kind.rawValue
        }
    }

    /// The step's id and the card's.
    public var id: String
    public var chatID: String
    public var replyID: String
    public var serverID: String
    public var tool: String
    public var destination: Destination
    /// Exactly what is sent, `MCPArguments.json`. Nil once nothing left, or once something the answer read is erased.
    public var arguments: String?
    public var state: State

    public init(
        id: String, chatID: String, replyID: String, serverID: String, tool: String, destination: Destination,
        arguments: String?, state: State
    ) {
        self.id = id
        self.chatID = chatID
        self.replyID = replyID
        self.serverID = serverID
        self.tool = tool
        self.destination = destination
        self.arguments = arguments
        self.state = state
    }
}

/// The library's side of a call, one function for each moment of it. `MCPHost` calls them in this order, and sends
/// nothing when `begin` throws.
public protocol MCPCallRecords: Sendable {
    /// A card appears. The record already holds the destination and the arguments.
    func propose(_ call: MCPCallRecord) async throws
    /// Allow, or a call that needs no card. When it returns, `sending` and the arguments are on the disk, also after
    /// the power fails. It throws when the answer or something it read is gone. The request is made from what it returns.
    func begin(_ call: MCPCallRecord) async throws -> MCPCallRecord
    /// What came of a call that began: `sent`, `refused`, `unknown` or `failed`. Only the first one counts.
    func end(id: String, _ state: MCPCallRecord.State) async throws
    /// The card was closed unsent. Clears the arguments, and changes nothing once the call has begun.
    func decline(id: String) async throws
    /// Whether the newest of the calls that left, of this tool, server and chat, is `unknown` or still `sending`.
    /// `declined` and `failed` ones do not count.
    func lastCallIsUnknown(chatID: String, serverID: String, tool: String) async throws -> Bool
}
