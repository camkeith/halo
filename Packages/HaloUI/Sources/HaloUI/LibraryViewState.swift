import Foundation

/// One stored row, as the window lists it. The title is already display text. A dictation's `preview` (the first
/// line of its text, D3) is its title wherever rows are drawn. `folderID` and `tagIDs` are filled for notes only.
/// A dictation also carries its app, length, status, outcome, recovered flag and fineness, so its row shows the same
/// facts as the Dictations list. A meeting carries its source app (`appName`), duration (`audioMilliseconds`), phase
/// and in-person flag (DESIGN.md "Meeting list").
public struct LibraryItem: Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var createdAt: Date
    public var kind: ItemKind
    public var folderID: String?
    public var tagIDs: [String]
    public var hasCopyText: Bool
    public var preview: String?
    public var appName: String?
    public var audioMilliseconds: Int?
    public var status: DictationItemStatus
    public var outcome: DictationItemOutcome?
    public var recovered: Bool
    /// A dictation's fineness, as the Dictations list measured it; nil when unknown or the text is all its own.
    public var fineness: DictationFineness?
    /// A meeting's phase; nil for other kinds.
    public var meetingPhase: MeetingPhase?
    public var inPerson: Bool

    public init(
        id: String, title: String, createdAt: Date, kind: ItemKind = .note, folderID: String? = nil,
        tagIDs: [String] = [], preview: String? = nil, hasCopyText: Bool = false, appName: String? = nil,
        audioMilliseconds: Int? = nil,
        status: DictationItemStatus = .done, outcome: DictationItemOutcome? = nil, recovered: Bool = false,
        fineness: DictationFineness? = nil, meetingPhase: MeetingPhase? = nil, inPerson: Bool = false
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.kind = kind
        self.folderID = folderID
        self.tagIDs = tagIDs
        self.hasCopyText = hasCopyText
        self.preview = preview
        self.appName = appName
        self.audioMilliseconds = audioMilliseconds
        self.status = status
        self.outcome = outcome
        self.recovered = recovered
        self.fineness = fineness
        self.meetingPhase = meetingPhase
        self.inPerson = inPerson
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
        case .chat: []  // Chats are supplied by the Ask owner, not the library collection snapshot.
        case .note: notes
        case .meeting: meetings
        case .dictation: dictations
        case .heard: []  // Not read into the snapshot until its section ships (add-always-on 5.8).
        case .word, .spelling, .suggestion, .snippet: []
        }
    }
}

/// What one library section shows. Pure values: no store, no view. Only kinds the registry makes visible are
/// listed, so a hidden section never leaks rows (D2). The collection views read it through `LibraryCollection`.
public struct LibraryViewState: Equatable, Sendable {
    public var section: LibrarySection
    public var snapshot: LibrarySnapshot
    public var registry: LibrarySectionRegistry
    /// Settings › Advanced "Show how much Halo changed": a dictation row's fineness, as in the Dictations list.
    public var showFineness: Bool

    public init(
        section: LibrarySection, snapshot: LibrarySnapshot, registry: LibrarySectionRegistry = .shipping,
        showFineness: Bool = true
    ) {
        self.section = section
        self.snapshot = snapshot
        self.registry = registry
        self.showFineness = showFineness
    }

    /// The section's visible items, in no particular order.
    public var items: [LibraryItem] { snapshot.items(of: registry.kinds(in: section)) }

    /// Newest first; at the same instant the larger id first, then the later kind.
    static func newestFirst(_ lhs: LibraryItem, _ rhs: LibraryItem) -> Bool {
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
        if lhs.id != rhs.id { return lhs.id > rhs.id }
        return lhs.kind.rawValue > rhs.kind.rawValue
    }
}
