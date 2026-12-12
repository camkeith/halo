import Foundation

/// What Ask looks in (add-ask composer spec R2.6): the shipped kinds plus narrower item scopes (folders). The
/// rules are pure so the menu, the chip, the placeholder and the stored `look_in` agree. "Everything" means every
/// shipped kind is chosen and no item scope is; the choice is never empty.
public struct AskScope: Codable, Hashable, Sendable {
    /// A kind Ask can search. `chats` are the owner's own messages in other chats, never Halo's replies.
    public enum Kind: String, Codable, Hashable, Sendable, CaseIterable {
        case meetings, notes, dictations, chats

        /// Kinds first, in this order, wherever several are named.
        public static let displayOrder: [Kind] = [.meetings, .notes, .dictations, .chats]

        public var title: String {
            switch self {
            case .meetings: "Meetings"
            case .notes: "Notes"
            case .dictations: "Dictations"
            case .chats: "Chats"
            }
        }

        /// The plural noun in running text ("your dictations").
        public var noun: String { rawValue }
    }

    /// A narrower pick, such as a folder.
    public struct Item: Codable, Hashable, Sendable {
        public var id: String
        public var name: String

        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    /// One row of the checklist.
    public enum Choice: Hashable, Sendable {
        case kind(Kind)
        case item(Item)
    }

    /// VoiceOver hears this when the choice collapses back to Everything (rule 3).
    public static let announcement = "All kinds chosen: Everything"

    /// The kinds this build ships, in display order.
    public let shipped: [Kind]
    public private(set) var kinds: Set<Kind>
    public private(set) var items: [Item]

    /// Everything over `shipped`.
    public init(shipped: [Kind]) {
        self.shipped = Kind.displayOrder.filter(shipped.contains)
        kinds = Set(self.shipped)
        items = []
    }

    public var isEverything: Bool { items.isEmpty && kinds == Set(shipped) }

    /// The chosen kinds in display order.
    public var orderedKinds: [Kind] { shipped.filter(kinds.contains) }

    /// Rule 1: Everything restores every kind and drops item scopes; choosing it while on changes nothing.
    public mutating func everything() {
        kinds = Set(shipped)
        items = []
    }

    /// Rules 2, 3 and 5: a click toggles a kind. Returns the announcement when the choice becomes Everything again.
    @discardableResult
    public mutating func toggle(kind: Kind) -> String? {
        guard shipped.contains(kind) else { return nil }
        let wasEverything = isEverything
        if kinds.contains(kind) {
            kinds.remove(kind)
        } else {
            kinds.insert(kind)
        }
        return settle(wasEverything: wasEverything)
    }

    /// Rule 4: from Everything an item scope narrows to it alone; otherwise it is added, or removed when chosen.
    public mutating func choose(item: Item) {
        if isEverything {
            kinds = []
            items = [item]
        } else if let index = items.firstIndex(where: { $0.id == item.id }) {
            items.remove(at: index)
        } else {
            items.append(item)
        }
        _ = settle(wasEverything: false)
    }

    /// Removes one choice; clearing the last returns to Everything (rule 5).
    public mutating func clear(_ choice: Choice) {
        switch choice {
        case .kind(let kind): kinds.remove(kind)
        case .item(let item): items.removeAll { $0.id == item.id }
        }
        _ = settle(wasEverything: false)
    }

    /// A stored choice read in a build that ships other kinds: Everything stays Everything, a narrower choice keeps
    /// the kinds still shipped and its items, and an emptied choice is Everything.
    public func adapted(to shipped: [Kind]) -> AskScope {
        var scope = AskScope(shipped: shipped)
        if isEverything { return scope }
        scope.kinds = kinds.intersection(scope.shipped)
        scope.items = items
        _ = scope.settle(wasEverything: false)
        return scope
    }

    /// Whether a checklist row shows checked.
    public func isChecked(_ choice: Choice) -> Bool {
        switch choice {
        case .kind(let kind): kinds.contains(kind)
        case .item(let item): items.contains { $0.id == item.id }
        }
    }

    private mutating func settle(wasEverything: Bool) -> String? {
        if kinds.isEmpty, items.isEmpty {
            everything()
            return nil
        }
        if kinds == Set(shipped), !items.isEmpty || !wasEverything {
            items = []
            return wasEverything ? nil : Self.announcement
        }
        return nil
    }

    /// The Look in preset for ⌘J (D16): a section that holds a shipped kind narrows to it; any other section,
    /// Ask itself included, gives Everything. `section` is the library section's raw name.
    public static func preset(for section: String, shipped: [Kind]) -> AskScope {
        var scope = AskScope(shipped: shipped)
        if let kind = Kind(rawValue: section), kind != .chats, scope.shipped.contains(kind), scope.shipped.count > 1 {
            scope.kinds = [kind]
        }
        return scope
    }

    // MARK: - Words

    /// The chip label: "Everything", one choice by name, two joined when they fit in 20 characters, else "3 sources".
    public var label: String {
        if isEverything { return "Everything" }
        let names = orderedKinds.map(\.title) + items.map(\.name)
        if names.count == 1 { return names[0] }
        if names.count == 2 {
            let joined = names.joined(separator: " + ")
            if joined.count <= 20 { return joined }
        }
        return "\(names.count) sources"
    }

    /// The composer placeholder. The short form is used under 440 pt of composer width.
    public func placeholder(short: Bool) -> String {
        if isEverything { return "Ask about everything" }
        let count = kinds.count + items.count
        if short, count > 1 { return "Ask about \(count) sources" }
        return "Ask about " + Self.phrase(kinds: orderedKinds, items: items)
    }

    /// "your dictations", "your dictations and your chats", "your notes and the Research folder".
    public static func phrase(kinds: [Kind], items: [Item] = []) -> String {
        let parts = kinds.map { "your " + $0.noun } + items.map { "the \($0.name) folder" }
        switch parts.count {
        case 0: return "everything"
        case 1: return parts[0]
        default: return parts.dropLast().joined(separator: ", ") + " and " + parts[parts.count - 1]
        }
    }
}
