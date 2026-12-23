import Foundation
import HaloCore

/// The exact library item a local Graph is opened from.
public enum GraphFocus: Hashable, Sendable {
    case note(String)
    case meeting(String)
    case person(String)
    case company(String)

    public var origin: LibraryRoute {
        switch self {
        case .note(let id): .item(.note, id)
        case .meeting(let id): .item(.meeting, id)
        case .person(let id), .company(let id): .graphIdentity(id)
        }
    }
}

/// One navigation push keeps its identity when Graph replaces its protected view.
public struct LocalGraphRoute: Hashable, Sendable {
    public let id = UUID()
    public let focus: GraphFocus
    public let time: GraphTimeFilter
    /// A local route opened under the window’s During Lens follows its later changes.
    public let followsLens: Bool

    public init(focus: GraphFocus, time: GraphTimeFilter, followsLens: Bool = false) {
        self.focus = focus
        self.time = time
        self.followsLens = followsLens
    }

    public func isCurrent(in path: some BidirectionalCollection<LibraryRoute>) -> Bool {
        path.suffix(2).elementsEqual([focus.origin, .localGraph(self)])
    }
}

public struct LocalGraphCitation: Hashable, Sendable {
    public let route: LocalGraphRoute
    public let depth: Int
    public let evidenceID: String
    public let scope: GraphEvidenceScope
    public let time: GraphTimeFilter

    public init(
        route: LocalGraphRoute, depth: Int, evidenceID: String, scope: GraphEvidenceScope, time: GraphTimeFilter
    ) {
        self.route = route
        self.depth = depth
        self.evidenceID = evidenceID
        self.scope = scope
        self.time = time
    }
}

/// A route pushed onto the detail column's navigation stack (design.md D3).
public enum LibraryRoute: Hashable, Sendable {
    case item(ItemKind, String)
    case askChatList
    case localGraph(LocalGraphRoute)
    case localGraphCitation(LocalGraphCitation)
    case graphIdentity(String)
    case graphCitation(evidenceID: String, scope: GraphEvidenceScope, time: GraphTimeFilter)
    case askCitation(replyID: String, number: Int)
    case memory(String)
}

/// What the App may supply a view for (D3): an item, or a section's collection root. HaloUI never imports another
/// owner's types; the App answers with an `AnyView` or nil.
public enum LibraryItemRef: Hashable, Sendable {
    case item(ItemKind, String)
    case section(LibrarySection)
    /// Home's Overview (add-home-dashboard D3): a view of Home, not a section of its own.
    case homeOverview
    case localGraph(LocalGraphRoute)
    case localGraphCitation(LocalGraphCitation)
    case graphIdentity(String)
    case graphCitation(evidenceID: String, scope: GraphEvidenceScope, time: GraphTimeFilter)
    case askCitation(replyID: String, number: Int)
    case memory(String)
}

/// A sidebar row: a section, one folder, or one tag path.
public enum LibraryDestination: Hashable, Sendable {
    case section(LibrarySection)
    case folder(String)
    case tag(String)

    /// The section whose modes, kinds and copy apply.
    public var section: LibrarySection {
        switch self {
        case .section(let section): section
        case .folder: .folders
        case .tag: .tags
        }
    }
}

/// The sidebar footer (D2): the installed dictation model, or the way to get one. Both open Settings › Models.
public struct LibraryFooter: Equatable, Sendable {
    /// The installed speech model's display name, or nil when none is installed.
    public var modelName: String?

    public init(modelName: String? = nil) {
        self.modelName = modelName
    }

    public var title: String { modelName ?? "Get a speech model" }

    /// "On this Mac" under an installed model; nothing under the download line.
    public var subtitle: String? { modelName == nil ? nil : "On this Mac" }

    public var accessibilityLabel: String {
        modelName.map { "\($0), on this Mac. Opens Models settings." }
            ?? "Get a speech model. Opens Models settings."
    }
}

/// Home's header at the top of its Overview: the dictation key and this week's dictations and time spoken.
public struct HomeHeader: Equatable, Sendable {
    public static let instruction = "Hold to dictate in any app"
    public static let weekTitle = "This week"

    /// The available dictation key. A nil value means the selected chord is reserved by VoiceOver.
    public let keyName: String?
    /// "7 dictations · 31 min", the count and the total length spoken this week. The length carries its units,
    /// never the colon form, which reads as a clock time (add-home-dashboard D3).
    public let week: String
    public let accessibilityLabel: String

    public var instructionText: String {
        keyName == nil ? EmptyStateCopy.voiceOverDictationInstruction : Self.instruction
    }

    /// This calendar week's dictations among `dictations`, counted against `now`.
    public init(keyName: String?, dictations: [LibraryItem], calendar: Calendar, now: Date) {
        self.keyName = keyName
        let week = calendar.dateInterval(of: .weekOfYear, for: now)
        let thisWeek = dictations.filter { item in
            week.map { $0.start <= item.createdAt && item.createdAt < $0.end } ?? false
        }
        let milliseconds = thisWeek.reduce(0) { $0 + ($1.audioMilliseconds ?? 0) }
        let count = ItemKind.dictation.count(thisWeek.count)
        self.week = count + " \u{00B7} " + HomeFigures.duration(milliseconds, calendar: calendar)
        let instruction =
            keyName.map { "Hold \($0) to dictate in any app." }
            ?? EmptyStateCopy.voiceOverDictationInstruction
        accessibilityLabel =
            "\(instruction) This week: \(count), "
            + DictationsViewState.spokenDuration(milliseconds) + " spoken."
    }
}

public enum LibraryTrashTarget: Hashable, Sendable {
    case item(ItemKind)
    case person(revision: String)
    case company(revision: String)

    public var itemKind: ItemKind? {
        if case .item(let kind) = self { return kind }
        return nil
    }

    public var ownerRevision: String? {
        switch self {
        case .item: nil
        case .person(let revision), .company(let revision): revision
        }
    }

    public var usesPutBack: Bool { itemKind?.usesPutBack ?? true }

    public var title: String {
        switch self {
        case .item(let kind): kind.title
        case .person: "Person"
        case .company: "Company"
        }
    }

    public func rowID(_ id: String) -> String {
        switch self {
        case .item(let kind): LibraryWindowState.rowID(kind, id)
        case .person(let revision): "graph:person:\(revision.utf8.count):\(revision):\(id)"
        case .company(let revision): "graph:company:\(revision.utf8.count):\(revision):\(id)"
        }
    }
}

