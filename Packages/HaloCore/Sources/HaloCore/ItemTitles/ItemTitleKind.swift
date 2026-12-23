import Foundation

/// The kinds of item a short title can be written for (add-notes-ai D12). The stored `item_title.kind` holds these
/// raw values. Only `dictation` is written today; meetings, chats and notes follow in their own changes.
public enum ItemTitleKind: String, Codable, Hashable, Sendable, CaseIterable {
    case dictation
    case meeting
    case chat

    /// How the prompt names the item, so the model knows what it is reading.
    public var promptNoun: String {
        switch self {
        case .dictation: "something a person dictated"
        case .meeting: "the transcript of a meeting"
        case .chat: "a question a person asked"
        }
    }
}

/// One stored title Halo wrote, as the store returns it (add-notes-ai D12).
public struct ItemTitleRecord: Equatable, Sendable {
    public var kind: ItemTitleKind
    public var itemID: String
    /// Null when the model found none, or the person removed the title.
    public var title: String?
    /// True after Remove Halo's Title: no further title is written for this item.
    public var removed: Bool
    public var modelID: String?
    public var createdAt: Date

    public init(
        kind: ItemTitleKind, itemID: String, title: String?, removed: Bool, modelID: String?, createdAt: Date
    ) {
        self.kind = kind
        self.itemID = itemID
        self.title = title
        self.removed = removed
        self.modelID = modelID
        self.createdAt = createdAt
    }
}
