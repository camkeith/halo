import Foundation
import HaloCore

/// What the palette needs from the window to decide which commands can act now (design.md D10).
public struct PaletteContext: Equatable, Sendable {
    public var registry: LibrarySectionRegistry
    public var section: LibrarySection
    public var mode: LibraryViewMode
    /// The modes the current destination offers: none on a section whose owner supplies the root (D3).
    public var availableModes: [LibraryViewMode]
    /// The recorded Copy Last Transcript chord as text, or nil when nothing is recorded.
    public var copyLastTranscriptHint: String?
    /// True while the dictation controller holds a last transcript.
    public var hasLastTranscript: Bool
    /// True while a meeting records or is paused: the palette offers Stop Recording Meeting.
    public var meetingOpen: Bool
    /// The recorded Record Meeting chord as text, or nil when nothing is recorded.
    public var recordMeetingHint: String?
    /// True while some Ask chat writes or waits, so Stop All can act (add-ask D16).
    public var askWorking: Bool
    /// The registered Quick Ask chord as text, or nil while it is not registered.
    public var quickAskHint: String?
    /// True when the window draws a Timeline rail with the now line (improve-timeline D9).
    public var canScrollToNow: Bool
    /// True while Calendar can add an event: this build may change calendars and has access (add-calendar-editing).
    public var canAddEvents: Bool

    public init(
        registry: LibrarySectionRegistry, section: LibrarySection, mode: LibraryViewMode,
        availableModes: [LibraryViewMode]? = nil, hasLastTranscript: Bool = false,
        copyLastTranscriptHint: String? = nil, askWorking: Bool = false, quickAskHint: String? = nil,
        canScrollToNow: Bool = false, meetingOpen: Bool = false, recordMeetingHint: String? = nil,
        canAddEvents: Bool = false
    ) {
        self.registry = registry
        self.section = section
        self.mode = mode
        self.availableModes = availableModes ?? LibraryViewMode.modes(for: section)
        self.hasLastTranscript = hasLastTranscript
        self.copyLastTranscriptHint = copyLastTranscriptHint
        self.meetingOpen = meetingOpen
        self.recordMeetingHint = recordMeetingHint
        self.askWorking = askWorking
        self.quickAskHint = quickAskHint
        self.canScrollToNow = canScrollToNow
        self.canAddEvents = canAddEvents
    }
}

/// A palette command. Availability comes from the registry and the window state, so a command that cannot act in
/// this build is never listed (D2). Paste Last Transcript is not a command: while the palette is open its target
/// would be Halo's own closing field.
public enum PaletteCommand: Hashable, Sendable {
    case goTo(LibrarySection)
    case viewAs(LibraryViewMode)
    case searchLibrary
    case showTrash
    case newFolder
    case previousPeriod
    case nextPeriod
    case today
    /// Calendar's Day, Week, Month and Year, by index 1 to 4 (D20).
    case calendarView(Int)
    case goToDate
    case newEvent
    /// Scrolls the Timeline rail back to the now line (improve-timeline D9). Not "Today", which is a Lens range.
    case scrollToNow
    case openSettings
    case diagnostics
    case copyLastTranscript
    case recordMeeting
    case stopRecording
    case newChat
    case quickAsk
    case stopAllReplies

    public var title: String {
        switch self {
        case .goTo(let section): "Go to \(section.title)"
        case .viewAs(let mode): "View as \(mode.title)"
        case .searchLibrary: "Search Library"
        case .showTrash: "Show Trash"
        case .newFolder: "New Folder…"
        case .previousPeriod: "Previous Period"
        case .nextPeriod: "Next Period"
        case .today: "Today"
        case .calendarView(let index): ["Day", "Week", "Month", "Year"][min(max(index, 1), 4) - 1]
        case .goToDate: "Go to Date…"
        case .newEvent: "New Event"
        case .scrollToNow: "Scroll to Now"
        case .openSettings: "Open Settings"
        case .diagnostics: "Halo Diagnostics"
        case .copyLastTranscript: "Copy Last Transcript"
        case .recordMeeting: "Record Meeting"
        case .stopRecording: "Stop Recording Meeting"
        case .newChat: "New Chat"
        case .quickAsk: "Quick Ask"
        case .stopAllReplies: "Stop All"
        }
    }