/// A trashed item as the Trash view lists it (mirrors `HaloData.TrashRow`).
public struct LibraryTrashItem: Equatable, Sendable {
    public var id: String
    public var target: LibraryTrashTarget
    public var kind: ItemKind? { target.itemKind }
    public var title: String
    public var trashedAt: Date
    public var eraseAt: Date

    public init(id: String, title: String, trashedAt: Date, eraseAt: Date, kind: ItemKind = .note) {
        self.init(id: id, title: title, trashedAt: trashedAt, eraseAt: eraseAt, target: .item(kind))
    }

    public init(id: String, title: String, trashedAt: Date, eraseAt: Date, target: LibraryTrashTarget) {
        self.id = id
        self.target = target
        self.title = title
        self.trashedAt = trashedAt
        self.eraseAt = eraseAt
    }
}

/// An organization sheet on the main window (D6). Built here and reachable only with Notes.
public enum LibrarySheet: Hashable, Sendable, Identifiable {
    case moveToFolder(noteIDs: [String])
    case tags(noteIDs: [String])
    case newFolder(parentID: String?)
    case renameFolder(id: String)
    case renameTag(id: String)

    public var id: Self { self }
}

/// The notice after a Move to Trash (add-trash-everywhere D7): "Moved to Trash" with Undo at the bottom of the
/// detail column for 8 seconds. `serial` tells one notice from the next with the same words, so a new delete
/// restarts the timer.
public struct LibraryUndoNotice: Equatable, Sendable {
    public static let duration: TimeInterval = 8
    public static let spoken = "Moved to Trash. Command-Z undoes it."

    /// What else Trash takes later, with Show (add-agent-memory D6).
    public struct Detail: Equatable, Sendable {
        public let text: String
        let show: @MainActor @Sendable () -> Void

        public init(_ text: String, show: @escaping @MainActor @Sendable () -> Void) {
            self.text = text
            self.show = show
        }

        public static func == (lhs: Detail, rhs: Detail) -> Bool { lhs.text == rhs.text }
    }

    public let text: String
    public let serial: Int
    public var detail: Detail?

    public init(text: String, serial: Int, detail: Detail? = nil) {
        self.text = text
        self.serial = serial
        self.detail = detail
    }

    /// "Moved to Trash" for one item, "Moved 3 dictations to Trash" or "Moved 4 items to Trash" for more.
    public static func movedToTrash(_ kinds: [ItemKind], serial: Int) -> LibraryUndoNotice {
        guard kinds.count > 1 else { return LibraryUndoNotice(text: "Moved to Trash", serial: serial) }
        let count = Set(kinds).count == 1 ? kinds[0].count(kinds.count) : "\(kinds.count) items"
        return LibraryUndoNotice(text: "Moved \(count) to Trash", serial: serial)
    }
}

/// A confirmation on the main window (D6, D13).
public enum LibraryAlert: Hashable, Sendable, Identifiable {
    case deleteFolder(id: String)
    case deleteTag(id: String)
    case deleteNow(id: String, kind: ItemKind = .note)
    case deleteGraphIdentityNow(rowID: String)
    case emptyTrash
    /// Delete Immediately…: the open chat, without Trash.
    case deleteChat(id: String, title: String)
    /// Delete Immediately… on library rows (kind-prefixed ids), wherever they are (add-trash-everywhere D5).
    case deleteImmediately(rowIDs: [String])
    public var id: Self { self }

    /// Confirmations ask first. This build's alerts are all confirmations.
    public var isNotice: Bool { false }
}

/// The words and buttons of a `LibraryAlert`. Undoable changes are not destructive-styled; Delete Now and Empty
/// Trash are, and say they cannot be undone.
public struct LibraryAlertCopy: Equatable, Sendable {
    public let title: String
    public let message: String?
    public let confirm: String
    public let isDestructive: Bool
}

/// A command the window cannot carry out itself; the App does.
public enum LibraryAppCommand: Equatable, Sendable {
    case openSettings
    case diagnostics
    case copyLastTranscript
    /// The switcher's create row: the note with this title, created when missing, opened (add-notes-editor D18).
    case createNote(title: String)
    /// Record Meeting (`stop` false) or Stop Recording Meeting (`stop` true), as the palette named it: each acts only
    /// in that state, so a row listed before the meeting changed never undoes it (add-notch-meetings D8).
    case meeting(stop: Bool)
    case newChat
    case quickAsk
    case stopAllReplies
    /// Open Ask with these words in the composer.
    case ask(String)
    /// A palette command the Calendar section carries out (add-calendar-views D20).
    case calendar(PaletteCommand)
}

/// A one-time notice at the bottom of the main window (add-calendar-views D2, D36): a sentence and at most one
/// action. It replaces any notice already showing.
public struct LibraryNotice: Equatable, Sendable, Identifiable {
    public enum Action: Equatable, Sendable {
        /// "Show Calendar": selects the Calendar section.
        case showCalendar
        /// "Back to Calendar": selects the Calendar section again after a chord left it.
        case backToCalendar

        public var title: String {
            switch self {
            case .showCalendar: "Show Calendar"
            case .backToCalendar: "Back to Calendar"
            }
        }
    }

    public static let calendarMoved = LibraryNotice(
        text: "Calendar has its own place in the sidebar.", action: .showCalendar)

    public let id: UUID
    public let text: String
    public let action: Action?

    public init(text: String, action: Action? = nil, id: UUID = UUID()) {
        self.id = id
        self.text = text
        self.action = action
    }

    public static func == (lhs: LibraryNotice, rhs: LibraryNotice) -> Bool {
        lhs.text == rhs.text && lhs.action == rhs.action
    }
}

