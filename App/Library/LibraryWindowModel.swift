import AppKit
import HaloCore
import HaloData
import HaloModels
import HaloPlatform
import HaloUI
import Observation
import SwiftUI

/// The search the model runs (design.md D1): the store's `searchLibrary` by default. Hosted tests inject one to
/// drive out-of-order completions.
typealias LibrarySearch =
    @Sendable (SearchQuery, Set<SearchScope>, DateInterval?, Calendar) async throws -> SearchResults

/// A main window command from the menus (D14). `AppDelegate` opens the window and forwards it here.
enum LibraryMenuCommand: Equatable {
    case section(LibrarySection)
    case mode(LibraryViewMode)
    case back
    case palette
    case search
    case openQuickly
    case newFolder
    case moveToTrash
    case deleteImmediately
}

/// The main window's live state (design.md D1, D3, D9, D12, D20): the only object that calls `LocalStore` for the
/// library. It loads rows, previews, folders, tags and Trash, runs search with cancellation and a generation check,
/// copies dictations, writes organization and Trash changes, and registers their Undo with the window.
@MainActor @Observable
final class LibraryWindowModel {
    /// The App's part of the window's commands.
    struct Host {
        var postOutcome: @MainActor (NoticeCatalog.LibraryOutcome) -> Void = { _ in }
        /// Settings on a tab ("Models", "Dictation"), or on its current tab for nil.
        var openSettings: @MainActor (String?) -> Void = { _ in }
        var showDiagnostics: @MainActor () -> Void = {}
        var copyLastTranscript: @MainActor () -> Void = {}
        /// The palette's Ask rows (add-ask D16).
        var newAskChat: @MainActor () -> Void = {}
        var quickAsk: @MainActor () -> Void = {}
        var stopAllAskReplies: @MainActor () -> Void = {}
        var askHalo: @MainActor (String) -> Void = { _ in }
        /// Remember… on chosen words (add-agent-memory D4).
        var remember: @MainActor (MemoryRequest) -> Void = { _ in }
        /// A chat (every chat for nil) went to Trash or was erased, so Quick Ask lets go of it.
        var chatRemoved: @MainActor (String?) -> Void = { _ in }
        /// Delete All Chats… moved this many chats to Trash; the toast offers their Undo.
        var allChatsTrashed: @MainActor (_ count: Int, _ undo: @escaping @MainActor () -> Bool) -> Void = { _, _ in }
        /// That Undo started, from the toast or ⌘Z.
        var allChatsUndone: @MainActor () -> Void = {}
        /// Showing Dictations by any path, the sidebar included (add-dictation-history D4: the one rule that clears
        /// the recovered flag).
        var dictationsShown: @MainActor () -> Void = {}
        /// Try Again opened the store that failed at launch, so the App can hand it to dictation history.
        var storeReopened: @MainActor () -> Void = {}
        /// A palette command the Calendar section carries out (add-calendar-views D20).
        var calendarCommand: @MainActor (PaletteCommand) -> Void = { _ in }
        /// New Note in a folder, or in no folder (add-notes-editor D18).
        var newNote: @MainActor (_ folderID: String?) -> Void = { _ in }
        /// The switcher's "Create note": the note with this title, created when missing, opened (D18).
        var createNote: @MainActor (_ title: String) -> Void = { _ in }
        /// Record Now, the toolbar's Record or Stop Recording, and the palette (add-meeting-capture D16): `stop` is
        /// what the control showed, and the App acts only in that state (add-notch-meetings D8).
        var recordMeeting: @MainActor (_ stop: Bool) -> Void = { _ in }
        /// The dictation selected in the Dictations section, for menu commands aimed at it.
        var dictationsSelection: @MainActor (DateInterval?) -> String? = { _ in nil }
        var eraseDictation: (@MainActor @Sendable (String) async -> Void)?
        /// A dictation moved to or left Trash, so the Dictations list reads again.
        var dictationsChanged: @MainActor () -> Void = {}
        /// Trash put back, Delete Now or Empty Trash changed dictionary or snippet rows.
        var personalizationChanged: @MainActor () -> Void = {}
        /// Home's Teach Halo offer: start it, or never offer it again (add-word-calibration D15).
        var teachWords: @MainActor () -> Void = {}
        var dismissTeachWords: @MainActor () -> Void = {}
        var postToast: @MainActor (NoticeCenter.FeatureToast) -> Void = { _ in }
    }

    /// How long a live arrival stays in `state.arrivals`: its motion takes 370 ms (improve-timeline D8, D13).
    static let arrivalHold: Duration = .milliseconds(400)

    var state: LibraryWindowState {
        didSet { stateChanged(from: oldValue) }
    }

    var columnVisibility: NavigationSplitViewVisibility = .automatic
    @ObservationIgnored var host = Host()
    /// What a meeting's page needs (add-meeting-capture D16); set once the library opens meetings, nil before and in
    /// a test host, so a meeting item keeps the built-in view. Observed, because the window is drawn before that:
    /// Home's Overview, Action items and a meeting's page are drawn again when it arrives.
    var meetingPages: MeetingPageContext?
    /// The moment Action items opens a meeting at; its page takes it when it appears (add-meeting-notes). `plays`
    /// is true where the recording should play from there, as Action items asks; Home's Overview opens the line
    /// silently, because a click on Home must not start a recording aloud (add-home-dashboard D4).
    @ObservationIgnored var meetingCitation: (meetingID: String, anchor: MeetingSummaryAnchor, plays: Bool)?
    /// How far the Overview is scrolled from its top, kept across a rebuild of its root so Back returns to the same
    /// place (add-home-dashboard D4).
    @ObservationIgnored var homeOverviewScroll: CGFloat = 0
    @ObservationIgnored var askRunner: AskRunner?
    /// Adds items close in meaning under the word results; nil without search by meaning.
    @ObservationIgnored var embedder: (any PassageEmbedder)?
    @ObservationIgnored weak var askNotices: AskNotices?
    /// Counts erasures outside Trash, which leave `state.trash` as it was.
    private(set) var chatsErased = 0
    /// Changes when a chat enters or leaves Trash or is erased; Recent and All Chats read again on it.
    var chatsRevision: String { "\(state.trash.filter { $0.kind == .chat }.map(\.id))-\(chatsErased)" }
    /// The window's undo manager; the controller points it at its window, tests at their own.
    @ObservationIgnored var undoManager: @MainActor () -> UndoManager? = { nil } {
        didSet { registerPendingMeetingUndo() }
    }
    /// Change sets of meetings a toast moved to Trash before the window had an undo manager.
    @ObservationIgnored private var pendingMeetingUndo: [String] = []
    /// The notes coordinator once the library opened: the tag actions are its journaled body edits
    /// (add-notes-editor D13, D15).
    @ObservationIgnored private(set) var notes: NotesCoordinator?
    /// A VoiceOver announcement; tests record it.
    @ObservationIgnored var announce: @MainActor (String) -> Void = DictationsModel.postAnnouncement

    /// Reads up to this many blocks for names now, because a page is waiting for them (add-knowledge-graph D17).
    @ObservationIgnored var readNames: @MainActor (Int) -> Void = { _ in }

    @ObservationIgnored private let store: LocalStore?
    var memoryStore: LocalStore? { store }
    @ObservationIgnored private let search: LibrarySearch
    @ObservationIgnored private let memory: ViewModeMemory
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let pasteboard: PasteboardWriter
    @ObservationIgnored private var storeIsOpen = false
    @ObservationIgnored private var erasedWords: Task<Void, Never>?
    @ObservationIgnored private var loadGeneration = 0
    @ObservationIgnored private var graphTrashObservation: UUID?
    @ObservationIgnored private var searchGeneration = 0
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var requestedSearchRange: DateInterval?
    @ObservationIgnored private var calendarObservers: [(NotificationCenter, any NSObjectProtocol)] = []
    @ObservationIgnored private let copyClock: any Clock<Duration>
    @ObservationIgnored private var copiedTasks: [String: Task<Void, Never>] = [:]
    /// Each dictation's fineness as the Dictations model measured it, applied to every load.
    @ObservationIgnored private var dictationFineness: [String: DictationFineness] = [:]
    /// The dictation ids of the last load, nil until the first load after open or Try Again, so that load never
    /// counts as an arrival (improve-timeline D13).
    @ObservationIgnored private var loadedDictationIDs: Set<String>?
    /// The wall clock the window's `state.clock` follows (D13); tests inject one.
    @ObservationIgnored private let currentDate: @MainActor () -> Date
    /// Seconds on a monotonic clock, for the hold after Record and Stop Recording swap.
    @ObservationIgnored private let uptime: @MainActor () -> TimeInterval
    /// When the toolbar's Record turned into Stop Recording, or back: a press in the 300 ms after it was aimed at the
    /// old control (add-notch-meetings D8).
    @ObservationIgnored private var meetingOpenChangedAt: TimeInterval?
    @ObservationIgnored private let notificationCenter: NotificationCenter
    @ObservationIgnored private let workspaceNotificationCenter: NotificationCenter
    @ObservationIgnored private let minuteClock: any Clock<Duration>
    @ObservationIgnored private var observers: [(NotificationCenter, any NSObjectProtocol)] = []
    /// Moves the clock at each minute boundary while the main window is visible.
    @ObservationIgnored private var minuteTask: Task<Void, Never>?
    /// Each move of the window's clock, for the calendar, which shares it (add-calendar-views D29).
    @ObservationIgnored var clockTicked: (@MainActor (Date) -> Void)?