    /// The shortcut hint on the row's trailing edge, from the shortcut table.
    public func hint(in context: PaletteContext) -> String? {
        switch self {
        case .goTo(let section):
            context.registry.primaryShortcutDigit(for: section).map { LibraryShortcuts.section(digit: $0).display }
        case .viewAs(let mode): LibraryShortcuts.viewMode(mode).display
        case .searchLibrary: LibraryShortcuts.searchLibrary.display
        case .openSettings: LibraryShortcuts.settings.display
        case .copyLastTranscript: context.copyLastTranscriptHint
        case .previousPeriod: LibraryShortcuts.previousPeriod.display
        case .nextPeriod: LibraryShortcuts.nextPeriod.display
        case .today: "T"
        case .calendarView(let index): LibraryShortcuts.calendarView(index: index).display
        case .goToDate: LibraryShortcuts.goToDate.display
        case .newEvent: LibraryShortcuts.newEvent.display
        case .recordMeeting, .stopRecording: context.recordMeetingHint
        case .newChat: LibraryShortcuts.newAskChat.display
        case .quickAsk: context.quickAskHint
        case .showTrash, .newFolder, .scrollToNow, .diagnostics, .stopAllReplies: nil
        }
    }

    /// The commands that can act in `context`, in table order.
    public static func available(in context: PaletteContext) -> [PaletteCommand] {
        let registry = context.registry
        var commands = registry.visibleSections(in: .primary).map(PaletteCommand.goTo)
        let modes = context.availableModes
        if modes.count > 1 { commands += modes.map(PaletteCommand.viewAs) }
        commands.append(.searchLibrary)
        if registry.shipped.contains(.meetings) {
            commands.append(context.meetingOpen ? .stopRecording : .recordMeeting)
        }
        if registry.shipped.contains(.trash) { commands.append(.showTrash) }
        if registry.shipped.contains(.folders) { commands.append(.newFolder) }
        if context.section == .calendar {
            commands += [.previousPeriod, .nextPeriod, .today] + (1...4).map(PaletteCommand.calendarView) + [.goToDate]
            if context.canAddEvents { commands.append(.newEvent) }
        }
        if context.canScrollToNow { commands.append(.scrollToNow) }
        commands += [.openSettings, .diagnostics]
        if context.hasLastTranscript { commands.append(.copyLastTranscript) }
        if registry.shipped.contains(.ask) {
            commands += [.newChat, .quickAsk]
            if context.askWorking { commands.append(.stopAllReplies) }
        }
        return commands
    }
}

/// One overlay row: a 32 pt line with the title, optional secondary text and a trailing hint.
public struct OverlayRow: Equatable, Sendable, Identifiable {
    public enum Target: Hashable, Sendable {
        case command(PaletteCommand)
        case item(ItemKind, String)
        case folder(String)
        case tag(String)
        /// Runs the full search with this text (the toolbar field gets it).
        case search(String)
        /// Creates a note with this title and opens it (add-notes-editor D18).
        case createNote(String)
        /// Opens Ask with this text in the composer (add-ask D16), the palette's last row.
        case ask(String)
    }

    public let target: Target
    public let title: String
    public let secondary: String?
    public let hint: String?

    public var id: Target { target }
}

/// What the overlay can list besides commands: items, folders and tags. Only visible kinds are kept.
public struct OverlayCatalog: Sendable {
    let items: [LibraryItem]
    let folders: [LibraryFolder]
    let tags: [LibraryTag]

    public init(snapshot: LibrarySnapshot, registry: LibrarySectionRegistry) {
        // Dictations have no title; search finds them.
        items = snapshot.items(of: registry.kinds(in: .home).subtracting([.dictation]))
        folders = registry.shipped.contains(.folders) ? snapshot.folders : []
        tags = registry.shipped.contains(.tags) ? snapshot.tags : []
    }
}

/// The palette (Command-K) and the quick switcher (Command-O) as one reducer (D10, K10). The view forwards Up, Down,
/// Return and Escape here and applies the effect.
public struct CommandOverlayState: Sendable {
    public enum Mode: Sendable, Equatable { case palette, switcher }

    public enum Key: Sendable, Equatable { case up, down, returnKey, escape }

    public enum Effect: Equatable, Sendable {
        case none
        /// Run the target; the overlay has closed.
        case run(OverlayRow.Target)
        /// The overlay closed without running anything; focus returns to where it was.
        case close
    }

    /// Item, folder and tag rows listed after the commands.
    public static let resultLimit = 50

    public let mode: Mode
    public let context: PaletteContext
    public private(set) var text = ""
    public private(set) var rows: [OverlayRow] = []
    public private(set) var selection = 0
    public private(set) var isOpen = true

    /// The field's prompt. The palette names titles only when a titled kind (notes, meetings) is visible; with
    /// dictations alone, which have no title, typed words end in "Search for ...".
    public var prompt: String {
        guard mode == .palette else { return "Open a note, folder or tag" }
        let titled = !context.registry.kinds(in: .home).subtracting([.dictation]).isEmpty
        return titled ? "Type a command or a title" : "Type a command or search"
    }