/// Everything the main window draws, as one value (design.md D1). The App's model owns it and passes a binding;
/// views change navigation, selection and the Lens through the binding and ask for store work through
/// `LibraryActions`. Snapshots and tests build it directly with fixture data.
public struct LibraryWindowState: Equatable, Sendable {
    public var registry: LibrarySectionRegistry { didSet { refreshTimelineRail() } }
    public var snapshot: LibrarySnapshot { didSet { refreshTimelineRail() } }
    public var trash: [LibraryTrashItem]
    /// Number of Ask chats writing or waiting, supplied by the Ask owner.
    public var askWorkingCount = 0
    /// Names in notes and meetings that could mean two people and wait in the Inbox, supplied by its owner.
    public var inboxCount = 0
    /// What needs attention, from the one list the status menu reads, supplied by the App (add-home-dashboard D5).
    public var attention: [HomeOverviewState.AttentionRow] = []
    /// Since yesterday was hidden for today (add-home-dashboard D3).
    public var hidesYesterday = false
    public var load: LibraryLoadState
    /// The library could not open and its disk is nearly full: the unavailable state says so (QA RES-3).
    public var outOfSpace = false
    public var destination: LibraryDestination {
        didSet {
            if destination != oldValue { resetTimelinePosition() }
            refreshTimelineRail()
        }
    }
    /// The last mode per section; a missing entry is the section's default (D4).
    public var modes: [LibrarySection: LibraryViewMode]
    public var lens: Lens {
        didSet {
            if Self.railLens(lens) != Self.railLens(oldValue) { resetTimelinePosition() }
            refreshTimelineRail()
        }
    }
    public var isRangePickerOpen = false
    public var kinds: KindSelection {
        didSet {
            if kinds != oldValue { resetTimelinePosition() }
            refreshTimelineRail()
        }
    }
    public var path: [LibraryRoute]
    /// The matched version when the top chat was opened from a search result. This is not a saved version selection.
    public private(set) var askSearchVersionID: String?
    /// Selected row ids (`<kind>:<id>`), shared by Timeline, List and the results.
    public var selection: Set<String>
    public var listSort: ListSort
    /// Results for `lens.query`, or nil before the first answer for the current query.
    public var search: SearchResultsState?
    /// The operators the empty, focused search field lists (from `SearchQuery`, per visible kinds).
    public var searchHints: [String]
    /// Incremented to ask the toolbar search field for focus (Command-Shift-F, K9).
    public var focusSearchRequest: Int
    /// The open palette or switcher.
    public var overlay: CommandOverlayState.Mode?
    public var footer: LibraryFooter
    /// The key available for instruction, if VoiceOver does not reserve the configured chord.
    public var dictationKeyName: String?
    /// Home offers to teach Halo the person's words until they close it or do it (add-word-calibration D15).
    public var offersWordCalibration = false
    /// Dictation text by id (cleaned, else raw) for the read-only item view.
    public var texts: [String: String]
    /// Row ids whose time glyph shows the copied checkmark right now.
    public var copied: Set<String>
    public var hasLastTranscript: Bool
    public var copyLastTranscriptHint: String?
    /// The recorded Record Meeting chord as text ("⌥⌘R"), or nil when none is recorded.
    public var recordMeetingHint: String? = nil
    /// The registered Quick Ask chord, for the palette's Quick Ask row (nil while not registered).
    public var quickAskHint: String?
    public var sheet: LibrarySheet?
    public var alert: LibraryAlert?
    /// The Undo notice after a Move to Trash, or nil (add-trash-everywhere D7).
    public var trashNotice: LibraryUndoNotice? = nil

    /// The sidebar's Trash row: while Trash holds something, or while Trash itself is open so emptying it still
    /// shows "Trash is empty" until you leave (add-trash-everywhere D6).
    public var showsTrash: Bool {
        guard registry.shipped.contains(.trash) else { return false }
        if case .section(.trash) = destination { return true }
        return !trash.isEmpty
    }

    /// Selected notes and dictations in the library, as kind-prefixed row ids. Empty in Trash.
    public var selectedDeletableRowIDs: [String] {
        guard destination != .section(.trash) else { return [] }
        return orderedSelection.compactMap { route in
            guard case .item(let kind, let id) = route, kind == .note || kind == .dictation else { return nil }
            return Self.rowID(kind, id)
        }
    }
    public var calendar: Calendar { didSet { refreshTimelineRail() } }
    /// A fixed instant for fixtures and tests; nil is the clock.
    public var fixedNow: Date? { didSet { refreshTimelineRail() } }
    /// The window's clock (improve-timeline D13): the App moves it at each minute, on a day or clock change and on
    /// wake, so "Today", the now line and the gaps before it stay current. A stored value, so a tick notifies.
    public var clock: Date { didSet { refreshTimelineRail() } }
    /// Invalidates the window when the observed civil day changes. Reads do not use this as a clock.
    public var observedDay: Date?
    private var liveClock: LiveClock?

    /// How long a load draws nothing before skeleton rows (DESIGN.md: 300 ms).
    public var skeletonDelay: TimeInterval
    /// Sections whose root another change supplies through the window's `ownerView` (D3, D18): their items open in
    /// them, and the owner's root is the Timeline, inside the Lens range; List draws the library's table.
    public var ownedSections: Set<LibrarySection>
    /// The creation instants of the rows each owner's root lists, as the owner reports them, so the toolbar count
    /// is the count of rows shown (an owner can list fewer items than the library, for example while history is
    /// off).
    public var ownerRowDates: [LibrarySection: [Date]]
    /// The toolbar subtitle an owned section writes itself, such as Calendar's count for its period
    /// (add-calendar-views D3).
    public var ownerSubtitles: [LibrarySection: String] = [:]
    /// The subtitle of an owner that runs its own search (Calendar searches its events, not the library), while a
    /// query is active: "3 results", or "" while its first answer is pending.
    public var ownerSearchSubtitles: [LibrarySection: String] = [:]
    /// Settings › Advanced "Show how much Halo changed": a dictation row's fineness, as in the Dictations list.
    public var showFineness: Bool { didSet { refreshTimelineRail() } }
    /// The one-time notice at the window's bottom edge, or nil.
    public var notice: LibraryNotice?
    /// How many items the Timeline rail holds (improve-timeline D3): one page, grown by `loadOlderTimeline()`.
    public var timelinePageLimit: Int { didSet { refreshTimelineRail() } }
    /// Incremented to ask the Timeline to scroll the now line to the center (D9).
    public var scrollToNowRequest: Int
    /// The rail entry at the top of the list when an item was opened, restored after Back (D2); nil opens at now.
    public var timelineTopID: String?
    /// Halo is listening (later, recording): the now line is gold-ink only while this is true (D4).
    public var isLive: Bool
    /// System Settings › Accessibility › Reduce Motion, set by the App (D8).
    public var reduceMotion: Bool
    /// Dictation ids that arrived live in the last reload and draw in with motion (D13).
    public var arrivals: Set<String>
    /// The newest `createdAt` the Timeline has drawn in this run; rows after it draw in on the next visit (D8).
    public var railSeenThrough: Date?
    /// The Timeline as a chronological rail, rebuilt only when its inputs change (D3).
    public private(set) var timelineRail = TimelineRail()
    /// Incremented on each rail rebuild, so tests can prove what does not rebuild it.
    private(set) var railRevision = 0
    private var railKey: RailKey?
    private let timelineRowMemo = TimelineRowMemo()