    /// `store` is nil for a test host, which keeps the empty snapshot and never opens the real library. With a store
    /// the window loads until `storeOpened()` or `storeOpenFailed()` (D20).
    init(
        store: LocalStore?, search: LibrarySearch? = nil,
        registry: LibrarySectionRegistry = LibraryOwnerViews.liveRegistry,
        defaults: UserDefaults = .standard, pasteboard: any PasteboardStore = NSPasteboard.general,
        calendar: Calendar = .current, copyClock: any Clock<Duration> = ContinuousClock(),
        currentDate: @escaping @MainActor () -> Date = { Date() }, notificationCenter: NotificationCenter = .default,
        workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        minuteClock: any Clock<Duration> = ContinuousClock(),
        uptime: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.uptime = uptime
        self.copyClock = copyClock
        self.store = store
        self.currentDate = currentDate
        self.notificationCenter = notificationCenter
        self.workspaceNotificationCenter = workspaceNotificationCenter
        self.minuteClock = minuteClock
        self.search =
            search ?? { query, kinds, range, calendar in
                guard let store else { return SearchResults(groups: [], problems: query.problems) }
                return try await store.searchLibrary(query, kinds: kinds, range: range, calendar: calendar)
            }
        let calendarMoved = HomeCalendarModeMigration.run(defaults: defaults)
        // After the calendar migration, which can have written `timeline` for somebody who never chose it (D2).
        HomeOverviewIntroduction.run(defaults: defaults)
        let memory = ViewModeMemory(defaults: defaults)
        self.memory = memory
        self.defaults = defaults
        self.pasteboard = PasteboardWriter(pasteboard: pasteboard, sourceBundleID: Bundle.main.bundleIdentifier ?? "")
        let modes = Dictionary(uniqueKeysWithValues: LibrarySection.allCases.map { ($0, memory.mode(for: $0)) })
        state = LibraryWindowState(
            registry: registry, load: store == nil ? .ready : .loading, modes: modes,
            searchHints: SearchQuery.hints(visibleKinds: Self.scopes(registry.visibleKinds)), calendar: calendar,
            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, clock: currentDate())
        if let store, registry.keepsTrash, registry.shipped.contains(.people) {
            graphTrashObservation = store.graphPresentationFence.observe { [weak self] presentation in
                guard let self else { return }
                if presentation == nil {
                    withdrawGraphTrash()
                } else if storeIsOpen {
                    Task { [weak self] in await self?.reload() }
                }
            }
        }
        observeClockAndMotion()
        if calendarMoved && registry.shipped.contains(.calendar) { state.notice = .calendarMoved }
        refreshHomeYesterday()
    }

    isolated deinit {
        erasedWords?.cancel()
        if let graphTrashObservation { store?.graphPresentationFence.removeObserver(graphTrashObservation) }
        minuteTask?.cancel()
        for (center, token) in observers { center.removeObserver(token) }
        for task in copiedTasks.values { task.cancel() }
        for (center, observer) in calendarObservers { center.removeObserver(observer) }
    }

