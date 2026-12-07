import Foundation

/// A sidebar destination in the library window. These four are the whole sidebar.
public enum LibrarySection: String, CaseIterable, Hashable, Sendable {
    case home
    case meetings
    case notes
    case dictations

    public var title: String {
        switch self {
        case .home: "Home"
        case .meetings: "Meetings"
        case .notes: "Notes"
        case .dictations: "Dictations"
        }
    }

    /// SF Symbol in the system's default rendering. Never tinted gold.
    public var systemImage: String {
        switch self {
        case .home: "house"
        case .meetings: "video"
        case .notes: "note.text"
        case .dictations: "mic"
        }
    }
}

/// One stored row, as the window lists it. The title is already display text.
public struct LibraryItem: Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var createdAt: Date

    public init(id: String, title: String, createdAt: Date) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
    }
}

/// The three lists the window can show. Empty is the snapshot tests and the test host use.
public struct LibrarySnapshot: Equatable, Sendable {
    public var meetings: [LibraryItem]
    public var notes: [LibraryItem]
    public var dictations: [LibraryItem]

    public init(meetings: [LibraryItem] = [], notes: [LibraryItem] = [], dictations: [LibraryItem] = []) {
        self.meetings = meetings
        self.notes = notes
        self.dictations = dictations
    }

    public static let empty = LibrarySnapshot()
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

    /// The dictation this row stands for, so Home can open it in Dictations; nil for a meeting or a note.
    public var dictationID: String? {
        id.hasPrefix("dictation:") ? String(id.dropFirst("dictation:".count)) : nil
    }

    /// The meeting this row stands for, so the row can open it (add-meeting-capture D16); nil otherwise.
    public var meetingID: String? {
        id.hasPrefix("meeting:") ? String(id.dropFirst("meeting:".count)) : nil
    }
}

/// What one library section shows. Pure values: no store, no view.
public struct LibraryViewState: Equatable, Sendable {
    public var section: LibrarySection
    public var snapshot: LibrarySnapshot
    public var timeZone: TimeZone

    public init(section: LibrarySection, snapshot: LibrarySnapshot, timeZone: TimeZone = .current) {
        self.section = section
        self.snapshot = snapshot
        self.timeZone = timeZone
    }

    /// Home is empty only when meetings, notes, and dictations are all empty. Each other section follows its own list.
    public var isEmpty: Bool {
        switch section {
        case .home:
            snapshot.meetings.isEmpty && snapshot.notes.isEmpty && snapshot.dictations.isEmpty
        case .meetings:
            snapshot.meetings.isEmpty
        case .notes:
            snapshot.notes.isEmpty
        case .dictations:
            snapshot.dictations.isEmpty
        }
    }

    public var navigationTitle: String { section.title }

    public var emptyTitle: String {
        switch section {
        case .home: "Nothing here yet"
        case .meetings: "No meetings yet"
        case .notes: "No notes yet"
        case .dictations: "No dictations yet"
        }
    }

    public var emptySentence: String {
        switch section {
        case .home: "Dictations and meetings you record on this Mac appear here."
        case .meetings: "Meetings you record on this Mac appear here."
        case .notes: "Notes you keep on this Mac appear here."
        case .dictations: "Hold Fn in another app. The dictation appears here."
        }
    }

    /// Title and timestamp, newest first. Home is the three lists together.
    public var rows: [LibraryListRow] {
        source
            .sorted { lhs, rhs in
                if lhs.item.createdAt != rhs.item.createdAt { return lhs.item.createdAt > rhs.item.createdAt }
                if lhs.item.id != rhs.item.id { return lhs.item.id > rhs.item.id }
                return lhs.kind > rhs.kind
            }
            .map { entry in
                LibraryListRow(
                    id: "\(entry.kind):\(entry.item.id)",
                    title: entry.item.title,
                    timestamp: Self.timestamp(entry.item.createdAt, timeZone: timeZone)
                )
            }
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

    private var source: [(kind: String, item: LibraryItem)] {
        switch section {
        case .home:
            tagged("meeting", snapshot.meetings) + tagged("note", snapshot.notes)
                + tagged("dictation", snapshot.dictations)
        case .meetings:
            tagged("meeting", snapshot.meetings)
        case .notes:
            tagged("note", snapshot.notes)
        case .dictations:
            tagged("dictation", snapshot.dictations)
        }
    }

    private func tagged(_ kind: String, _ items: [LibraryItem]) -> [(kind: String, item: LibraryItem)] {
        items.map { (kind, $0) }
    }
}