    /// Everything the rail is built from (D3). The query is left out: while it is set the results show instead.
    private struct RailKey: Equatable, Sendable {
        let snapshot: LibrarySnapshot
        let registry: LibrarySectionRegistry
        let destination: LibraryDestination
        let lens: Lens
        let kinds: Set<ItemKind>
        let calendar: Calendar
        let showFineness: Bool
        let limit: Int
        let now: Date
    }

    public init(
        registry: LibrarySectionRegistry = .shipping, snapshot: LibrarySnapshot = .empty,
        trash: [LibraryTrashItem] = [], load: LibraryLoadState = .ready,
        destination: LibraryDestination = .section(.home), modes: [LibrarySection: LibraryViewMode] = [:],
        lens: Lens = .allTime, kinds: KindSelection = KindSelection(), path: [LibraryRoute] = [],
        selection: Set<String> = [], listSort: ListSort = ListSort(),
        search: SearchResultsState? = nil, searchHints: [String] = [], focusSearchRequest: Int = 0,
        overlay: CommandOverlayState.Mode? = nil, footer: LibraryFooter = LibraryFooter(),
        dictationKeyName: String? = "Fn", texts: [String: String] = [:], copied: Set<String> = [],
        hasLastTranscript: Bool = false, copyLastTranscriptHint: String? = nil, sheet: LibrarySheet? = nil,
        alert: LibraryAlert? = nil, calendar: Calendar = .current, fixedNow: Date? = nil,
        skeletonDelay: TimeInterval = LibraryLoadState.skeletonDelay, ownedSections: Set<LibrarySection> = [],
        ownerRowDates: [LibrarySection: [Date]] = [:], showFineness: Bool = true,
        timelinePageLimit: Int = TimelineRail.pageSize, scrollToNowRequest: Int = 0, timelineTopID: String? = nil,
        isLive: Bool = false, reduceMotion: Bool = false, arrivals: Set<String> = [], railSeenThrough: Date? = nil,
        clock: Date = Date()
    ) {
        self.registry = registry
        self.snapshot = snapshot
        self.trash = trash
        self.load = load
        self.destination = destination
        self.modes = modes
        self.lens = lens
        self.kinds = kinds
        self.path = path
        self.selection = selection
        self.listSort = listSort
        self.search = search
        self.searchHints = searchHints
        self.focusSearchRequest = focusSearchRequest
        self.overlay = overlay
        self.footer = footer
        self.dictationKeyName = dictationKeyName
        self.texts = texts
        self.copied = copied
        self.hasLastTranscript = hasLastTranscript
        self.copyLastTranscriptHint = copyLastTranscriptHint
        self.sheet = sheet
        self.alert = alert
        self.calendar = calendar
        self.fixedNow = fixedNow
        self.skeletonDelay = skeletonDelay
        self.ownedSections = ownedSections
        self.ownerRowDates = ownerRowDates
        self.showFineness = showFineness
        self.timelinePageLimit = timelinePageLimit
        self.scrollToNowRequest = scrollToNowRequest
        self.timelineTopID = timelineTopID
        self.isLive = isLive
        self.reduceMotion = reduceMotion
        self.arrivals = arrivals
        self.railSeenThrough = railSeenThrough
        self.clock = clock
        refreshTimelineRail()
    }

    private final class LiveClock: Equatable, Sendable {
        let now: @Sendable () -> Date

        init(_ now: @escaping @Sendable () -> Date) { self.now = now }

        static func == (lhs: LiveClock, rhs: LiveClock) -> Bool { lhs === rhs }
    }

    /// Installs the live time source. `fixedNow` still overrides it for fixtures.
    public mutating func useLiveClock(_ now: @escaping @Sendable () -> Date) {
        liveClock = LiveClock(now)
    }

    var clockNow: @Sendable () -> Date {
        if let fixedNow { return { fixedNow } }
        if let liveClock { return liveClock.now }
        let clock = clock
        return { clock }
    }

    public var now: Date { clockNow() }

    public var section: LibrarySection { destination.section }

    // MARK: Modes

    /// The modes the current destination offers (DESIGN.md: Dictations has Timeline and List, as Notes does). An
    /// owned section's Timeline is the owner's root (D3, D18).
    public var availableModes: [LibraryViewMode] {
        LibraryViewMode.modes(for: section)
    }

    public func mode(for section: LibrarySection) -> LibraryViewMode {
        guard let mode = modes[section], LibraryViewMode.modes(for: section).contains(mode) else {
            return LibraryViewMode.defaultMode(for: section)
        }
        return mode
    }

    public var mode: LibraryViewMode { mode(for: section) }

    /// Sets the current section's mode when it applies there (a View menu item for another mode is disabled).
    public mutating func setMode(_ mode: LibraryViewMode) {
        guard availableModes.contains(mode) else { return }
        modes[section] = mode
    }

    /// Overview's way to the Timeline: everything, at now. A range, a tag or a kind left on the Timeline would hide
    /// the very items the Overview counted (add-home-dashboard D3).
    mutating func showWholeTimeline() {
        lens = Lens(query: lens.query)
        kinds.choose(.all, in: section)
        resetTimelinePosition()
        setMode(.timeline)
    }

    // MARK: Navigation

    /// A sidebar choice: the stack returns to its root, the selection clears and an open overlay closes.
    public mutating func select(_ destination: LibraryDestination) {
        guard destination != self.destination else {
            path = []
            askSearchVersionID = nil
            return
        }
        self.destination = destination
        path = []
        askSearchVersionID = nil
        selection = []
        overlay = nil
    }

    public var canGoBack: Bool { !path.isEmpty }

    /// The path the library's own navigation stack reads and writes. When the selection moves to Ask, the split view
    /// pops the stack it is replacing after the update; that write would erase the chat `open` just pushed, so it is
    /// dropped while Ask owns the section (Ask routes inside its owner).
    var libraryStackPath: [LibraryRoute] {
        get { path }
        set {
            guard !(destination == .section(.ask) && ownedSections.contains(.ask)) else { return }
            path = newValue
        }
    }

    /// View › Back: pops one route. The collection keeps its selection.
    public mutating func back() {
        guard !path.isEmpty else { return }
        path.removeLast()
        askSearchVersionID = nil
    }