    /// Keep Lens bounds and their calendar observable even when the user leaves the library idle.
    func observeCalendar(
        in center: NotificationCenter = .default, now: @escaping @Sendable () -> Date = { Date() },
        calendar: @escaping @MainActor () -> Calendar = { .current }
    ) {
        guard calendarObservers.isEmpty else { return }
        state.useLiveClock(now)
        let refresh = { @MainActor [weak self] in
            guard let self else { return }
            let civilCalendar = calendar()
            let day = civilCalendar.startOfDay(for: now())
            guard state.observedDay != day || state.calendar != civilCalendar else { return }
            var next = state
            next.observedDay = day
            next.calendar = civilCalendar
            state = next
        }
        let notifications: [(NotificationCenter, Notification.Name)] = [
            (center, .NSCalendarDayChanged), (center, .NSSystemTimeZoneDidChange),
            (center, .NSSystemClockDidChange), (center, NSLocale.currentLocaleDidChangeNotification),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification),
        ]
        for (center, name) in notifications {
            let observer = center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { refresh() }
            }
            calendarObservers.append((center, observer))
        }
        refresh()
    }

    // MARK: The clock and Reduce Motion (improve-timeline D8, D13)

    /// Moves the clock on a day change and a system clock or time zone change (on the injected center), and on wake;
    /// follows Reduce Motion. Each is a state change, not motion.
    private func observeClockAndMotion() {
        let workspace = workspaceNotificationCenter
        let names: [(NotificationCenter, Notification.Name)] = [
            (notificationCenter, .NSCalendarDayChanged), (notificationCenter, .NSSystemClockDidChange),
            (notificationCenter, .NSSystemTimeZoneDidChange), (workspace, NSWorkspace.didWakeNotification),
        ]
        for (center, name) in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.resyncClock() }
            }
            observers.append((center, token))
        }
        let motion = workspace.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                if self?.state.reduceMotion != reduce { self?.state.reduceMotion = reduce }
            }
        }
        observers.append((workspace, motion))
    }

    /// The wall clock the window's clock follows.
    var clockNow: Date { currentDate() }

    private func tick() {
        let now = currentDate()
        if state.clock != now { state.clock = now }
        refreshHomeYesterday()
        clockTicked?(now)
    }

    /// What needs attention, as the status menu's own list (add-home-dashboard D5). The App pushes it after each
    /// health change; the window state keeps the rows Overview draws.
    @ObservationIgnored private(set) var attention: [AttentionItem] = []

    func setAttention(_ items: [AttentionItem]) {
        guard items != attention else { return }
        attention = items
        state.attention = items.map(\.row)
    }

    /// When Since yesterday was hidden. Stored, so the part stays hidden for the rest of that day over a quit, and
    /// comes back on its own the next day (add-home-dashboard D6).
    static let homeYesterdayHiddenKey = "library.homeYesterdayHidden"

    func hideHomeYesterday() {
        defaults.set(state.now, forKey: Self.homeYesterdayHiddenKey)
        state.hidesYesterday = true
    }

    private func refreshHomeYesterday() {
        let hiddenAt = defaults.object(forKey: Self.homeYesterdayHiddenKey) as? Date
        let hidden = hiddenAt.map { state.calendar.isDate($0, inSameDayAs: state.now) } ?? false
        if state.hidesYesterday != hidden { state.hidesYesterday = hidden }
    }

    private func resyncClock() {
        tick()
        // A pending monotonic sleep still targets the boundary from before wake or a wall-clock change.
        if minuteTask != nil { scheduleMinuteTicks() }
    }

    /// The main window became visible or stopped being visible (shown, covered, minimized, closed). While visible
    /// the clock moves at each minute boundary, with 1 s tolerance; hidden, the timer stops.
    func setWindowVisible(_ visible: Bool) {
        guard visible else {
            minuteTask?.cancel()
            minuteTask = nil
            return
        }
        guard minuteTask == nil else { return }
        tick()
        scheduleMinuteTicks()
    }

    private func scheduleMinuteTicks() {
        minuteTask?.cancel()
        minuteTask = Task { [weak self, minuteClock] in
            while !Task.isCancelled {
                guard let seconds = self?.secondsToNextMinute() else { return }
                do { try await minuteClock.sleep(for: .seconds(seconds), tolerance: .seconds(1)) } catch { return }
                guard !Task.isCancelled else { return }
                self?.tick()
            }
        }
    }

    private func secondsToNextMinute() -> Double {
        60 - currentDate().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60)
    }

    // MARK: Loading (D20)

    /// The App opened the store: load the library.
    func storeOpened() async {
        storeIsOpen = true
        loadedDictationIDs = nil
        readAgainAfterErasedWords()
        await reload()
    }

    /// Recent, All Chats, a search and Trash can name a chat by words that were just erased (add-agent-memory D6).
    private func readAgainAfterErasedWords() {
        guard let store else { return }
        erasedWords?.cancel()
        erasedWords = Task { [weak self] in
            await followErasedWords(in: store) { await self?.wordsErased() }
        }
    }

    private func wordsErased() async {
        chatsErased += 1
        if case .deleteChat = state.alert { state.alert = nil }
        await reload()
    }

    /// The App could not open the store: the unavailable state, never the empty copy. `outOfSpace` names a nearly
    /// full disk as the cause (QA RES-3).
    func storeOpenFailed(outOfSpace: Bool = false) {
        if graphTrashObservation != nil { withdrawGraphTrash() }
        state.outOfSpace = outOfSpace
        state.load = .unavailable
    }

    /// Try Again: opens the store again when it never opened, then reloads.
    func tryAgain() async {
        guard let store else { return }
        state.load = .loading
        loadedDictationIDs = nil
        if !storeIsOpen {
            do {
                try await store.open()
                storeIsOpen = true
                state.outOfSpace = false
                readAgainAfterErasedWords()
                host.storeReopened()
            } catch {
                // LocalStore.open logs the case name.
                storeOpenFailed(outOfSpace: store.isLowOnSpace)
                return
            }
        }
        await reload()
    }

    /// Reads collection rows, dictation previews, folders and tags with Notes, and Trash with Notes or Ask. A store
    /// that has not opened yet leaves the state as it is; its open reports in later.
    func reload() async {
        guard let store else { return }
        loadGeneration += 1
        let generation = loadGeneration
        let registry = state.registry
        let kinds = registry.visibleKinds
        let graphPresentation = store.graphPresentationFence.presentationID
        do {
            func rows(_ kind: ItemKind) async throws -> [HaloUI.LibraryItem] {
                guard kinds.contains(kind), let scope = Self.scope(kind) else { return [] }
                return try await store.libraryRows(scope).map { row in
                    HaloUI.LibraryItem(
                        id: row.id, title: row.title, createdAt: row.createdAt, kind: kind, folderID: row.folderID,
                        tagIDs: row.tagIDs, appName: row.appName, audioMilliseconds: row.audioMilliseconds,
                        status: row.state == .untranscribed ? .untranscribed : .done,
                        outcome: row.outcome.map(DictationsModel.outcome), recovered: row.recovered,
                        meetingPhase: row.meetingState.map(Self.phase), inPerson: row.inPerson)
                }
            }
            var dictations = try await rows(.dictation)
            let previews = try await store.dictationPreviewRows(ids: dictations.map(\.id))
            for index in dictations.indices {
                let preview = previews[dictations[index].id]
                dictations[index].preview = preview?.text
                dictations[index].hasCopyText = preview?.hasCopyText == true
                dictations[index].fineness = dictationFineness[dictations[index].id]
            }
            let notes = try await rows(.note)
            let meetings = try await rows(.meeting)
            var folders: [LibraryFolder] = []
            var tags: [LibraryTag] = []
            var trash: [LibraryTrashItem] = []
            if registry.showsNoteActions {
                folders = try await store.folders().map {
                    LibraryFolder(id: $0.id, parentID: $0.parentID, name: $0.name, noteCount: $0.noteCount)
                }
                tags = try await store.tags().map { LibraryTag(id: $0.id, path: $0.path, noteCount: $0.noteCount) }
            }
            if registry.keepsTrash {
                // Trash lists the shipped kinds only: notes with Notes, meetings with Meetings, chats with Ask,
                // dictations with Dictations.
                trash = try await store.trashRows().compactMap { row in
                    let kind = Self.kind(row.kind)
                    guard kinds.contains(kind) || kind.isTrashOnly else { return nil }
                    return LibraryTrashItem(
                        id: row.id, title: row.title, trashedAt: row.trashedAt, eraseAt: row.eraseAt, kind: kind)
                }
                if registry.shipped.contains(.people), let graphPresentation {
                    trash += try await readGraphTrash(from: store, presentation: graphPresentation)
                }
            }
            guard generation == loadGeneration else { return }
            if graphPresentation != store.graphPresentationFence.presentationID {
                trash.removeAll { $0.target.ownerRevision != nil }
            }
            storeIsOpen = true
            let arrived = RailArrivals.detect(previous: loadedDictationIDs, current: dictations)
            loadedDictationIDs = Set(dictations.map(\.id))
            if !arrived.isEmpty { showArrivals(arrived) }
            // The clock first: a dictation's `createdAt` is its recording start, later than a clock that last moved
            // at the minute, so the row lands above the now line rather than after it (D2, D13).
            tick()
            state.snapshot = LibrarySnapshot(
                meetings: meetings, notes: notes, dictations: dictations, folders: folders, tags: tags)
            state.trash = trash
            state.load = .ready
        } catch StoreError.notOpen {
            return
        } catch {
            guard generation == loadGeneration else { return }
            HaloLog.store.notice("library load failed reason=\(DictationHistory.reason(error), privacy: .public)")
            state.load = .unavailable
            return
        }
        if state.isSearching { runSearch() }
    }

    private func readGraphTrash(from store: LocalStore, presentation: UUID) async throws -> [LibraryTrashItem] {
        for _ in 0..<2 {
            guard store.graphPresentationFence.presentationID == presentation else { return [] }
            do {
                return try await store.trashedGraphIdentities().map { row in
                    let identity = row.identity
                    let target: LibraryTrashTarget =
                        identity.kind == .person
                        ? .person(revision: identity.revision) : .company(revision: identity.revision)
                    return LibraryTrashItem(
                        id: identity.id, title: identity.displayName, trashedAt: row.trashedAt, eraseAt: row.eraseAt,
                        target: target)
                }
            } catch StoreError.conflict {
                continue
            }
        }
        return []
    }

    private func withdrawGraphTrash() {
        loadGeneration += 1
        var next = state
        let withdrawn = next.trash.filter { $0.target.ownerRevision != nil }
        next.trash.removeAll { $0.target.ownerRevision != nil }
        next.selection.subtract(withdrawn.map { $0.target.rowID($0.id) })
        if case .deleteGraphIdentityNow = next.alert {
            next.alert = nil
        } else if next.alert == .emptyTrash {
            next.alert = nil
        }
        if !withdrawn.isEmpty || next.alert != state.alert { state = next }
    }

    /// Marks live arrivals so their rows draw in (D8), and unmarks them once the motion is over.
    private func showArrivals(_ ids: Set<String>) {
        state.arrivals.formUnion(ids)
        Task { [weak self] in
            try? await Task.sleep(for: Self.arrivalHold)
            guard let self else { return }
            let remaining = self.state.arrivals.subtracting(ids)
            if remaining != self.state.arrivals { self.state.arrivals = remaining }
        }
    }

    // MARK: State changes

    /// Record Now and the toolbar's Record or Stop Recording, as the control showed it (add-notch-meetings D8). The
    /// second click of a double-click, and a press in the 300 ms after the control changed, do nothing, so a
    /// double-click on Stop never starts a new meeting and one on Record never stops the meeting it started.
    func recordMeetingPressed(event: NSEvent? = NSApp.currentEvent) {
        if RepeatClick.isRepeat(event) { return }
        if let changedAt = meetingOpenChangedAt, uptime() < changedAt + BodyClickGate.swapDelay { return }
        host.recordMeeting(state.meetingOpen)
    }

    private func stateChanged(from old: LibraryWindowState) {
        if old.meetingOpen != state.meetingOpen { meetingOpenChangedAt = uptime() }
        if old.modes != state.modes {
            for (section, mode) in state.modes where old.modes[section] != mode {
                memory.set(mode, for: section)
            }
        }
        let clockChanged = old.observedDay != state.observedDay || old.fixedNow != state.fixedNow
        let boundsChanged = clockChanged && requestedSearchRange != state.effectiveLens.range
        let searchContextChanged = state.isSearching && (old.calendar != state.calendar || boundsChanged)
        if old.lens != state.lens || old.destination != state.destination || old.kinds != state.kinds
            || searchContextChanged
        {
            if searchContextChanged, state.search != nil { state.search = nil }
            runSearch()
        }
        if old.path != state.path { loadTexts() }
        if old.destination != state.destination, state.destination == .section(.dictations) {
            host.dictationsShown()
        }
    }

    /// Shows Meetings with meeting `id` open: Open Meeting, Open note and the notices' Open (add-meeting-capture D16).
    func showMeeting(_ id: String) {
        state.select(.section(.meetings))
        state.open(.item(.meeting, id))
    }

    /// Opens the meeting or note a `halo:` link names (add-small-requests D3). False for any other link.
    func openHaloLink(_ url: URL) -> Bool {
        if let id = LocalStore.meetingID(link: url) {
            showMeeting(id)
        } else if let id = LocalStore.noteID(link: url) {
            state.open(.item(.note, id))
        } else {
            return false
        }
        return true
    }

    /// Shows Notes with note `id` open: a calendar popover's note link (add-small-requests D1).
    func showNote(_ id: String) {
        state.select(.section(.notes))
        state.open(.item(.note, id))
    }

    /// Shows Dictations, opening `id`'s detail when given: the status item, the bar's Open and the island's
    /// (add-dictation-history D4, D10).
    func openIndexedCitation(kind: ItemKind, replyID: String, number: Int) {
        guard kind == .note || kind == .meeting else { return }
        state.select(.section(kind.section))
        state.open(.askCitation(replyID: replyID, number: number))
    }

    func showDictations(selecting id: String?) {
        if state.destination == .section(.dictations) { host.dictationsShown() }
        state.select(.section(.dictations))
        if let id { state.open(.item(.dictation, id)) }
    }

    // MARK: Inputs from the App (D2, D10, D20)

    /// The footer's model, the dictation key the empty states name, the palette's Copy Last Transcript row, and
    /// whether Halo is listening, which turns the now line gold-ink (improve-timeline D4, D13).
    func setInputs(
        modelName: String?, dictationKeyName: String?, hasLastTranscript: Bool, copyLastTranscriptHint: String?,
        isLive: Bool = false, recordMeetingHint: String? = nil
    ) {
        let footer = LibraryFooter(modelName: modelName)
        if state.footer != footer { state.footer = footer }
        if state.dictationKeyName != dictationKeyName { state.dictationKeyName = dictationKeyName }
        if state.hasLastTranscript != hasLastTranscript { state.hasLastTranscript = hasLastTranscript }
        if state.copyLastTranscriptHint != copyLastTranscriptHint {
            state.copyLastTranscriptHint = copyLastTranscriptHint
        }
        if state.isLive != isLive { state.isLive = isLive }
        if state.recordMeetingHint != recordMeetingHint { state.recordMeetingHint = recordMeetingHint }
    }

    /// Live for the now line (D13): while listening, or while a meeting records (add-meeting-capture D15). Idle,
    /// paused, finalizing, a settled state, a paused meeting and no controller are not.
    static func isLive(_ state: HaloPlatform.DictationState?, meetingRecording: Bool = false) -> Bool {
        if meetingRecording { return true }
        guard let state, case .listening = state else { return false }
        return true
    }

    /// What the Dictations list shows (add-dictation-history D10): each row's fineness and whether it shows, so Home
    /// draws a dictation as that list does, and the creation instants of its rows (nil before its first load), so
    /// the toolbar counts the rows the list shows.
    func setDictationRows(fineness: [String: DictationFineness], showFineness: Bool, rowDates: [Date]?) {
        dictationFineness = fineness
        if state.showFineness != showFineness { state.showFineness = showFineness }
        let dates = rowDates.map { [LibrarySection.dictations: $0] } ?? [:]
        if state.ownerRowDates != dates { state.ownerRowDates = dates }
        var dictations = state.snapshot.dictations
        for index in dictations.indices { dictations[index].fineness = fineness[dictations[index].id] }
        if dictations != state.snapshot.dictations { state.snapshot.dictations = dictations }
    }

    /// The installed dictation model the footer names: Parakeet Ultra, else Parakeet v2, else none.
    static func speechModelName(readiness: [ModelSpec.ID: ModelReadiness]) -> String? {
        for spec in [ModelRegistry.parakeetUltra, ModelRegistry.parakeetV2] {
            if case .ready = readiness[spec.id] { return spec.displayName }
        }
        return nil
    }

    // MARK: Search (D9)

    /// Cancels the running search and starts one for the current query, scope and Lens. A result whose generation is
    /// no longer the newest is dropped, so a slow older answer never replaces a newer one.
    private func runSearch() {
        searchTask?.cancel()
        searchGeneration += 1
        let generation = searchGeneration
        guard state.isSearching,
            !(state.destination == .section(.calendar) && state.ownedSections.contains(.calendar))
        else {
            requestedSearchRange = nil
            if state.search != nil { state.search = nil }
            return
        }
        let text = state.lens.query
        var query = SearchQuery.parse(text, visibleKinds: Self.scopes(state.registry.visibleKinds))
        for path in state.effectiveLens.tagPaths.sorted() { query = query.scoped(tag: path) }
        if case .folder(let id) = state.destination, let path = folderPath(id) { query = query.scoped(path: path) }
        let kinds = state.searchKinds
        let range = state.effectiveLens.range
        let rangePreset = state.lens.rangePreset
        requestedSearchRange = range
        let calendar = state.calendar
        let search = self.search
        let similar = similarSearch(kinds: kinds, range: range)
        searchTask = Task { [weak self] in
            do {
                let results = try await search(query, Set(kinds.compactMap(Self.scope)), range, calendar)
                guard let self, !results.isCancelled, generation == self.searchGeneration else { return }
                self.state.search = SearchResultsState(
                    query: text, groups: results.groups.map(Self.group), problems: results.problems,
                    section: self.state.section, registry: self.state.registry, kinds: kinds, range: range,
                    calendar: calendar, now: self.state.now, rangePreset: rangePreset)
                guard let similar else { return }
                // Typing on cancels this before a model runs.
                try await Task.sleep(for: Self.similarDelay)
                // The word results stand on their own, so a failure here is not the library's.
                do {
                    let hits = try await similar()
                    guard !hits.isEmpty, generation == self.searchGeneration else { return }
                    self.state.search?.addSimilar(hits, calendar: calendar)
                } catch  where !(error is CancellationError) {
                    let reason = DictationHistory.reason(error)
                    HaloLog.store.notice("library similar failed reason=\(reason, privacy: .public)")
                }
            } catch is CancellationError {
                return
            } catch StoreError.notOpen {
                return
            } catch {
                guard let self, generation == self.searchGeneration else { return }
                HaloLog.store.notice("library search failed reason=\(DictationHistory.reason(error), privacy: .public)")
                self.state.load = .unavailable
            }
        }
    }

    private static let similarDelay: Duration = .milliseconds(250)
    private static let similarLimit = 8

    /// Finds items by meaning for a query that is only words, in the same kinds, folder and dates. A tag filter has
    /// no counterpart here, so it leaves word search alone.
    private func similarSearch(kinds: Set<ItemKind>, range: DateInterval?) -> (
        @Sendable () async throws -> [SearchHitValue]
    )? {
        guard let store, let embedder, state.effectiveLens.tagPaths.isEmpty,
            let text = SearchQuery.parse(state.lens.query, visibleKinds: Self.scopes(state.registry.visibleKinds))
                .plainWords, text.count >= 3
        else { return nil }
        var folder: String?
        if case .folder(let id) = state.destination { folder = id }
        let notes: RetrievalLexicalQuery.Notes =
            folder.map { .folders([$0]) } ?? (kinds.contains(.note) ? .all : .none)
        let query = RetrievalLexicalQuery(
            query: AskQuery(terms: [], range: range), notes: notes,
            meetings: folder == nil && kinds.contains(.meeting))
        let dictations = folder == nil && kinds.contains(.dictation)
        return {
            guard let vector = await embedder.queryVector(text, within: .seconds(3)) else { return [] }
            return try await store.semanticPassages(
                near: vector, query: query, dictations: dictations, space: embedder.space, limit: Self.similarLimit,
                perItem: 1
            ).map { hit in
                let line = SemanticSearch.firstLine(hit.text)
                let kind = Self.kind(hit.kind)
                return SearchHitValue(
                    id: hit.id, kind: kind,
                    title: hit.kind == .dictation ? line : hit.title ?? kind.singular.capitalized,
                    createdAt: hit.date, excerpt: hit.kind == .dictation ? nil : line)
            }
        }
    }

    /// A folder's path from the top level, as `path:` reads it ("Work/Clients").
    private func folderPath(_ id: String) -> String? {
        var names: [String] = []
        var current: String? = id
        var seen: Set<String> = []
        while let folderID = current, !seen.contains(folderID),
            let folder = state.snapshot.folders.first(where: { $0.id == folderID })
        {
            seen.insert(folderID)
            names.insert(folder.name, at: 0)
            current = folder.parentID
        }
        return names.isEmpty ? nil : names.joined(separator: "/")
    }

    // MARK: Item text and Copy (D3)

    /// Reads the text of a pushed dictation for the read-only item view.
    private func loadTexts() {
        guard let store else { return }
        let missing = state.path.compactMap { route -> String? in
            guard case .item(.dictation, let id) = route, state.texts[id] == nil else { return nil }
            return id
        }
        guard !missing.isEmpty else { return }
        Task {
            do {
                let texts = try await store.dictationTexts(ids: missing)
                state.texts.merge(texts) { _, new in new }
            } catch {
                HaloLog.store.notice("dictation text failed reason=\(DictationHistory.reason(error), privacy: .public)")
            }
        }
    }

    /// Copies the dictations' shown text in the given row order, joined by one blank line, as a normal
    /// pasteboard string: the user asked for this copy (D3). The rows confirm by motion, with no toast, and
    /// VoiceOver hears "Copied".
    @discardableResult func copyDictations(_ ids: [String]) async -> Bool {
        guard let store, !ids.isEmpty else { return false }
        let texts: [String: String]
        do {
            texts = try await store.dictationTexts(ids: ids)
        } catch {
            HaloLog.store.notice("dictation copy failed reason=\(DictationHistory.reason(error), privacy: .public)")
            return false
        }
        let copied = ids.compactMap { id -> (id: String, text: String)? in
            guard let text = texts[id], !text.isEmpty else { return nil }
            return (id, text)
        }
        guard !copied.isEmpty, pasteboard.copyPlain(copied.map(\.text).joined(separator: "\n\n")) else { return false }
        showCopied(copied.map { LibraryWindowState.rowID(.dictation, $0.id) })
        announce(copied.count == 1 ? DictationsCopy.copied : "Copied \(copied.count) dictations")
        return true
    }

    private func showCopied(_ rowIDs: [String]) {
        state.copied.formUnion(rowIDs)
        for id in Set(rowIDs) {
            copiedTasks[id]?.cancel()
            copiedTasks[id] = Task { [weak self, copyClock] in
                try? await copyClock.sleep(for: DictationsCopy.confirmationDuration)
                guard !Task.isCancelled, let self else { return }
                self.state.copied.remove(id)
                self.copiedTasks[id] = nil
            }
        }
    }

    // MARK: Menu commands (D14)

    func perform(_ command: LibraryMenuCommand) {
        switch command {
        case .section(let section): state.select(.section(section))
        case .mode(let mode): state.setMode(mode)
        case .back: state.back()
        case .palette: state.overlay = .palette
        case .search: state.focusSearchRequest += 1
        case .openQuickly: state.overlay = .switcher
        case .newFolder:
            if case .folder(let id) = state.destination {
                state.sheet = .newFolder(parentID: id)
            } else {
                state.sheet = .newFolder(parentID: nil)
            }
        case .moveToTrash:
            let targets = deletionTargets
            if let chat = state.trashableChatIDs.first, targets == [LibraryWindowState.rowID(.chat, chat)] {
                moveChatToTrash(chat)
            } else if !targets.isEmpty {
                moveToTrash(targets)
            }
        case .deleteImmediately:
            let targets = deletionTargets
            guard !targets.isEmpty, state.trashableChatIDs.isEmpty else { return }
            state.alert = .deleteImmediately(rowIDs: targets)
        }
    }

    /// Disables a mode the current section lacks, Back at the stack root, and Move to Trash while text is being
    /// edited, the overlay is open or there is no note or chat to trash (D14). A control this build
    /// can never act on is not in the menu at all.
    func validate(_ menuItem: NSMenuItem, editingText: Bool) -> Bool {
        switch menuItem.action {
        case #selector(AppDelegate.showLibraryMode(_:)):
            guard let raw = menuItem.representedObject as? String, let mode = LibraryViewMode(rawValue: raw) else {
                return false
            }
            menuItem.state = state.mode == mode ? .on : .off
            return state.availableModes.contains(mode)
        case #selector(AppDelegate.showLibrarySection(_:)):
            let section = (menuItem.representedObject as? String).flatMap(LibrarySection.init(rawValue:))
            menuItem.state = section.map { state.destination == .section($0) } == true ? .on : .off
            return true
        case #selector(AppDelegate.libraryBack(_:)):
            return state.canGoBack
        case #selector(AppDelegate.moveLibraryItemsToTrash(_:)),
            #selector(AppDelegate.deleteLibraryItemsImmediately(_:)):
            return !editingText && !deletionTargets.isEmpty
        default:
            return true
        }
    }

    // MARK: Organization and Trash (D6, D12, D13)

    func branchChat(_ id: String, through versionID: String) {
        guard state.destination == .section(.ask), state.path.last == .item(.chat, id),
            state.askSearchVersionID == nil, let store
        else { return }
        let sourcePath = state.path
        Task {
            do {
                let branch = try await store.branchConversationWithUndo(throughVersionID: versionID, at: .now)
                registerUndo(name: "Branch into New Chat") { [branch.changeSetID] }
                if state.destination == .section(.ask), state.path == sourcePath, state.askSearchVersionID == nil {
                    state.open(.item(.chat, branch.chatID))
                }
            } catch {
                HaloLog.store.notice("library write failed reason=\(DictationHistory.reason(error), privacy: .public)")
                host.postOutcome(.changeNotMade(Self.refusal(error)))
            }
        }
    }

    func moveChatToTrash(_ id: String) {
        guard state.registry.shipped.contains(.ask) else { return }
        let didTrash: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            state.selection.remove(LibraryWindowState.rowID(.chat, id))
            if state.path.last == .item(.chat, id) { state.back() }
            askNotices?.chatTrashed(id)
            host.chatRemoved(id)
            announce("Moved chat to Trash. Press Command-Z to undo.")
            Task { await self.sayMemoriesGoing(with: [(.chat, id)]) }
        }
        write("Move Chat to Trash", onSuccess: didTrash) { [askRunner] store, now in
            if let askRunner { return [try await askRunner.trashConversation(id: id, at: now)] }
            return [try await store.trashConversation(id: id, at: now)]
        }
    }

    func titleForChatDeletion(_ id: String) async -> String? {
        do {
            return try await store?.conversation(id: id)?.title
        } catch {
            HaloLog.store.notice("library read failed reason=\(DictationHistory.reason(error), privacy: .public)")
            host.postOutcome(.changeNotMade(Self.refusal(error)))
            return nil
        }
    }

    func deleteChatImmediately(_ id: String, requiringTrash: Bool = false) {
        let didDelete: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            state.selection.remove(LibraryWindowState.rowID(.chat, id))
            if state.path.last == .item(.chat, id) { state.back() }
            askNotices?.chatDeleted(id)
            host.chatRemoved(id)
            chatsErased += 1
            announce("Chat deleted.")
        }
        write(nil, onSuccess: didDelete) { [askRunner] store, _ in
            if let askRunner {
                try await askRunner.deleteConversationNow(id: id, requiringTrash: requiringTrash)
            } else {
                try await store.deleteConversationNow(id: id, requiringTrash: requiringTrash)
            }
            return []
        }
    }

    /// Settings › Ask › Delete All Chats… (add-ask D28): every chat to Trash, with one Undo in `manager` (the window
    /// that asked) and in a toast, or erased now without Undo.
    func deleteAllChats(erase: Bool, undoManager manager: UndoManager) async throws {
        guard let store else { return }
        var sets: [String] = []
        if erase {
            if let askRunner {
                try await askRunner.deleteAllConversationsNow()
            } else {
                try await store.deleteAllConversationsNow()
            }
            chatsErased += 1
        } else if let askRunner {
            sets = try await askRunner.trashAllConversations(at: Date())
        } else {
            sets = try await store.trashAllConversations(at: Date())
        }
        while state.path.contains(where: { if case .item(.chat, _) = $0 { true } else { false } }) { state.back() }
        state.selection = state.selection.filter { !$0.hasPrefix(LibraryWindowState.rowID(.chat, "")) }
        askNotices?.allChatsRemoved(erased: erase)
        host.chatRemoved(nil)
        if erase {
            announce("All chats deleted.")
        } else if !sets.isEmpty {
            let name = "Delete All Chats"
            registerUndo(name: name, in: manager) { [weak self] in
                self?.host.allChatsUndone()
                return sets
            }
            host.allChatsTrashed(sets.count) { [weak manager] in
                guard let manager, manager.canUndo, manager.undoActionName == name else { return false }
                manager.undo()
                return true
            }
            announce("Moved all chats to Trash. Press Command-Z to undo.")
            await sayMemoriesGoing(with: "these chats") { try await $0.memoryLoss(fromAll: .ask) }
        }
        await reload()
    }

    /// Keep chats deleted these chats, from Settings or the hourly pass: an open chat closes, Quick Ask and the toasts
    /// let go of them, and Recent and All Chats read again.
    func chatsExpired(_ ids: [String]) async {
        guard !ids.isEmpty else { return }
        for id in ids {
            state.selection.remove(LibraryWindowState.rowID(.chat, id))
            while state.path.contains(.item(.chat, id)) { state.back() }
            askNotices?.chatDeleted(id)
            host.chatRemoved(id)
        }
        chatsErased += 1
        await reload()
    }

    func moveToTrash(_ ids: [String]) {
        var notes: [String] = []
        var dictations: [String] = []
        for id in ids {
            if case .item(let kind, let item) = LibraryWindowState.route(rowID: id) {
                switch kind {
                case .note: notes.append(item)
                case .dictation: dictations.append(item)
                case .meeting, .chat, .word, .spelling, .suggestion, .snippet: break
                }
            } else {
                notes.append(id)
            }
        }
        moveNotesAndDictations(notes: notes, dictations: dictations)
    }

    /// A pushed detail owns deletion. Only the visible history timeline owns the Dictations list selection.
    var deletionTargets: [String] {
        guard state.overlay == nil, state.alert == nil, state.sheet == nil, state.destination != .section(.trash)
        else { return [] }
        if let shown = state.path.last {
            guard case .item(let kind, let id) = shown, kind == .dictation || kind == .note || kind == .chat else {
                return []
            }
            return [LibraryWindowState.rowID(kind, id)]
        }
        if state.destination == .section(.dictations), state.ownedSections.contains(.dictations),
            state.mode == .timeline, !state.isSearching
        {
            return host.dictationsSelection(state.lens.range).map { [LibraryWindowState.rowID(.dictation, $0)] } ?? []
        }
        if let chat = state.trashableChatIDs.first {
            return state.orderedSelection.count == 1 ? [LibraryWindowState.rowID(.chat, chat)] : []
        }
        return state.selectedDeletableRowIDs
    }

    /// Move to Trash for notes and dictations together (add-trash-everywhere D2, D9). Never asks.
    private func moveNotesAndDictations(notes: [String], dictations: [String]) {
        guard !notes.isEmpty || !dictations.isEmpty else { return }
        let rowIDs =
            notes.map { LibraryWindowState.rowID(.note, $0) }
            + dictations.map { LibraryWindowState.rowID(.dictation, $0) }
        state.selection.subtract(rowIDs)
        if let route = state.path.last, case .item(let kind, let id) = route,
            rowIDs.contains(LibraryWindowState.rowID(kind, id))
        {
            state.path.removeLast()
        }
        let kinds = notes.map { _ in ItemKind.note } + dictations.map { _ in ItemKind.dictation }
        let didTrash: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            let rows = Array(zip(kinds, notes + dictations)).map { (kind: $0, id: $1) }
            Task { [noticeSerial] in await sayMemoriesGoing(with: rows, on: noticeSerial) }
        }
        write("Move to Trash", onSuccess: didTrash, notice: kinds, touchesDictations: !dictations.isEmpty) {
            store, now in
            var sets: [String] = []
            for id in notes { sets.append(try await store.trashNote(id: id, at: now)) }
            if let moved = try await store.trashDictations(ids: dictations, at: now) {
                sets.append(moved.changeSetID)
            }
            return sets
        }
    }

    /// A Move to Trash the Dictations section made itself: register its Undo here and show the notice.
    func dictationsMovedToTrash(_ result: DictationTrashResult, id: String) {
        let sets = [result.changeSetID]
        let token = registerUndo(name: "Move to Trash") { sets }
        showNotice(Array(repeating: .dictation, count: max(result.count, 1)), sets: sets, token: token)
        host.dictationsChanged()
        Task { [noticeSerial] in
            await reload()
            await sayMemoriesGoing(with: [(.dictation, id)], on: noticeSerial)
        }
    }

    func moveGraphIdentityToTrash(_ identity: GraphOwnerIdentity) {
        let route = LibraryRoute.graphIdentity(identity.id)
        guard state.registry.shipped.contains(.people), state.path.last == route else { return }
        let didTrash: @MainActor () -> Void = { [weak self] in
            guard let self, state.path.last == route else { return }
            state.path.removeLast()
        }
        write("Move to Trash", onSuccess: didTrash, notice: []) { store, now in
            let edit = try await store.trashGraphIdentity(
                id: identity.id, expectedRevision: identity.revision, at: now)
            return [edit.changeSetID]
        }
    }

    /// Delete Immediately after its confirmation (add-trash-everywhere D5): erased now, not undoable.
    func deleteImmediately(_ rowIDs: [String]) {
        var notes: [String] = []
        var dictations: [String] = []
        for rowID in rowIDs {
            guard case .item(let kind, let id) = LibraryWindowState.route(rowID: rowID) else { continue }
            switch kind {
            case .note: notes.append(id)
            case .dictation: dictations.append(id)
            case .meeting, .chat, .word, .spelling, .suggestion, .snippet: break
            }
        }
        guard !notes.isEmpty || !dictations.isEmpty else { return }
        state.selection.subtract(rowIDs)
        if let route = state.path.last, case .item(let kind, let id) = route,
            rowIDs.contains(LibraryWindowState.rowID(kind, id))
        {
            state.path.removeLast()
        }
        guard let store else { return }
        let erase = host.eraseDictation
        Task {
            let commit = EraseCommit()
            do {
                for id in notes { try await store.deleteNoteNow(id: id, onErase: { commit.erased = true }) }
                for id in dictations {
                    if let erase {
                        await erase(id)
                    } else {
                        try await store.deleteDictation(id: id, onCommit: { _ in commit.erased = true })
                    }
                }
                if !dictations.isEmpty { host.dictationsChanged() }
            } catch {
                eraseFailed(error, after: commit, rowIDs.count == 1 ? .item : .selection)
            }
            await reload()
        }
    }

    func restore(_ rowIDs: [String]) {
        let rows = state.trashRows.filter { rowIDs.contains($0.id) }
        guard !rows.isEmpty, let store else { return }
        Task {
            var sets: [String] = []
            let now = Date()
            do {
                for row in rows {
                    let set: String
                    switch row.target {
                    case .person(let revision), .company(let revision):
                        set = try await store.restoreGraphIdentity(
                            id: row.itemID, expectedRevision: revision, at: now
                        ).changeSetID
                    case .item(let kind):
                        switch kind {
                        case .meeting: set = try await store.restoreMeeting(id: row.itemID, at: now)
                        case .note: set = try await store.restoreNote(id: row.itemID, at: now)
                        case .dictation:
                            guard let restored = try await store.restoreDictations(ids: [row.itemID], at: now) else {
                                continue
                            }
                            set = restored.changeSetID
                        case .word, .spelling, .suggestion, .snippet:
                            guard let trashKind = Self.trashKind(kind) else { continue }
                            set = try await store.restorePersonalization(id: row.itemID, kind: trashKind, at: now)
                        // A chat is put back alone through `restoreTrashRows`.
                        case .chat: continue
                        }
                    }
                    sets.append(set)
                    state.selection.remove(row.id)
                }
            } catch {
                host.postOutcome(.changeNotMade(Self.refusal(error)))
            }
            if !sets.isEmpty {
                let name = rows.allSatisfy(\.target.usesPutBack) ? "Put Back" : "Restore"
                registerUndo(name: name) { [sets] in sets }
            }
            // Trash cancelled a restored meeting's final pass.
            if rows.contains(where: { $0.target.itemKind == .meeting }) {
                await meetingPages?.coordinator?.queueWaitingPasses()
            }
            if rows.contains(where: { $0.target.itemKind?.isTrashOnly == true }) { host.personalizationChanged() }
            if rows.contains(where: { $0.target.itemKind == .dictation }) { host.dictationsChanged() }
            await reload()
        }
    }

    /// The App's actions for the window's views.
    func makeActions() -> LibraryActions {
        var actions = LibraryActions(
            copyDictations: { [weak self] ids in
                guard let self else { return }
                Task { await self.copyDictations(ids) }
            },
            tryAgain: { [weak self] in
                guard let self else { return }
                Task { await self.tryAgain() }
            },
            openModelSettings: { [weak self] in self?.host.openSettings("Models") },
            openDictationSettings: { [weak self] in self?.host.openSettings("Dictation") },
            recordMeeting: { [weak self] in self?.recordMeetingPressed() },
            teachWords: { [weak self] in self?.host.teachWords() },
            dismissTeachWords: { [weak self] in self?.host.dismissTeachWords() },
            command: { [weak self] command in
                guard let self else { return }
                switch command {
                case .openSettings: host.openSettings(nil)
                case .diagnostics: host.showDiagnostics()
                case .copyLastTranscript: host.copyLastTranscript()
                case .calendar(let command): host.calendarCommand(command)
                case .createNote(let title): host.createNote(title)
                case .meeting(let stop): host.recordMeeting(stop)
                case .newChat: host.newAskChat()
                case .quickAsk: host.quickAsk()
                case .stopAllReplies: host.stopAllAskReplies()
                case .ask(let text): host.askHalo(text)
                }
            },
            newNote: { [weak self] folderID in self?.host.newNote(folderID) },
            moveToTrash: { [weak self] ids in self?.moveToTrash(ids) },
            deleteImmediately: { [weak self] ids in
                self?.deleteImmediately(ids)
            },
            undoNotice: { [weak self] in self?.undoNotice() },
            fileNotes: { [weak self] ids, folderID in
                self?.write("Move to Folder", verifyNotesAccess: true) { store, now in
                    [try await store.fileNotes(ids: ids, folderID: folderID, at: now)].compactMap { $0 }
                }
            },
            tagNotes: { [weak self] ids, path in
                self?.tagWrite { try await $0.tag(noteIDs: ids, path: OrganizationRules.normalizedTag(path)) }
            },
            untagNotes: { [weak self] ids, tagID in
                guard let self, let path = tagPath(tagID) else { return }
                tagWrite { try await $0.untag(noteIDs: ids, path: path) }
            },
            createFolder: { [weak self] name, parentID in
                self?.write("New Folder", verifyNotesAccess: true) { store, now in
                    [try await store.createFolder(name: name, parentID: parentID, at: now)]
                }
            },
            renameFolder: { [weak self] id, name in
                self?.write("Rename Folder", verifyNotesAccess: true) { store, now in
                    [try await store.renameFolder(id: id, name: name, at: now)]
                }
            },
            deleteFolder: { [weak self] id in
                self?.write("Delete Folder") { store, now in [try await store.deleteFolder(id: id, at: now)] }
            },
            renameTag: { [weak self] id, path in
                guard let self, let old = tagPath(id) else { return }
                tagWrite { try await $0.renameTag(from: old, to: OrganizationRules.normalizedTag(path)) }
            },
            deleteTag: { [weak self] id in
                guard let self, let path = tagPath(id) else { return }
                tagWrite { try await $0.deleteTag(path: path) }
            },
            restore: { [weak self] ids in self?.restoreTrashRows(ids) },
            deleteNow: { [weak self] id in self?.deleteTrashRow(id) },
            emptyTrash: { [weak self] in self?.emptyTrash() },
            deleteChat: { [weak self] id in self?.deleteChatImmediately(id) })
        actions.memories = { [weak self] in self?.memories(goingWith: $0) }
        return actions
    }

    /// Empty Trash: every trashed note and chat through `LocalStore.emptyTrash` (add-ask D58). The chats it erased
    /// close and leave Quick Ask and the toasts, as Keep chats' do, even when a check after their purge fails.
    func emptyTrash() {
        guard state.allowsEmptyTrash, let store else { return }
        let graphRevisions = Dictionary(
            uniqueKeysWithValues: state.trash.compactMap { row in
                row.target.ownerRevision.map { (row.id, $0) }
            })
        Task {
            let commit = EraseCommit()
            do {
                try await store.emptyTrash(
                    confirmingGraphIdentities: graphRevisions, onChatsPurged: { commit.chats = $0 },
                    onErase: { commit.erased = true })
            } catch {
                eraseFailed(error, after: commit, .trash)
            }
            host.personalizationChanged()
            if commit.chats.isEmpty {
                await reload()
            } else {
                await chatsExpired(commit.chats)
            }
        }
    }

    /// What an erase committed, kept across a later failure.
    @MainActor private final class EraseCommit {
        var erased = false
        var chats: [String] = []
    }

    /// An erase that threw. Nothing was changed until something was erased; after that, saying so would be false.
    private func eraseFailed(
        _ error: any Error, after commit: EraseCommit, _ erasure: NoticeCatalog.LibraryOutcome.Erasure
    ) {
        HaloLog.store.notice("library write failed reason=\(DictationHistory.reason(error), privacy: .public)")
        host.postOutcome(commit.erased ? .erasureIncomplete(erasure) : .changeNotMade(Self.refusal(error)))
    }

    private func restoreTrashRows(_ rowIDs: [String]) {
        let rows = state.trashRows.filter { rowIDs.contains($0.id) }
        if let row = rows.first, rows.count == 1, row.target.itemKind == .chat {
            let didRestore: @MainActor () -> Void = { [weak self] in self?.state.selection.remove(row.id) }
            write("Put Back Chat", onSuccess: didRestore) { store, now in
                [try await store.restoreConversation(id: row.itemID, at: now)]
            }
        } else if !rows.contains(where: { $0.target.itemKind == .chat }) {
            restore(rows.map(\.id))
        }
    }

    private func deleteTrashRow(_ rowID: String) {
        guard let row = state.trashRows.first(where: { $0.id == rowID }) else { return }
        if row.target.itemKind == .chat {
            deleteChatImmediately(row.itemID, requiringTrash: true)
            return
        }
        // Not undoable; the confirmation says so (D13). A restored or already purged item is left as it is.
        guard let store else { return }
        Task {
            let commit = EraseCommit()
            do {
                if let revision = row.target.ownerRevision {
                    try await store.deleteGraphIdentityNow(
                        id: row.itemID, expectedRevision: revision, onErase: { commit.erased = true })
                    state.selection.remove(rowID)
                } else if let itemKind = row.target.itemKind, let kind = Self.trashKind(itemKind),
                    try await store.deleteTrashedItem(
                        id: row.itemID, kind: kind, onErase: { commit.erased = true })
                {
                    state.selection.remove(rowID)
                }
            } catch {
                if commit.erased { state.selection.remove(rowID) }
                eraseFailed(error, after: commit, .item)
            }
            if commit.erased, row.target.itemKind?.isTrashOnly == true { host.personalizationChanged() }
            await reload()
        }
    }

    @ObservationIgnored private var noticeUndo: (token: UndoToken?, sets: [String])?
    private var noticeSerial = 0

    private func showNotice(_ kinds: [ItemKind], sets: [String], token: UndoToken?) {
        guard !sets.isEmpty else { return }
        noticeSerial += 1
        noticeUndo = (token, sets)
        state.notice = nil
        state.trashNotice = .movedToTrash(kinds, serial: noticeSerial)
    }

    /// The notice's Undo: the same change as Edit › Undo Move to Trash, which it removes, so the two never both run.
    func undoNotice() {
        state.trashNotice = nil
        guard let pending = noticeUndo else { return }
        noticeUndo = nil
        if let token = pending.token { undoManager()?.removeAllActions(withTarget: token) }
        let sets = pending.sets
        revert(name: "Put Back", in: undoManager()) { sets }
    }

    /// Runs one store write, registers its Undo under `name` (nil: not undoable), then reloads. The write returns the
    /// change sets it recorded, in order. Its sheet or confirmation has already closed, so a refusal the window could
    /// not predict (a name taken since, a folder child's name) is reported by the toast owner.
    /// An empty notice kind list uses the single-item wording for a record outside the library collections.
    private func write(
        _ name: String?, onSuccess: @escaping @MainActor () -> Void = {}, notice kinds: [ItemKind]? = nil,
        touchesDictations: Bool = false, verifyNotesAccess: Bool = false,
        _ operation: @escaping @Sendable (LocalStore, Date) async throws -> [String]
    ) {
        guard let store else { return }
        Task {
            do {
                if verifyNotesAccess {
                    guard let notes else { return }
                    if !notes.canWriteNotes() {
                        guard await notes.verifyRecovery(), notes.canWriteNotes() else { return }
                    }
                }
                let sets = try await operation(store, Date())
                if let name, !sets.isEmpty {
                    let token = registerUndo(name: name) { sets }
                    if let kinds { showNotice(kinds, sets: sets, token: token) }
                }
                if touchesDictations { host.dictationsChanged() }
                onSuccess()
            } catch {
                HaloLog.store.notice("library write failed reason=\(DictationHistory.reason(error), privacy: .public)")
                host.postOutcome(.changeNotMade(Self.refusal(error)))
            }
            await reload()
        }
    }

    /// The library opened and the notes exist (add-notes-editor D13, D18): New Note and the switcher's Create note
    /// open notes in `context`, the tag actions run through its coordinator, and that coordinator's Undo notices
    /// show in this window.
    func attachNotes(_ context: NoteViewContext) {
        let coordinator = context.coordinator
        notes = coordinator
        coordinator.undoNotice = { [weak self] notice in self?.host.postOutcome(notice) }
        host.newNote = { [weak context] folderID in
            guard let context else { return }
            Task { await context.newNote(folderID: folderID) }
        }
        host.createNote = { [weak context] title in
            guard let context else { return }
            Task { await context.follow(target: title, anchor: nil) }
        }
    }

    /// File › New Note (⌘N): "Untitled" in the folder the window shows, if any, opened with its title selected (D7).
    func newNote() {
        if case .folder(let id) = state.destination { host.newNote(id) } else { host.newNote(nil) }
    }

    private func tagPath(_ id: String) -> String? {
        state.snapshot.tags.first { $0.id == id }?.path
    }

    /// A tag action through the coordinator, which saves and holds open notes and registers the Undo (D13, D15). A
    /// refusal is shown as `write` shows one.
    private func tagWrite(_ operation: @escaping @MainActor (NotesCoordinator) async throws -> Void) {
        guard let notes else { return }
        Task {
            do {
                try await operation(notes)
            } catch {
                HaloLog.store.notice("library write failed reason=\(DictationHistory.reason(error), privacy: .public)")
                host.postOutcome(.changeNotMade(Self.refusal(error)))
            }
            await reload()
        }
    }

    /// The notice sentence for a write the store refused or could not make. Never names user text.
    static func refusal(_ error: any Error) -> NoticeCatalog.LibraryOutcome.Refusal {
        switch error as? StoreError {
        case .tagExists: .tagExists
        case .invalidFolder: .invalidFolder
        case .invalidTag: .invalidTag
        default: .failed
        }
    }

    // MARK: Undo and Redo (D12)

    /// The window owns this Undo registration so it stays available after the meeting page is popped. A meeting
    /// deleted from its toast before the main window exists keeps its Undo until the window has an undo manager.
    func meetingDeleted(id: String, changeSet: String) {
        if registerUndo(name: "Delete Meeting", { [changeSet] }) == nil { pendingMeetingUndo.append(changeSet) }
        state.path.removeAll { $0 == .item(.meeting, id) }
        Task { await sayMemoriesGoing(with: [(.meeting, id)]) }
    }

    /// Registers the Undo of meetings deleted before the window existed, each as its own step, oldest first.
    private func registerPendingMeetingUndo() {
        guard !pendingMeetingUndo.isEmpty, let manager = undoManager() else { return }
        let changeSets = pendingMeetingUndo
        pendingMeetingUndo.removeAll()
        // The window attaches in one event, but the deletes were separate actions.
        let groupsByEvent = manager.groupsByEvent
        manager.groupsByEvent = false
        defer { manager.groupsByEvent = groupsByEvent }
        for changeSet in changeSets {
            manager.beginUndoGrouping()
            registerUndo(name: "Delete Meeting") { [changeSet] }
            manager.endUndoGrouping()
        }
    }

    /// What one Undo or Redo did: the change sets it recorded, and the outcome to report when part or all of it could
    /// not be reverted.
    private struct RevertOutcome {
        var recorded: [String] = []
        var failure: NoticeCatalog.LibraryOutcome.UndoFailure?
        var kept = false
    }

    /// Opens the note or meeting behind a graph node. Back returns to the page it was opened from.
    func openGraphSource(_ nodeKey: String) {
        let parts = nodeKey.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, let kind = ItemKind(rawValue: parts[0]), kind == .note || kind == .meeting else {
            return
        }
        state.open(.item(kind, parts[1]))
    }

    /// Erases a person or company after its confirmation. This is not undoable. Its page closes only once the record
    /// is gone, and a failure is always said.
    func forgetGraphIdentity(_ identity: GraphOwnerIdentity) async {
        let route = LibraryRoute.graphIdentity(identity.id)
        guard let store, state.registry.shipped.contains(.people), state.path.last == route else { return }
        let commit = EraseCommit()
        do {
            try await store.forgetGraphIdentity(
                id: identity.id, expectedRevision: identity.revision, at: Date(), onErase: { commit.erased = true })
        } catch {
            HaloLog.store.notice("library write failed reason=\(DictationHistory.reason(error), privacy: .public)")
            host.postOutcome(commit.erased ? .forgetIncomplete : .forgetRefused)
        }
        if commit.erased { state.path.removeAll { $0 == route } }
        await reload()
    }

    func registerGraphIdentityUndo(changeSetID: String, name: String) {
        registerUndo(name: name) { [changeSetID] }
    }

    /// A change to a memory on the window's undo stack. Returns the Undo of its toast, which takes the same entry off.
    /// `undone` runs when the window's own Undo was used first.
    func registerMemoryUndo(
        changeSetID: String, name: String, undone: @escaping @MainActor () -> Void
    ) -> @MainActor () -> Void {
        let manager = undoManager()
        let token = registerUndo(name: name) {
            undone()
            return [changeSetID]
        }
        return { [weak self] in
            if let token { manager?.removeAllActions(withTarget: token) }
            self?.revert(name: name, in: manager) { [changeSetID] }
        }
    }

    /// Forget erased a message or an answer in these chats, so their "Answer ready" toasts go. Everything that shows words
    /// reads again by itself (`followErasedWords`).
    func memoryForgotten(in chats: [String]) {
        for id in chats { askNotices?.chatDeleted(id) }
    }

    /// The registration's own target, so a Redo that would do nothing can be removed alone.
    private final class UndoToken {}

    /// Registers an Undo in `window` (nil: the main window's) that reverts the change sets `pending` yields. `LocalStore` is an actor, so the handler
    /// starts a task and, synchronously inside the handler, registers the inverse: NSUndoManager files a
    /// registration as Redo only while `isUndoing` is true. The inverse awaits that task and reverts the change sets
    /// it recorded, so Redo never waits on a registration made after an `await`.
    @discardableResult
    private func registerUndo(
        name: String, in window: UndoManager? = nil, _ pending: @escaping @MainActor () async -> [String]
    ) -> UndoToken? {
        guard let manager = window ?? undoManager() else { return nil }
        let token = UndoToken()
        // The handler holds the token, so the target lives as long as the registration does.
        manager.registerUndo(withTarget: token) { [weak self, weak manager, token] _ in
            if self?.noticeUndo?.token === token {
                self?.state.trashNotice = nil
                self?.noticeUndo = nil
            }
            withExtendedLifetime(token) { self?.revert(name: name, in: manager, pending) }
        }
        manager.setActionName(name)
        return token
    }

    /// Reverts the change sets. A change that can no longer be undone (a note in it was erased, or its names
    /// expired) or a field kept because it changed later is reported by the toast owner. A thrown write stops
    /// the group and keeps committed inverses. When nothing was recorded, the empty inverse is removed.
    private func revert(
        name: String, in manager: UndoManager?, _ pending: @escaping @MainActor () async -> [String]
    ) {
        let store = self.store
        let operation: NoticeCatalog.LibraryOutcome.Revert = manager?.isRedoing == true ? .redo : .undo
        let task = Task {
            var outcome = RevertOutcome()
            guard let store else { return outcome }
            for id in await pending().reversed() {
                do {
                    let result = try await store.undoChangeSet(id: id, at: Date())
                    if let next = result.recordedChangeSetID { outcome.recorded.append(next) }
                    switch result.state {
                    case .tombstone: outcome.failure = .erased
                    case .expired: outcome.failure = .expired
                    case .available, .undone: break
                    }
                    if !result.keptFields.isEmpty { outcome.kept = true }
                } catch MemoryError.saidByAnother {
                    outcome.failure = .inMemory
                    break
                } catch {
                    outcome.failure = .failed
                    HaloLog.store.notice(
                        "library undo failed reason=\(DictationHistory.reason(error), privacy: .public)")
                    break
                }
            }
            return outcome
        }
        let inverse = registerUndo(name: name, in: manager) { await task.value.recorded }
        Task {
            let outcome = await task.value
            if outcome.recorded.isEmpty, let inverse { manager?.removeAllActions(withTarget: inverse) }
            // Undo of Delete Meeting, or Redo of Restore, can bring back a meeting whose final pass Trash cancelled.
            if !outcome.recorded.isEmpty { await meetingPages?.coordinator?.queueWaitingPasses() }
            if let failure = outcome.failure {
                host.postOutcome(.revertUnavailable(operation, failure, partial: !outcome.recorded.isEmpty))
            } else if outcome.kept {
                host.postOutcome(.keptLaterChange(operation))
            }
            host.dictationsChanged()
            await reload()
            if let index = state.path.firstIndex(where: { route in
                guard case .item(.chat, let id) = route else { return false }
                return state.trash.contains { $0.kind == .chat && $0.id == id }
            }) {
                while state.path.count > index { state.back() }
            }
        }
    }

    // MARK: Kinds

    /// A stored meeting state as the ledger shows it (DESIGN.md "Meeting list").
    static func phase(_ state: MeetingState) -> MeetingPhase {
        switch state {
        case .recording: .recording
        case .paused: .paused
        case .processing, .interrupted: .writing
        case .done: .done
        case .failed: .failed(stoppedMilliseconds: 0)
        }
    }

    static func scope(_ kind: ItemKind) -> SearchScope? {
        switch kind {
        case .chat: .chat
        case .note: .note
        case .meeting: .meeting
        case .dictation: .dictation
        case .word, .spelling, .suggestion, .snippet: nil
        }
    }

    static func scopes(_ kinds: Set<ItemKind>) -> Set<SearchScope> { Set(kinds.compactMap(scope)) }

    private static func kind(_ trash: TrashKind) -> ItemKind {
        switch trash {
        case .note: .note
        case .meeting: .meeting
        case .chat: .chat
        case .dictation: .dictation
        case .word: .word
        case .spelling: .spelling
        case .suggestion: .suggestion
        case .snippet: .snippet
        }
    }

    private static func trashKind(_ kind: ItemKind) -> TrashKind? {
        switch kind {
        case .note: .note
        case .meeting: .meeting
        case .chat: .chat
        case .word: .word
        case .spelling: .spelling
        case .suggestion: .suggestion
        case .snippet: .snippet
        case .dictation: .dictation
        }
    }

    private nonisolated static func kind(_ scope: SearchScope) -> ItemKind {
        switch scope {
        case .note: .note
        case .meeting: .meeting
        case .dictation: .dictation
        case .chat: .chat
        }
    }

    private static func group(_ group: SearchGroup) -> SearchGroupValue {
        let kind = kind(group.kind)
        return SearchGroupValue(
            kind: kind,
            hits: group.hits.map { hit in
                SearchHitValue(
                    id: hit.id, kind: kind, title: hit.title, createdAt: hit.createdAt, excerpt: hit.excerpt,
                    versionID: hit.versionID)
            },
            total: group.total)
    }
}
