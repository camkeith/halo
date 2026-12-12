import Foundation

/// A sidebar destination in the library window, in the fixed brain-first order (design.md D2): the nine primary
/// sections, then the Library group (Folders, Tags, Trash), then Sources. Only shipped sections are drawn.
public enum LibrarySection: String, CaseIterable, Hashable, Sendable {
    case home
    case ask
    case notes
    case meetings
    case dictations
    case people
    case graph
    case actionItems
    case inbox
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
        case .home, .ask, .notes, .meetings, .dictations, .people, .graph, .actionItems, .inbox: .primary
        case .folders, .tags, .trash: .library
        case .sources: .sources
        }
    }

    public var title: String {
        switch self {
        case .home: "Home"
        case .ask: "Ask"
        case .notes: "Notes"
        case .meetings: "Meetings"
        case .dictations: "Dictations"
        case .people: "People"
        case .graph: "Graph"
        case .actionItems: "Action items"
        case .inbox: "Inbox"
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
        case .ask: "bubble.left.and.text.bubble.right"
        case .notes: "note.text"
        case .meetings: "video"
        case .dictations: "mic"
        case .people: "person.2"
        case .graph: "point.3.connected.trianglepath.dotted"
        case .actionItems: "checklist"
        case .inbox: "tray"
        case .folders: "folder"
        case .tags: "number"
        case .trash: "trash"
        case .sources: "externaldrive.connected.to.line.below"
        }
    }

    /// The one item kind a section lists, or nil for Home (every visible kind) and sections without items here.
    /// Folders and tags hold notes only. Trash maps to notes here; the Trash view lists its rows from
    /// `LibraryWindowState.trash`, trashed meetings included (add-meeting-capture D16).
    public var itemKind: ItemKind? {
        switch self {
        case .notes, .folders, .tags, .trash: .note
        case .meetings: .meeting
        case .dictations: .dictation
        case .home, .ask, .people, .graph, .actionItems, .inbox, .sources: nil
        }
    }
}

/// A kind of library item. The raw values are the store's.
public enum ItemKind: String, CaseIterable, Hashable, Sendable, Comparable {
    case note
    case meeting
    case dictation

    /// Lower case singular, as row labels read it ("dictation").
    public var singular: String { rawValue }

    /// Lower case plural, as sentences read it ("dictations").
    public var plural: String { rawValue + "s" }

    /// The kind as a column value and a Timeline second line ("Dictation").
    public var title: String { singular.prefix(1).uppercased() + singular.dropFirst() }

    /// "1 dictation", "3 dictations".
    public func count(_ count: Int) -> String { "\(count) \(count == 1 ? singular : plural)" }

    /// Sidebar order: notes, meetings, dictations.
    public static func < (lhs: ItemKind, rhs: ItemKind) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }

    /// The section that makes this kind visible.
    public var section: LibrarySection {
        switch self {
        case .note: .notes
        case .meeting: .meetings
        case .dictation: .dictations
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

    /// This build: Home, Meetings, Dictations and Trash (add-meeting-capture puts deleted meetings there for 30 days).
    /// `add-notes-editor` adds Notes, Folders and Tags.
    public static let shipping = LibrarySectionRegistry(shipped: [.home, .meetings, .dictations, .trash])

    /// Item kinds whose section is shipped. Home, search, the palette and the switcher show only these.
    public var visibleKinds: Set<ItemKind> {
        Set(ItemKind.allCases.filter { shipped.contains($0.section) })
    }

    /// Shipped sections in the fixed order. Home is dropped when no kind is visible, because it would be a
    /// placeholder.
    public var visibleSections: [LibrarySection] {
        LibrarySection.allCases.filter { section in
            guard shipped.contains(section) else { return false }
            return section != .home || !visibleKinds.isEmpty
        }
    }

    /// Visible sections of one sidebar group, in order.
    public func visibleSections(in group: LibrarySection.Group) -> [LibrarySection] {
        visibleSections.filter { $0.group == group }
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

    /// The kinds a section can list in this build. Home lists every visible kind.
    public func kinds(in section: LibrarySection) -> Set<ItemKind> {
        if section == .home { return visibleKinds }
        guard let kind = section.itemKind, visibleKinds.contains(kind) else { return [] }
        return [kind]
    }

    /// Note actions (Organize menu, Move to Folder, Tags, Move to Trash, folder and tag columns) exist only with
    /// Notes.
    public var showsNoteActions: Bool { shipped.contains(.notes) }

    /// The Lens tag control exists only with Tags and at least one tag.
    public func showsTagLens(hasTags: Bool) -> Bool { shipped.contains(.tags) && hasTags }

    /// Home's kinds menu exists only when two or more kinds are visible.
    public var showsKindsMenu: Bool { visibleKinds.count >= 2 }

    /// Search Everything is offered only when Home covers more visible kinds than `section`.
    public func widerScopeAddsKinds(from section: LibrarySection) -> Bool {
        visibleKinds.count > kinds(in: section).count
    }
}
