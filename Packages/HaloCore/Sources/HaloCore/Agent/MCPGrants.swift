import Foundation

/// Who may send what, and when the owner is asked first (add-agent-tools D11). Permission is for one tool of one
/// server in one open chat. It is held in memory only, and it ends with Quit, Offline, a changed tool or a removed
/// server. Pure: it sends nothing and stores nothing.
public struct MCPGrants: Equatable, Sendable {
    /// One tool of one server, as the owner last saw it. The digest is part of the key, so a changed tool is a new
    /// tool and an old permission does not carry over.
    public struct Key: Hashable, Sendable {
        public var chatID: String
        public var serverID: String
        public var tool: String
        public var digest: String

        public init(chatID: String, serverID: String, tool: String, digest: String) {
            self.chatID = chatID
            self.serverID = serverID
            self.tool = tool
            self.digest = digest
        }
    }

    /// What happens when the model calls a connected tool.
    public enum Need: Equatable, Sendable {
        /// Send it now, and show the card afterwards with what was sent.
        case send
        /// Wait for the owner. The card offers these buttons.
        case ask([MCPSendCard.Action])
        /// Nothing is sent, and the model is told why in one sentence.
        case refuse(String)
    }

    /// How long a card waits before the call counts as not allowed.
    public static let waitSeconds = 5.0 * 60

    private var allowed: Set<Key> = []

    public init() {}

    /// What a call needs. `hasReadOutsideText` is the run's mark (D6): once it is set, every call shows the card,
    /// whatever the owner chose, because a sentence in a transcript must not be able to send the library away. The same
    /// holds after a call whose outcome nobody knows (`lastCallUnknown`): sending again could do a thing twice.
    public func need(
        for tool: MCPToolRecord, chatID: String, hasReadOutsideText: Bool, lastCallUnknown: Bool = false
    ) -> Need {
        let asksAgain = hasReadOutsideText || lastCallUnknown
        if tool.isAbsent { return .refuse("the server no longer has that tool.") }
        if tool.changed { return .refuse("that tool changed, so it is off until the owner checks it in Settings.") }
        switch tool.choice {
        case .off:
            return .refuse("the owner turned that tool off.")
        case .every:
            return .ask([.allowOnce, .dontAllow])
        case .chat:
            if asksAgain { return .ask([.allowOnce, .dontAllow]) }
            return allowed.contains(key(tool, chatID: chatID))
                ? .send : .ask([.allowInThisChat, .allowOnce, .dontAllow])
        case .always:
            return asksAgain ? .ask([.allowOnce, .dontAllow]) : .send
        }
    }

    /// Records Allow in This Chat. Allow Once records nothing, so the next call asks again.
    public mutating func allowInChat(_ tool: MCPToolRecord, chatID: String) {
        allowed.insert(key(tool, chatID: chatID))
    }

    public func allowsInChat(_ tool: MCPToolRecord, chatID: String) -> Bool {
        allowed.contains(key(tool, chatID: chatID))
    }

    /// A retried or branched chat starts without permission, and so does one whose tools were checked again.
    public mutating func forget(chatID: String) { allowed = allowed.filter { $0.chatID != chatID } }

    public mutating func forget(serverID: String) { allowed = allowed.filter { $0.serverID != serverID } }

    /// Quit and Offline end every permission.
    public mutating func forgetAll() { allowed.removeAll() }

    public var isEmpty: Bool { allowed.isEmpty }

    private func key(_ tool: MCPToolRecord, chatID: String) -> Key {
        Key(chatID: chatID, serverID: tool.serverID, tool: tool.name, digest: tool.digest)
    }
}