    /// Pushes `route`. An item whose section has an owner opens in that section, over the owner's root, from
    /// anywhere else, so Back returns to that section (D18). Collection rows can keep their own root via `openRow`.
    public mutating func open(_ route: LibraryRoute) {
        if case .graphIdentity = route, !ownedSections.contains(.people) { return }
        if case .memory = route, !ownedSections.contains(.memory) { return }
        if case .localGraph(let local) = route,
            !ownedSections.contains(.graph) || path.last != local.focus.origin
        {
            return
        }
        if case .localGraphCitation(let citation) = route,
            !ownedSections.contains(.graph) || !citation.route.isCurrent(in: path)
        {
            return
        }
        let ownerSection: LibrarySection? =
            switch route {
            case .item(let kind, _): kind.section
            case .graphIdentity: .people
            case .memory: .memory
            case .askChatList, .askCitation, .graphCitation, .localGraph, .localGraphCitation: nil
            }
        if let ownerSection, ownedSections.contains(ownerSection), destination != .section(ownerSection) {
            // The rail position the view recorded before opening survives the section change (D2).
            let top = timelineTopID
            select(.section(ownerSection))
            timelineTopID = top
        }
        path.append(route)
        askSearchVersionID = nil
    }

    /// Ask owns chat routes. Other search results and eligible Home collections stay mounted under the detail.
    mutating func openRow(_ route: LibraryRoute) {
        guard path.isEmpty else { return }
        if showsSearchResults, case .item(.chat, let id) = route {
            let versionID = search?.groups.first { $0.kind == .chat }?.rows.first { $0.itemID == id }?.versionID
            open(route)
            askSearchVersionID = versionID
            return
        }
        let keepsHome =
            if case .item(.dictation, _) = route { destination == .section(.home) && mode != .calendar } else { false }
        if isSearching || keepsHome {
            path.append(route)
            return
        }
        open(route)
    }

    // MARK: What the collection shows

    /// The current destination's items as a view state: a folder lists its own notes, a tag its notes and those
    /// of descendants (through the Lens).
    public var viewState: LibraryViewState {
        var scoped = snapshot
        if case .folder(let id) = destination {
            scoped.notes = snapshot.notes.filter { $0.folderID == id }
        }
        return LibraryViewState(section: section, snapshot: scoped, registry: registry, showFineness: showFineness)
    }

    /// The window's Lens plus the destination's own tag.
    public var effectiveLens: Lens {
        effectiveLens(at: now)
    }

    private func effectiveLens(at now: Date) -> Lens {
        var lens = lens
        if let preset = lens.rangePreset { lens.range = preset.interval(now: now, calendar: calendar) }
        if case .tag(let path) = destination { lens.tagPaths.insert(path) }
        return lens
    }

    /// Dots use the current section, kinds and tags but are not restricted to the old Lens range.
    public func daysWithItems(in interval: DateInterval) -> Set<Date> {
        var filter = effectiveLens
        filter.range = interval
        let calendar = Calendar.gregorian(matching: calendar)
        return Set(viewState.filtered(lens: filter, kinds: currentKinds).map { calendar.startOfDay(for: $0.createdAt) })
    }

    var rangeOption: LensRangeOption { LensRangeOption.option(for: lens, now: now, calendar: calendar) }

    func rangeTitle(for option: LensRangeOption) -> String {
        guard option == .custom, let range = lens.range else { return option.title }
        return DateEntryFormat.rangeWords(range, calendar: calendar, now: now)
    }

    var rangePickerState: DatePickerState {
        // The range initializer supplies DateDefaults.rangeOpening and uses the recent preference.
        let now = fixedNow ?? calendar.startOfDay(for: now)
        return DatePickerState(range: effectiveLens(at: now).range, now: now, calendar: calendar)
    }

    mutating func applyPickerRange(_ range: DateInterval, preset: DateRangePreset?) {
        let now = now
        if let preset {
            // A chip can close just as the day changes. Keep the days it selected rather than moving
            // them at commit, and do not substitute a different preset for the one the user chose.
            if preset.interval(now: now, calendar: calendar) == range {
                chooseLensRangePreset(preset)
            } else {
                lens.range = range
            }
            return
        }
        let existing = lens.rangePreset
        // An unchanged range can match two presets today that will mean different days tomorrow.
        let matching =
            existing?.interval(now: now, calendar: calendar) == range
            ? existing
            : LensRangeOption.option(for: range, now: now, calendar: calendar).preset
        if let preset = matching {
            chooseLensRangePreset(preset)
        } else {
            lens.range = range
        }
    }

    mutating func chooseLensRangePreset(_ preset: DateRangePreset?) {
        lens.range = nil
        lens.rangePreset = preset
    }

    public var currentKinds: Set<ItemKind> { kinds.kinds(in: section, registry: registry) }

    /// Home searches chats too when no specific kind is selected, without listing them on its Timeline.
    public var searchKinds: Set<ItemKind> {
        if section == .home, kinds.option(in: .home, registry: registry) == .all {
            return registry.visibleKinds
        }
        return currentKinds
    }

    public var content: CollectionContent {
        if case .tag = destination {
            // A tag lists only notes carrying it, so "no items" is the tag's empty state, not a filter.
            var bare = Lens.allTime
            bare.tagPaths = effectiveLens.tagPaths
            if viewState.filtered(lens: bare, kinds: currentKinds).isEmpty { return .libraryEmpty }
        }
        return viewState.content(lens: effectiveLens, kinds: currentKinds, calendar: calendar, now: now)
    }

    /// The library-empty copy for the destination.
    public var emptyCopy: EmptyStateCopy {
        switch destination {
        case .folder(let id):
            return .folder(named: snapshot.folders.first { $0.id == id }?.name ?? "this folder")
        case .tag(let path):
            return .tag(path)
        case .section(let section):
            return .section(section, registry: registry, keyName: dictationKeyName)
        }
    }

    /// What the collection column draws `elapsed` seconds into a load (D20).
    public func body(elapsed: TimeInterval) -> LibraryBody {
        if load == .loading { return elapsed >= skeletonDelay ? .skeleton : .blank }
        return LibraryBody.resolve(
            load: load, elapsed: elapsed, content: content, empty: emptyCopy, registry: registry,
            outOfSpace: outOfSpace)
    }

    // MARK: Timeline rail

    /// The Lens as the rail reads it: the effective range and tags, without the query.
    private static func railLens(_ lens: Lens) -> Lens {
        var lens = lens
        lens.query = ""
        return lens
    }

