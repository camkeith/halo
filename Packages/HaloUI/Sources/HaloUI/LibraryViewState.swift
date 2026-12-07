import Foundation

/// One stored row, as the window lists it. The title is already display text. A dictation's `preview` (the first
/// line of its text, D3) is its title wherever rows are drawn. `folderID` and `tagIDs` are filled for notes only.
public struct LibraryItem: Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var createdAt: Date
    public var kind: ItemKind
    public var folderID: String?
    public var tagIDs: [String]
    public var preview: String?

    public init(
        id: String, title: String, createdAt: Date, kind: ItemKind = .note, folderID: String? = nil,
        tagIDs: [String] = [], preview: String? = nil
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.kind = kind
        self.folderID = folderID
        self.tagIDs = tagIDs
        self.preview = preview
    }

    /// The title rows show: a dictation's preview when it has one, otherwise the stored title.
    public var displayTitle: String {
        if let preview, !preview.isEmpty { return preview }
        return title
    }
}

/// A folder as the sidebar and the Lens know it (mirrors `HaloData.FolderRow`).
public struct LibraryFolder: Equatable, Sendable, Identifiable {
    public var id: String
    public var parentID: String?
    public var name: String
    public var noteCount: Int

    public init(id: String, parentID: String? = nil, name: String, noteCount: Int = 0) {
        self.id = id
        self.parentID = parentID
        self.name = name
        self.noteCount = noteCount
    }
}

/// A stored tag path (mirrors `HaloData.TagRow`). Parents are implied by paths (`TagTree`).
public struct LibraryTag: Equatable, Sendable, Identifiable {
    public var id: String
    public var path: String
    public var noteCount: Int

    public init(id: String, path: String, noteCount: Int = 0) {
        self.id = id
        self.path = path
        self.noteCount = noteCount
    }
}

/// The three lists the window can show, plus the folders and tags notes are filed under. Empty is what the snapshot
/// tests and the test host use. Each list's items carry that list's kind, whatever kind they were built with.
public struct LibrarySnapshot: Equatable, Sendable {
    public var meetings: [LibraryItem]
    public var notes: [LibraryItem]
    public var dictations: [LibraryItem]
    public var folders: [LibraryFolder]
    public var tags: [LibraryTag]

    public init(
        meetings: [LibraryItem] = [], notes: [LibraryItem] = [], dictations: [LibraryItem] = [],
        folders: [LibraryFolder] = [], tags: [LibraryTag] = []
    ) {
        self.meetings = meetings
        self.notes = notes
        self.dictations = dictations
        self.folders = folders
        self.tags = tags
    }

    public static let empty = LibrarySnapshot()

    /// The items of `kinds`, each with its list's kind.
    public func items(of kinds: Set<ItemKind>) -> [LibraryItem] {
        ItemKind.allCases.filter(kinds.contains).flatMap { kind in
            list(kind).map { item in
                var item = item
                item.kind = kind
                return item
            }
        }
    }

    private func list(_ kind: ItemKind) -> [LibraryItem] {
        switch kind {
        case .note: notes
        case .meeting: meetings
        case .dictation: dictations
        }
    }
}

/// One visible list row: a title and a timestamp, newest first when produced by `LibraryViewState`.
public struct LibraryListRow: Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let timestamp: String

    public init(id: String, title: String, timestamp: String) {
        self.id = id
        self.title = title
        self.timestamp = timestamp
    }
}

/// What one library section shows. Pure values: no store, no view. Only kinds the registry makes visible are
/// listed, so a hidden section never leaks rows (D2).
public struct LibraryViewState: Equatable, Sendable {
    public var section: LibrarySection
    public var snapshot: LibrarySnapshot
    public var registry: LibrarySectionRegistry
    public var timeZone: TimeZone

    public init(
        section: LibrarySection, snapshot: LibrarySnapshot, registry: LibrarySectionRegistry = .shipping,
        timeZone: TimeZone = .current
    ) {
        self.section = section
        self.snapshot = snapshot
        self.registry = registry
        self.timeZone = timeZone
    }

    /// The section's visible items, in no particular order.
    public var items: [LibraryItem] { snapshot.items(of: registry.kinds(in: section)) }

    /// Home is empty only when every visible kind is empty. Each other section follows its own list.
    public var isEmpty: Bool { items.isEmpty }

    public var navigationTitle: String { section.title }

    public var emptyTitle: String {
        switch section {
        case .home: "Nothing here yet"
        case .meetings: "No meetings yet"
        case .notes: "No notes yet"
        case .dictations: "No dictations yet"
        case .trash: "Trash is empty"
        default: "Nothing here yet"
        }
    }

    public var emptySentence: String {
        switch section {
        case .meetings: "Meetings you record on this Mac appear here."
        case .notes: "Notes you keep on this Mac appear here."
        case .dictations: "Hold Fn in another app. The dictation appears here."
        default: "Dictations you make on this Mac appear here."
        }
    }

    /// Title and timestamp, newest first. Home is every visible list together.
    public var rows: [LibraryListRow] {
        items
            .sorted(by: Self.newestFirst)
            .map { item in
                LibraryListRow(
                    id: "\(item.kind.rawValue):\(item.id)",
                    title: item.displayTitle,
                    timestamp: Self.timestamp(item.createdAt, timeZone: timeZone)
                )
            }
    }

    /// Newest first; at the same instant the larger id first, then the later kind.
    static func newestFirst(_ lhs: LibraryItem, _ rhs: LibraryItem) -> Bool {
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
        if lhs.id != rhs.id { return lhs.id > rhs.id }
        return lhs.kind.rawValue > rhs.kind.rawValue
    }

    /// `yyyy-MM-dd HH:mm` in `timeZone`, fixed so a timestamp does not change with the user's locale.
    public static func timestamp(_ date: Date, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }
}
