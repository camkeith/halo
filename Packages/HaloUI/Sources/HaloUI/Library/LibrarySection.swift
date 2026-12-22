import Foundation

/// A sidebar destination in the library window, in the fixed brain-first order (design.md D2): the ten primary
/// sections (Calendar after Home, add-calendar-views D2), then the Library group (Memory, Always-on, Folders, Tags, Trash), then Sources. Only shipped sections are drawn.
public enum LibrarySection: String, CaseIterable, Hashable, Sendable {
    case home
    case calendar
    case ask
    case notes
    case meetings
    case dictations
    case people
    case graph
    case actionItems
    case inbox
    case memory
    /// What Always-on heard (add-always-on D11). Not shipped before its controls and its page.
    case heard
    case folders
    case tags
    case trash
    case sources

    /// The sidebar group a section sits in. Primary sections have no header.
    public enum Group: Sendable, Equatable {
        case primary, library, sources
    }

    public var group: Group {
        switch self {
        case .home, .calendar, .ask, .notes, .meetings, .dictations, .people, .graph, .actionItems, .inbox: .primary
        case .memory, .heard, .folders, .tags, .trash: .library
        case .sources: .sources
        }
    }

    public var title: String {
        switch self {
        case .home: "Home"
        case .calendar: "Calendar"
        case .ask: "Ask"
        case .notes: "Notes"
        case .meetings: "Meetings"
        case .dictations: "Dictations"
        case .people: "People"
        case .graph: "Graph"
        case .actionItems: "Action items"
        case .inbox: "Inbox"
        case .memory: "Memory"
        case .heard: "Always-on"
        case .folders: "Folders"
        case .tags: "Tags"
        case .trash: "Trash"
        case .sources: "Sources"
        }
    }

    /// SF Symbol in the system's default rendering. Never tinted gold.
    public var systemImage: String {
        switch self {
        case .home: "house"
        case .calendar: "calendar"
        case .ask: "bubble.left.and.text.bubble.right"
        case .notes: "note.text"
        case .meetings: "video"
        case .dictations: "mic"
        case .people: "person.2"
        case .graph: "point.3.connected.trianglepath.dotted"
        case .actionItems: "checklist"
        case .inbox: "tray"
        case .memory: "brain"
        case .heard: "ear"
        case .folders: "folder"
        case .tags: "number"
        case .trash: "trash"
        case .sources: "externaldrive.connected.to.line.below"
        }
    }

    /// The one item kind a section lists, or nil for Home (every visible kind) and sections without items here.
    /// Folders and tags organize notes. Trash can hold notes, meetings, chats and dictations.
    public var itemKind: ItemKind? {
        switch self {
        case .ask: .chat
        case .notes, .folders, .tags: .note
        case .meetings: .meeting
        case .dictations: .dictation
        case .heard: .heard
        case .home, .calendar, .trash, .people, .graph, .actionItems, .inbox, .memory, .sources: nil
        }
    }
}

/// A kind of library item. The raw values are the store's.
public enum ItemKind: String, CaseIterable, Hashable, Sendable, Comparable {
    case chat
    case note
    case meeting
    case dictation
    /// A conversation Always-on heard (add-always-on D10). It is shown only where its own section is shipped.
    case heard
    /// A dictionary word in Trash (issue 169). Not a library collection.
    case word
    /// A learned spelling in Trash whose word stayed.
    case spelling
    /// A dictionary suggestion in Trash.
    case suggestion
    /// A snippet in Trash.
    case snippet

    /// Lower case singular, as row labels read it ("dictation").
    public var singular: String { self == .heard ? "conversation" : rawValue }

    /// Shown in Trash, and nowhere else in the library.
    public var isTrashOnly: Bool {
        switch self {
        case .word, .spelling, .suggestion, .snippet: true
        case .chat, .note, .meeting, .dictation, .heard: false
        }
    }

    /// Trash uses Put Back for chats, dictations, conversations, and dictionary and snippet rows.
    public var usesPutBack: Bool {
        self == .chat || self == .dictation || self == .heard || isTrashOnly
    }

    /// Lower case plural, as sentences read it ("dictations").
    public var plural: String { singular + "s" }

    /// The kind as a column value and a Timeline second line ("Dictation").
    public var title: String { singular.prefix(1).uppercased() + singular.dropFirst() }

    /// "1 dictation", "3 dictations".
    public func count(_ count: Int) -> String { "\(count) \(count == 1 ? singular : plural)" }

    /// Sidebar order.
    public static func < (lhs: ItemKind, rhs: ItemKind) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }

    /// The section that makes this kind visible.
    public var section: LibrarySection {
        switch self {
        case .chat: .ask
        case .note: .notes
        case .meeting: .meetings
        case .dictation: .dictations
        case .heard: .heard
        case .word, .spelling, .suggestion, .snippet: .trash
        }
    }
}