    /// Rebuilds `timelineRail` when one of its inputs changed (D3); otherwise does nothing.
    private mutating func refreshTimelineRail() {
        // The stored clock, not a live read: the rail rebuilds on a tick, never on each state change.
        let now = fixedNow ?? clock
        let lens = Self.railLens(effectiveLens(at: now))
        let key = RailKey(
            snapshot: snapshot, registry: registry, destination: destination, lens: lens, kinds: currentKinds,
            calendar: calendar, showFineness: showFineness, limit: timelinePageLimit, now: now)
        guard key != railKey else { return }
        railKey = key
        timelineRail = viewState.rail(
            lens: lens, kinds: key.kinds, calendar: calendar, now: now, limit: timelinePageLimit,
            memo: timelineRowMemo)
        railRevision += 1
    }

    /// A new section, Lens or kinds starts the rail at one page, opened at now.
    private mutating func resetTimelinePosition() {
        timelinePageLimit = TimelineRail.pageSize
        timelineTopID = nil
    }

    /// Adds one page of older items to the rail when any remain (D3). The page grows from the rows shown, not from
    /// the last limit: a page cut back to a whole day can already hold more rows than its limit, and growing the
    /// limit alone could then land in that same day and add nothing.
    public mutating func loadOlderTimeline() {
        guard timelineRail.hasOlder else { return }
        timelinePageLimit = max(timelinePageLimit, timelineRail.rowIDs.count) + TimelineRail.pageSize
    }

    /// Now, in the Lens bar and the palette: scrolls the now line back to the center (D9).
    public mutating func scrollTimelineToNow() {
        scrollToNowRequest += 1
        timelineTopID = nil
    }

    /// The window draws a rail with the now line (D9): Timeline, not searching, a library-owned root with items,
    /// and a Lens range that contains now. Otherwise neither Now nor Scroll to Now is offered.
    public var timelineShowsNow: Bool {
        mode == .timeline && !isSearching && !ownedSections.contains(section) && body(elapsed: .infinity) == .items
            && timelineRail.containsNow
    }

    /// Home's root is its Overview: the mode is chosen, no query is active and the library could be read. The
    /// detail root draws it before the collection, so a Lens range left on the Timeline never hides it. A pushed
    /// item does not change the answer: the Overview stays the root under it, so Back returns to it and the Timeline
    /// is never mounted behind a meeting opened from here.
    public var showsHomeOverview: Bool {
        section == .home && mode == .overview && !showsSearchResults && load == .ready
    }

    public var listRows: [ListRow] {
        viewState.list(lens: effectiveLens, kinds: currentKinds, sort: listSort, calendar: calendar)
    }

    public var trashRows: [TrashRowState] {
        trash.sorted { $0.trashedAt > $1.trashedAt }
            .map {
                TrashRowState(
                    id: $0.id, title: $0.title, trashedAt: $0.trashedAt, eraseAt: $0.eraseAt, now: now,
                    calendar: calendar, target: $0.target)
            }
    }

    func canConfirm(_ captured: LibraryAlert) -> Bool {
        switch captured {
        case .deleteGraphIdentityNow(let rowID): alert == captured && graphTrashItem(rowID: rowID) != nil
        case .emptyTrash: alert == captured && allowsEmptyTrash
        default: true
        }
    }

    func graphTrashItem(rowID: String) -> LibraryTrashItem? {
        trash.first { $0.target.ownerRevision != nil && $0.target.rowID($0.id) == rowID }
    }

    /// Empty Trash is offered whenever Trash holds anything.
    public var allowsEmptyTrash: Bool { !trash.isEmpty }

    /// Trash counted by kind in sidebar order: "3 chats", "1 note and 2 chats", "2 chats, 1 note and 4 dictations".
    var trashCount: String {
        let parts = Self.trashCounts(trash)
        guard let last = parts.last else { return "0 items" }
        return parts.count == 1 ? last : parts.dropLast().joined(separator: ", ") + " and " + last
    }

    private static func trashCounts(_ trash: [LibraryTrashItem]) -> [String] {
        var parts = ItemKind.allCases.compactMap { kind -> String? in
            let count = trash.filter { $0.kind == kind }.count
            return count > 0 ? kind.count(count) : nil
        }
        var people = 0
        var companies = 0
        for row in trash {
            switch row.target {
            case .item: continue
            case .person: people += 1
            case .company: companies += 1
            }
        }
        if people > 0 { parts.append(people == 1 ? "1 person" : "\(people) people") }
        if companies > 0 { parts.append(companies == 1 ? "1 company" : "\(companies) companies") }
        return parts
    }

    func restorableTrashRows(in selection: Set<String>) -> [TrashRowState] {
        let rows = trashRows.filter { selection.contains($0.id) }
        // A chat is put back alone; notes and meetings restore together (add-meeting-capture D16).
        return rows.count == 1 || !rows.contains { $0.kind == .chat } ? rows : []
    }

    /// Home's header, at the top of Home's Overview when this build shows dictations; nil elsewhere. The Overview
    /// has no Lens and no kinds menu, so neither narrows what the week's figures describe (add-home-dashboard D3).
    public var homeHeader: HomeHeader? {
        guard section == .home, mode == .overview, registry.visibleKinds.contains(.dictation) else {
            return nil
        }
        return HomeHeader(
            keyName: dictationKeyName, dictations: snapshot.items(of: [.dictation]), calendar: calendar, now: now)
    }

    /// Home's Overview from what the window holds: the keycap line, the attention list, today's and yesterday's
    /// figures and the latest items. The App's owner view passes what only it knows, the live meeting, the action
    /// items it streams and whether the calendar has a line (add-home-dashboard D4).
    public func homeOverview(
        liveMeeting: HomeOverviewState.LiveMeeting? = nil, actions: [ActionItemsViewState.Row] = [],
        hasCalendarLine: Bool = false
    ) -> HomeOverviewState {
        HomeOverviewState.make(
            snapshot: snapshot, registry: registry, header: homeOverviewHeader,
            offersTeachWords: offersWordCalibration, attention: attention, liveMeeting: liveMeeting,
            hasCalendarLine: hasCalendarLine, actions: actions, yesterdayHidden: hidesYesterday, now: now,
            calendar: calendar)
    }

    /// The keycap line Overview draws, whatever the section: the owner builds the page before the window moves.
    public var homeOverviewHeader: HomeHeader {
        homeHeader
            ?? HomeHeader(keyName: dictationKeyName, dictations: snapshot.dictations, calendar: calendar, now: now)
    }

