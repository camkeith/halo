import Foundation

/// Up and Down message history in any composer (composer spec R2.5). One session-wide list of sent messages:
/// this chat newest first, then other chats of this session newest first, then older chats from the library, without
/// duplicates and at most 100. The unsent draft is saved on the first Up and comes back on Down past the newest
/// entry or on Esc; typing into a recalled entry makes it the draft.
public struct AskHistory: Sendable {
    public static let limit = 100

    public struct Entry: Hashable, Sendable {
        public var text: String
        public var origins: [AskInputSpan]
        public var chatID: String
        public var sentAt: Date

        public init(text: String, origins: [AskInputSpan] = [], chatID: String, sentAt: Date) {
            self.text = text
            self.origins = origins
            self.chatID = chatID
            self.sentAt = sentAt
        }

        var input: AskInput { AskInput(text, origins: origins) }
    }

    /// The chat whose composer walks the list.
    public var chatID: String?
    /// Messages sent in this session from any composer.
    public private(set) var session: [Entry]
    /// Messages of older chats, read from the library.
    public var library: [Entry]
    /// The recalled entry's position in `entries`, nil while the field holds the draft.
    public private(set) var index: Int?
    public private(set) var draft = AskInput("")

    public init(chatID: String?, session: [Entry] = [], library: [Entry] = []) {
        self.chatID = chatID
        self.session = session
        self.library = library
    }

    /// The walk order.
    public var entries: [Entry] {
        let newest: (Entry, Entry) -> Bool = { $0.sentAt > $1.sentAt }
        let here = session.filter { $0.chatID == chatID }.sorted(by: newest)
        let other = session.filter { $0.chatID != chatID }.sorted(by: newest)
        var seen = Set<String>()
        var list: [Entry] = []
        for entry in here + other + library.sorted(by: newest) where seen.insert(entry.text).inserted {
            list.append(entry)
            if list.count == Self.limit { break }
        }
        return list
    }

    /// Appends a sent message and ends any walk.
    public mutating func record(_ entry: Entry) {
        session.append(entry)
        index = nil
        draft = AskInput("")
    }

    /// Up with `current` in the field. Returns what to show, or nil when nothing changes.
    public mutating func up(from current: AskInput) -> AskInput? {
        let list = entries
        if let index, index < list.count, list[index].text != current.text {
            self.index = nil
        }
        guard let index else {
            guard !list.isEmpty else { return nil }
            draft = current
            self.index = 0
            return list[0].input
        }
        guard index + 1 < list.count else { return nil }
        self.index = index + 1
        return list[index + 1].input
    }

    /// Down with `current` in the field. Returns what to show, or nil when nothing changes.
    public mutating func down(from current: AskInput) -> AskInput? {
        let list = entries
        guard let index, index < list.count, list[index].text == current.text else {
            self.index = nil
            return nil
        }
        if index == 0 {
            self.index = nil
            return draft
        }
        self.index = index - 1
        return list[index - 1].input
    }

    /// Esc while walking returns the draft; nil when not walking.
    public mutating func escape() -> AskInput? {
        guard index != nil else { return nil }
        index = nil
        return draft
    }

    /// "2 of 9 · this chat · Esc for draft" while walking, else nil.
    public var hint: String? {
        let list = entries
        guard let index, index < list.count else { return nil }
        let source = list[index].chatID == chatID ? "this chat" : "other chat"
        return "\(index + 1) of \(list.count) · \(source) · Esc for draft"
    }
}