/// Which sections this build ships (design.md D2). A section is drawn only when shipped, and every control follows
/// the same set, so there is no placeholder screen and no control that can never act. Tests and snapshot fixtures
/// pass their own registry; there is no launch argument.
public struct LibrarySectionRegistry: Equatable, Sendable {
    public let shipped: Set<LibrarySection>

    public init(shipped: Set<LibrarySection>) {
        self.shipped = shipped
    }

    /// This build: Home, Calendar (add-calendar-views D2), Ask, Notes, Meetings, Dictations, People, Graph, Action items
    /// and Inbox (add-knowledge-graph, add-graph-view, add-meeting-notes), Folders, Tags, Trash and Sources
    /// (add-notes-vault).
    /// The live sidebar shows Trash while it holds deleted items.
    public static let shipping = LibrarySectionRegistry(
        shipped: [
            .home, .calendar, .ask, .notes, .meetings, .dictations, .people, .graph, .actionItems, .inbox, .folders,
            .tags, .trash,
            .sources,
        ])

    /// Item kinds whose section is shipped.
    public var visibleKinds: Set<ItemKind> {
        Set(ItemKind.allCases.filter { !$0.isTrashOnly && shipped.contains($0.section) })
    }

    /// Shipped sections in the fixed order. Home is dropped when no kind is visible, because it would be a
    /// placeholder.
    public var visibleSections: [LibrarySection] {
        LibrarySection.allCases.filter { section in
            guard shipped.contains(section) else { return false }
            return section != .home || !kinds(in: .home).isEmpty
        }
    }

    /// Visible sections of one sidebar group, in order.
    public func visibleSections(in group: LibrarySection.Group) -> [LibrarySection] {
        visibleSections.filter { $0.group == group }
    }

    /// The live sidebar shows Trash only when there is something in it.
    public func visibleSections(in group: LibrarySection.Group, trashCount: Int) -> [LibrarySection] {
        guard group == .library else { return visibleSections(in: group) }
        var sections = visibleSections(in: group).filter { $0 != .trash }
        if trashCount > 0 { sections.append(.trash) }
        return sections
    }

    /// Command-1 to Command-9 go to the visible primary sections by position. Library rows and Sources have none.
    public func primaryShortcutDigit(for section: LibrarySection) -> Int? {
        guard let index = visibleSections(in: .primary).firstIndex(of: section), index < 9 else { return nil }
        return index + 1
    }

    /// The visible primary section a digit selects.
    public func section(forDigit digit: Int) -> LibrarySection? {
        let primary = visibleSections(in: .primary)
        guard (1...9).contains(digit), digit <= primary.count else { return nil }
        return primary[digit - 1]
    }

    /// The kinds a section can list in this build. Chats stay off Home's collection (add-ask proposal), and so do
    /// conversations until their own change puts them there (add-always-on D13).
    public func kinds(in section: LibrarySection) -> Set<ItemKind> {
        if section == .home { return visibleKinds.subtracting([.chat, .heard]) }
        guard let kind = section.itemKind, visibleKinds.contains(kind) else { return [] }
        return [kind]
    }

    /// Note actions (Organize menu, Move to Folder, Tags, Open Quickly, folder and tag columns) exist only with
    /// Notes.
    public var showsNoteActions: Bool { shipped.contains(.notes) }

    public var showsMoveToTrash: Bool {
        showsNoteActions || shipped.contains(.ask) || shipped.contains(.dictations)
    }

    /// Some shipped kind can be in Trash: notes, chats and dictations through Move to Trash, meetings through
    /// Delete Meeting (add-meeting-capture D6, add-trash-everywhere D2). The window loads Trash only then.
    public var keepsTrash: Bool { showsMoveToTrash || shipped.contains(.meetings) || shipped.contains(.people) }

    /// The collection context menu's Delete Immediately for notes and dictations (add-trash-everywhere D5).
    public var showsTrashActions: Bool {
        shipped.contains(.trash) && (showsNoteActions || shipped.contains(.dictations))
    }

    /// The Lens tag control exists only with Tags and at least one tag.
    public func showsTagLens(hasTags: Bool) -> Bool { shipped.contains(.tags) && hasTags }

    /// Home's kinds menu exists only when two or more kinds are visible.
    public var showsKindsMenu: Bool { kinds(in: .home).count >= 2 }

    /// Search Everything is offered only when Home covers more visible kinds than `section`.
    public func widerScopeAddsKinds(from section: LibrarySection) -> Bool {
        section != .home && !visibleKinds.subtracting(kinds(in: section)).isEmpty
    }
}