    /// The toolbar subtitle: how many items the collection shows ("12 dictations", "30 items"), or while a query is
    /// active how many matches it found ("2 results", "2 results, 3 similar", "No matches, 3 similar"; short enough for
    /// the narrowest window). Nothing while the library loads, cannot be read, or the query waits for its first answer,
    /// when there is no count to give, and nothing over an empty collection, whose heading already says so. An owner's
    /// root counts the rows the owner reports, inside the Lens range.
    public var subtitle: String {
        // The Overview is one day's page, not a count of rows: it names the day, and like every collection says
        // nothing over an empty library (add-home-dashboard D3).
        if path.isEmpty, !isSearching, showsHomeOverview {
            let empty = snapshot.items(of: registry.kinds(in: .home)).isEmpty
            return empty ? "" : LibraryFormat.dayLabel(now, calendar: calendar)
        }
        // An owner that counts its own period (Calendar: "14 events this week") reports the whole line.
        if path.isEmpty, !isSearching, ownedSections.contains(section), let text = ownerSubtitles[section] {
            return text
        }
        if path.isEmpty, isSearching, let text = ownerSearchSubtitles[section] { return text }
        guard load == .ready else { return "" }
        if isSearching {
            guard let search else { return "" }
            let locale = calendar.locale ?? .current
            let count = search.total.formatted(.number.locale(locale))
            let results = search.total == 1 ? "1 result" : "\(count) results"
            guard !search.similar.isEmpty else { return results }
            let similar = "\(search.similar.count.formatted(.number.locale(locale))) similar"
            return search.total == 0 ? "No matches, \(similar)" : "\(results), \(similar)"
        }
        let kinds = currentKinds
        let count: Int
        if case .section(.trash) = destination {
            count = trash.count
        } else if ownedSections.contains(section), mode == .timeline, let dates = ownerRowDates[section] {
            count =
                effectiveLens.range.map { range in dates.filter { range.start <= $0 && $0 < range.end }.count }
                ?? dates.count
        } else {
            count = viewState.filtered(lens: effectiveLens, kinds: kinds).count
        }
        guard count > 0 else { return "" }
        if case .section(.trash) = destination {
            return Self.trashCount(trash)
        }
        if kinds.count == 1, let kind = kinds.first { return kind.count(count) }
        return "\(count) \(count == 1 ? "item" : "items")"
    }

    /// The toolbar title: the section, folder or tag.
    public var title: String {
        switch destination {
        case .section(let section): section.title
        case .folder(let id): snapshot.folders.first { $0.id == id }?.name ?? LibrarySection.folders.title
        case .tag(let path): "#" + path
        }
    }

    /// The query is searched whenever it holds more than spaces.
    public var isSearching: Bool { !lens.query.trimmingCharacters(in: .whitespaces).isEmpty }

    /// The detail root draws the results: a query is active and the library could be read. A library that could not
    /// open shows why, with Try Again, even while a query is typed (D20).
    public var showsSearchResults: Bool {
        isSearching && load != .unavailable && !showsOwnedChat
    }

    var showsOwnedChat: Bool {
        guard section == .ask, ownedSections.contains(.ask), case .item(.chat, _)? = path.last else { return false }
        return true
    }

    // MARK: Items and selection

    /// Every item of the snapshot by route, for the item view and the overlay.
    public func item(_ kind: ItemKind, _ id: String) -> LibraryItem? {
        snapshot.items(of: [kind]).first { $0.id == id }
    }

    /// The selected rows as routes, in the order the current collection draws them.
    public var orderedSelection: [LibraryRoute] {
        visibleRowIDs.filter(selection.contains).compactMap(Self.route(rowID:))
    }

    /// Selected dictation ids in row order (Copy, D3).
    public var selectedDictationIDs: [String] {
        copyableDictationIDs(in: orderedSelection)
    }

    func copyableDictationIDs(in routes: [LibraryRoute]) -> [String] {
        let available = Set(snapshot.dictations.lazy.filter(\.hasCopyText).map(\.id))
        return routes.compactMap { route in
            guard case .item(.dictation, let id) = route, available.contains(id) else { return nil }
            return id
        }
    }

    /// "3 notes", "1 meeting", or "4 items" when Trash holds both kinds.
    static func trashCount(_ trash: [LibraryTrashItem]) -> String {
        let parts = trashCounts(trash)
        if parts.count == 1, let part = parts.first { return part }
        return "\(trash.count) \(trash.count == 1 ? "item" : "items")"
    }

    /// Kind-prefixed identifiers of selected Trash rows in display order.
    public var selectedTrashIDs: [String] {
        trashRows.filter { selection.contains($0.id) }.map(\.id)
    }

    /// Selected note ids in row order (the organization actions, Notes only).
    public var selectedNoteIDs: [String] {
        orderedSelection.compactMap { route in
            guard case .item(.note, let id) = route else { return nil }
            return id
        }
    }

    /// The open chat takes precedence over a selection in the collection underneath it.
    public var trashableChatIDs: [String] {
        if let route = path.last {
            if case .item(.chat, let id) = route { return [id] }
            return []
        }
        return orderedSelection.compactMap { route in
            guard case .item(.chat, let id) = route else { return nil }
            return id
        }
    }

    /// Row ids in drawing order for the current mode, or for the results while searching.
    public var visibleRowIDs: [String] {
        if isSearching {
            guard let search else { return [] }
            // Results from the Overview are drawn as a timeline, so the arrow keys follow what is drawn (D3).
            let found =
                resultsAsTimeline
                ? search.days(calendar: calendar, now: now).flatMap { $0.rows.map(\.id) }
                : search.groups.flatMap { $0.rows.map(\.id) }
            return found + search.similar.map(\.id)
        }
        switch mode {
        // The Overview has no list: Select All, Copy and Move to Trash act on nothing there.
        case .overview: return []
        case .list: return listRows.map(\.id)
        default: return timelineRail.rowIDs
        }
    }

    /// Search results are grouped as a table only in List; every other mode, the Overview included, draws them as a
    /// timeline (D3, D9).
    public var resultsAsTimeline: Bool { mode != .list }

    /// `<kind>:<id>` back to a route.
    public static func route(rowID: String) -> LibraryRoute? {
        guard let colon = rowID.firstIndex(of: ":"), let kind = ItemKind(rawValue: String(rowID[..<colon])) else {
            return nil
        }
        return .item(kind, String(rowID[rowID.index(after: colon)...]))
    }