    private let commands: [PaletteCommand]
    private let commandMatcher: TitleMatcher
    private let titleMatcher: TitleMatcher
    private let targets: [String: (target: OverlayRow.Target, secondary: String?)]
    /// The switcher offers "Create note" only with Notes shipped, and only when no listed note has the typed title
    /// (`TitleKey`, the store's title rule).
    private let createsNotes: Bool
    private let noteTitleKeys: Set<String>

    public init(mode: Mode, context: PaletteContext, catalog: OverlayCatalog) {
        self.mode = mode
        self.context = context
        commands = mode == .palette ? PaletteCommand.available(in: context) : []
        commandMatcher = TitleMatcher(
            commands.enumerated().map { index, command in
                // Table order breaks ties: earlier commands count as newer.
                TitleCandidate(
                    id: "\(index)", title: command.title, createdAt: Date(timeIntervalSince1970: -Double(index)))
            })
        var candidates: [TitleCandidate] = []
        var targets: [String: (target: OverlayRow.Target, secondary: String?)] = [:]
        for item in catalog.items {
            let key = "item:\(item.kind.rawValue):\(item.id)"
            candidates.append(TitleCandidate(id: key, title: item.displayTitle, createdAt: item.createdAt))
            targets[key] = (.item(item.kind, item.id), item.kind.title)
        }
        if mode == .switcher {
            for folder in catalog.folders {
                let key = "folder:\(folder.id)"
                candidates.append(TitleCandidate(id: key, title: folder.name, createdAt: .distantPast))
                targets[key] = (.folder(folder.id), "Folder")
            }
            for tag in catalog.tags {
                let key = "tag:\(tag.id)"
                candidates.append(TitleCandidate(id: key, title: "#" + tag.path, createdAt: .distantPast))
                targets[key] = (.tag(tag.path), "Tag")
            }
        }
        titleMatcher = TitleMatcher(candidates)
        self.targets = targets
        createsNotes = mode == .switcher && context.registry.visibleKinds.contains(.note)
        noteTitleKeys = Set(catalog.items.filter { $0.kind == .note }.map { TitleKey.make($0.title) })
        rebuild()
    }

    /// The field's text changed: rows are matched again and the first row is selected.
    public mutating func setText(_ text: String) {
        self.text = text
        rebuild()
    }

    public var selectedRow: OverlayRow? { rows.indices.contains(selection) ? rows[selection] : nil }

    /// Up and Down move, Return runs the selected row and closes, Escape closes.
    public mutating func handle(_ key: Key) -> Effect {
        guard isOpen else { return .none }
        switch key {
        case .up:
            selection = max(0, selection - 1)
            return .none
        case .down:
            selection = min(max(rows.count - 1, 0), selection + 1)
            return .none
        case .returnKey:
            guard let row = selectedRow else { return .none }
            isOpen = false
            return .run(row.target)
        case .escape:
            isOpen = false
            return .close
        }
    }

    /// A click on a row runs it.
    public mutating func run(_ row: OverlayRow) -> Effect {
        guard isOpen, let index = rows.firstIndex(of: row) else { return .none }
        selection = index
        return handle(.returnKey)
    }

    private mutating func rebuild() {
        selection = 0
        let query = text.trimmingCharacters(in: .whitespaces)
        var rows: [OverlayRow] = commandMatcher.rank(query).compactMap { candidate in
            guard let index = Int(candidate.id) else { return nil }
            let command = commands[index]
            return OverlayRow(
                target: .command(command), title: command.title, secondary: nil, hint: command.hint(in: context))
        }
        if !query.isEmpty || mode == .switcher {
            rows += titleMatcher.rank(query, limit: Self.resultLimit).compactMap { candidate in
                guard let target = targets[candidate.id] else { return nil }
                return OverlayRow(target: target.target, title: candidate.title, secondary: target.secondary, hint: nil)
            }
        }
        if mode == .palette && !query.isEmpty {
            rows.append(OverlayRow(target: .search(query), title: "Search for '\(query)'", secondary: nil, hint: nil))
            if context.registry.shipped.contains(.ask) {
                rows.append(
                    OverlayRow(
                        target: .ask(query), title: "Ask Halo \u{201C}\(query)\u{201D}", secondary: nil,
                        hint: nil))
            }
        }
        if createsNotes && !query.isEmpty && !noteTitleKeys.contains(TitleKey.make(query)) {
            rows.append(
                OverlayRow(target: .createNote(query), title: "Create note '\(query)'", secondary: nil, hint: nil))
        }
        self.rows = rows
    }
}