    public static func rowID(_ kind: ItemKind, _ id: String) -> String { "\(kind.rawValue):\(id)" }

    // MARK: Palette

    public var paletteContext: PaletteContext {
        PaletteContext(
            registry: registry, section: section, mode: mode, availableModes: availableModes,
            hasLastTranscript: hasLastTranscript,
            copyLastTranscriptHint: copyLastTranscriptHint, askWorking: askWorkingCount > 0,
            quickAskHint: quickAskHint, canScrollToNow: timelineShowsNow, meetingOpen: meetingOpen,
            recordMeetingHint: recordMeetingHint)
    }

    /// A meeting records or is paused: Record reads Stop Recording.
    public var meetingOpen: Bool {
        snapshot.meetings.contains { $0.meetingPhase == .recording || $0.meetingPhase == .paused }
    }

    /// Runs an overlay row's target. Window changes apply here; the App's part is returned. An item target pushes
    /// its route (the view only offers it when an item view exists).
    public mutating func run(_ target: OverlayRow.Target) -> LibraryAppCommand? {
        overlay = nil
        switch target {
        case .command(let command):
            switch command {
            case .goTo(let section): select(.section(section))
            case .viewAs(let mode): setMode(mode)
            case .searchLibrary: focusSearchRequest += 1
            case .showTrash: select(.section(.trash))
            case .newFolder: sheet = .newFolder(parentID: nil)
            case .previousPeriod, .nextPeriod, .today, .calendarView, .goToDate: return .calendar(command)
            case .scrollToNow: scrollTimelineToNow()
            case .openSettings: return .openSettings
            case .diagnostics: return .diagnostics
            case .copyLastTranscript: return .copyLastTranscript
            case .recordMeeting: return .meeting(stop: false)
            case .stopRecording: return .meeting(stop: true)
            case .newChat: return .newChat
            case .quickAsk: return .quickAsk
            case .stopAllReplies: return .stopAllReplies
            }
        case .item(let kind, let id):
            open(.item(kind, id))
        case .folder(let id):
            select(.folder(id))
        case .tag(let path):
            select(.tag(path))
        case .search(let text):
            path = []
            lens.query = text
        case .createNote(let title):
            return .createNote(title: title)
        case .ask(let text):
            return .ask(text)
        }
        return nil
    }

    // MARK: Alerts

    public func copy(for alert: LibraryAlert) -> LibraryAlertCopy {
        switch alert {
        case .deleteFolder(let id):
            let folder = snapshot.folders.first { $0.id == id }
            let parent = folder?.parentID.flatMap { parentID in snapshot.folders.first { $0.id == parentID } }
            let destination = parent.map { "'\($0.name)'" } ?? "the top level"
            return LibraryAlertCopy(
                title: "Delete the folder '\(folder?.name ?? "")'?", message: "Its notes move to \(destination).",
                confirm: "Delete", isDestructive: false)
        case .deleteTag(let id):
            let tag = snapshot.tags.first { $0.id == id }
            let count = tag?.noteCount ?? 0
            return LibraryAlertCopy(
                title: "Remove the tag '\(tag?.path ?? "")' from \(ItemKind.note.count(count))?", message: nil,
                confirm: "Remove", isDestructive: false)
        case .deleteGraphIdentityNow(let rowID):
            let noun = graphTrashItem(rowID: rowID)?.target.title.lowercased() ?? "item"
            return LibraryAlertCopy(
                title: "Delete this \(noun) now?",
                message: "This can't be undone.", confirm: "Delete Now", isDestructive: true)
        case .deleteNow(let id, let kind):
            let title = trash.first { $0.id == id && $0.kind == kind }?.title ?? ""
            let heading = kind == .dictation ? "Delete this dictation now?" : "Delete '\(title)' now?"
            let message =
                kind == .chat
                ? "This deletes the chat, its messages, replies and unshared attachments. This can't be undone."
                : "This can't be undone."
            return LibraryAlertCopy(
                title: heading, message: message, confirm: "Delete Now",
                isDestructive: true)
        case .emptyTrash:
            let chats = trash.filter { $0.kind == .chat }.count
            let lost =
                switch chats {
                case 0: ""
                case 1: "This deletes the chat, its messages, replies and unshared attachments. "
                default: "This deletes the chats, their messages, replies and unshared attachments. "
                }
            return LibraryAlertCopy(
                title: "Erase \(trashCount) now?", message: lost + "This can't be undone.",
                confirm: "Empty Trash", isDestructive: true)
        case .deleteChat(_, let title):
            return LibraryAlertCopy(
                title: "Delete “\(title)” immediately?",
                message: "All messages, versions, replies, and attachments in this chat will be removed. "
                    + "This cannot be undone.",
                confirm: "Delete Immediately", isDestructive: true)
        case .deleteImmediately(let rowIDs):
            return Self.deleteImmediatelyCopy(rowIDs: rowIDs, snapshot: snapshot)
        }
    }

    /// Delete Immediately… (add-trash-everywhere D5): it never goes to Trash, so the words say what is erased.
    static func deleteImmediatelyCopy(rowIDs: [String], snapshot: LibrarySnapshot) -> LibraryAlertCopy {
        let routes = rowIDs.compactMap(route(rowID:))
        let kinds = routes.map { route -> ItemKind in
            if case .item(let kind, _) = route { return kind }
            return .note
        }
        let title: String
        let message: String
        if !kinds.isEmpty, kinds.allSatisfy({ $0 == .dictation }) {
            title =
                kinds.count == 1
                ? "Delete this dictation immediately?" : "Delete \(kinds.count) dictations immediately?"
            message =
                kinds.count == 1
                ? "Its text, its audio and its search entries are erased from this Mac now. This can't be undone."
                : "Their text, their audio and their search entries are erased from this Mac now. This can't be undone."
        } else if kinds.count == 1, case .item(.note, let id) = routes[0] {
            let name = snapshot.notes.first { $0.id == id }?.title ?? "Note"
            title = "Delete '\(name)' immediately?"
            message = "The note and its history are erased from this Mac now. This can't be undone."
        } else if kinds.allSatisfy({ $0 == .note }) {
            title = "Delete \(kinds.count) notes immediately?"
            message = "The notes and their history are erased from this Mac now. This can't be undone."
        } else {
            title = "Delete \(kinds.count) items immediately?"
            message = "They are erased from this Mac now, with their audio and history. This can't be undone."
        }
        return LibraryAlertCopy(title: title, message: message, confirm: "Delete Immediately", isDestructive: true)
    }
}
