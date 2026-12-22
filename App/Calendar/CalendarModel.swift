import AppKit
import HaloCore
import HaloUI
import Observation

/// The four views of the Calendar section (add-calendar-views D2).
nonisolated enum CalendarViewKind: String, Sendable, CaseIterable {
    case day, week, month, year
}

/// What the section shows: a view and its visible interval (in Day and Week, the days at least half visible on the
/// strip).
nonisolated struct CalendarPeriod: Hashable, Sendable {
    var view: CalendarViewKind
    var interval: DateInterval
}

/// An object on the grid that can be selected or has its own popover (D31).
nonisolated enum CalendarObjectKey: Hashable, Sendable {
    case event(OccurrenceKey)
    case halo(CalendarHaloKind, String)
}

/// The vertical place in Day and Week (D10): the minute of the day at the grid's top edge, kept across reloads and
/// re-applied after layout, so a block inserted above never moves what the user is looking at.
nonisolated struct CalendarScrollAnchor: Hashable, Sendable {
    var periodStart: Date
    var minute: Int
}

/// The day strip's horizontal place (D27): the leading day, how far the strip sits past it as a fraction of a
/// column, and the day a settle spring in flight is carrying it to. A reload never writes it.
nonisolated struct CalendarStripPosition: Hashable, Sendable {
    var leadingDay: Date
    var fraction: Double = 0
    var settleTarget: Date?
}

/// The accessibility display options the calendar draws with (D24, popovers' Increase Contrast requirement). They
/// reach HaloUI as explicit inputs, because SwiftUI's environment values are get-only and tests must set them.
nonisolated struct CalendarAccessibility: Equatable, Sendable {
    var reduceMotion: Bool
    var increaseContrast: Bool

    @MainActor static func current() -> CalendarAccessibility {
        let workspace = NSWorkspace.shared
        return CalendarAccessibility(
            reduceMotion: workspace.accessibilityDisplayShouldReduceMotion,
            increaseContrast: workspace.accessibilityDisplayShouldIncreaseContrast)
    }
}

/// The Calendar section's state (D10, review N1): the drawn occurrences and Halo items, the selection and the open
/// popover by key, the scroll anchor, the strip position, the all-day strip, the slot cursor and the search query.
/// Each fetch the service applies reaches the drawn occurrences as a diff by occurrence key (`CalendarDiff`), with a
/// motion per changed block (D24); a reload writes none of the user's place, and clears a selection only when its
/// event left the range with no popover open on it.
@MainActor @Observable final class CalendarModel {
    private(set) var period: CalendarPeriod
    /// The drawn occurrences of the period and its prefetch; replaced only when a fetch changed something.
    private(set) var occurrences: [OccurrenceKey: CalendarOccurrence] = [:]
    /// `occurrences` holds what a finished read of the period found. The service has the read one step earlier, when
    /// the events it found are not drawn yet.
    private(set) var hasReadPeriod = false
    /// Halo's items in the same interval, from every source with one (D7, D29).
    private(set) var haloItems: [CalendarHaloItem] = []
    /// A successful dictation refresh can change words beyond the grid's 200-character preview.
    private(set) var dictationContentRevision = 0
    /// The last reload's motion per changed block, and a count that moves once per reload that animates.
    private(set) var blockMotion: [OccurrenceKey: CalendarBlockMotion] = [:]
    private(set) var motionGeneration = 0

    var selection: CalendarObjectKey? {
        didSet {
            if selection != nil { focusedMore = nil }
            if oldValue != selection, period.view == .day { readPresentedEvent() }
        }
    }
    /// The object whose popover is open; a reload never closes it (D14).
    var openPopover: CalendarObjectKey? {
        get { popoverTarget }
        set {
            guard newValue != popoverTarget else { return }
            forgetWeekPresentation()
            if case .event(let key)? = newValue { weekPopoverOrigin = key } else { weekPopoverOrigin = nil }
            if newValue == nil { weekEventRouter = nil }
            popoverTarget = newValue
            readPresentedEvent()
        }
    }
    private var popoverTarget: CalendarObjectKey?
    private var weekPopoverOrigin: OccurrenceKey?
    private(set) var resolvedWeekMove: CalendarOccurrence?
    private(set) var deletedWeekEvent: OccurrenceKey?
    var weekPopoverNavigation: OccurrenceKey?
    private(set) var presentedEventDetail: CalendarEventDetail?
    /// The first read of the shown event's notes, invitees and alerts is under way: its rows draw skeleton lines.
    private(set) var isReadingEventDetail = false
    /// The meetings recorded from an event and the notes that link to them (add-small-requests D1); nil without a
    /// library. Read when an event's details show, never for the grid.
    @ObservationIgnored var readEventLinks: CalendarEventLinkReader?
    var scrollAnchor: CalendarScrollAnchor
    var stripPosition: CalendarStripPosition
    /// The all-day strip's "+N more" open state (D4).
    var allDayExpanded = false
    /// The empty slot the keyboard cursor sits on, by its start.
    var slotCursor: Date? { didSet { if slotCursor != nil { focusedMore = nil } } }
    /// The "+N more" block Tab reached, by the first event it hides (D20).
    var focusedMore: OccurrenceKey?
    var query = ""

    private(set) var reduceMotion: Bool
    private(set) var increaseContrast: Bool

    @ObservationIgnored let service: CalendarService
    @ObservationIgnored private let haloSources: [any CalendarHaloItemSource]
    @ObservationIgnored private let accessibility: @MainActor () -> CalendarAccessibility
    @ObservationIgnored private var drawn = CalendarModel.emptyDrawn()
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var haloGeneration = 0
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var observer: (any NSObjectProtocol)?
    @ObservationIgnored private var detailRead: Task<Void, Never>?
    @ObservationIgnored private var detailKey: OccurrenceKey?
    @ObservationIgnored private var detailGeneration: Int?
    private var lastWeekEvent: CalendarOccurrence?
    @ObservationIgnored private var weekPresentation: UUID?
    @ObservationIgnored private var weekEventRouter: (any CalendarLinkRouter)?
    @ObservationIgnored weak var stripCoordinator: CalendarStripRepresentable.Coordinator?
    @ObservationIgnored weak var weekStrip: CalendarStripState?
    private var dayLedgerCalendar: Calendar?
    private var dayLedgerShowsDeclined = false
    private var presentedDayLedgerKey: OccurrenceKey?
    @ObservationIgnored private var dayLedgerPresentation: UUID?
    @ObservationIgnored private var lastDayLedgerEvent: CalendarOccurrence?
    private(set) var deletedDayLedgerEvent: CalendarOccurrence?
    @ObservationIgnored private let workspaceCenter: NotificationCenter

    init(
        service: CalendarService, period: CalendarPeriod, haloSources: [any CalendarHaloItemSource] = [],
        accessibility: @escaping @MainActor () -> CalendarAccessibility = CalendarAccessibility.current,
        workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter
    ) {
        self.service = service
        self.period = period
        self.haloSources = haloSources
        self.accessibility = accessibility
        self.workspaceCenter = workspaceCenter
        scrollAnchor = CalendarScrollAnchor(periodStart: period.interval.start, minute: 0)
        stripPosition = CalendarStripPosition(leadingDay: period.interval.start)
        let options = accessibility()
        reduceMotion = options.reduceMotion
        increaseContrast = options.increaseContrast
        observer = workspaceCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.readAccessibility() }
        }
        for source in haloSources {
            tasks.append(
                Task { [weak self] in
                    for await _ in source.changes() { await self?.reloadHaloItems() }
                })
        }
        service.show(period.interval, scale: Self.scale(period.view))
        rebuild()
        service.onHiddenCalendarIDsChanged = { [weak self] in self?.reload() }
        observeService()
        tasks.append(Task { [weak self] in await self?.reloadHaloItems() })
    }

    isolated deinit {
        detailRead?.cancel()
        if let weekPresentation {
            let store = service.store
            Task { await store.forget(weekPresentation) }
        }
        if let dayLedgerPresentation {
            let store = service.store
            Task { await store.forget(dayLedgerPresentation) }
        }
        for task in tasks { task.cancel() }
        if let observer { workspaceCenter.removeObserver(observer) }
    }

    /// The interval the drawn occurrences and Halo items cover: the period plus the service's prefetch (D9).
    var drawnInterval: DateInterval {
        CalendarService.fetchInterval(for: period.interval, scale: Self.scale(period.view))
    }

    var hiddenCalendars: Set<HiddenCalendar> { service.hidden }

    var sourcedKinds: Set<CalendarHaloKind> { Set(haloSources.map(\.kind)) }

    func searchHaloItems(in interval: DateInterval, kinds: Set<CalendarHaloKind>) async -> [CalendarHaloItem] {
        var items: [CalendarHaloItem] = []
        for source in haloSources where kinds.contains(source.kind) {
            guard !Task.isCancelled else { return [] }
            items += (try? await source.items(in: interval)) ?? []
        }
        return items
    }

    func setHiddenCalendars(_ hidden: Set<HiddenCalendar>) {
        guard hidden != service.hidden else { return }
        service.setHidden(hidden)
        reload()
    }

    /// Shows another period or view. A period change is its own transition (D24, D27), so the drawn occurrences are
    /// replaced without block motion; the selection, strip position, scroll minute, all-day state, slot cursor and
    /// query stay.
    func show(_ period: CalendarPeriod, keepingWeekEvent key: OccurrenceKey? = nil) {
        guard period != self.period else { return }
        presentedDayLedgerKey = nil
        clearDayLedgerPresentation()
        if let key, period.view == .week, openPopover == .event(key), service.access == .fullAccess {
            weekPopoverNavigation = key
        } else {
            openPopover = nil
        }
        self.period = period
        scrollAnchor.periodStart = period.interval.start
        service.show(period.interval, scale: Self.scale(period.view))
        rebuild()
        readPresentedEvent()
        Task { await reloadHaloItems() }
    }

    /// Applies what the service holds now as a diff over the drawn occurrences (D10). Nothing observable changes for
    /// an unchanged fetch.
    func reload() {
        // A catalog change can resolve an existing hide preference without a sidebar click. Discard
        // its presentation before a cache miss can be mistaken for a move or deletion.
        if case .event(let key)? = openPopover, let event = resolvedWeekMove ?? occurrences[key] ?? lastWeekEvent,
            service.hiddenCalendarIDs.contains(event.calendarID)
        {
            openPopover = nil
            if selection == .event(key) { selection = nil }
        }
        defer { readPresentedEvent() }
        let interval = drawnInterval
        generation += 1
        defer { updateHasReadPeriod() }
        guard
            let diff = drawn.apply(generation: generation, interval: interval, items: currentItems(in: interval)),
            !diff.isEmpty
        else { return }
        occurrences = drawn.items
        let motions = diff.motions(reduceMotion: reduceMotion)
        if !motions.isEmpty {
            blockMotion = motions
            motionGeneration += 1
        }
        if case .event(let key)? = selection, diff.leftRange.contains(key), presentedDayLedgerKey != key {
            clearSelectionSilently()
        }
    }

    /// A nil calendar means the Day ledger is not visible. Names are never fetched for a hidden ledger.
    func setDayLedgerDisplay(calendar: Calendar?, showDeclined: Bool) {
        if dayLedgerCalendar != calendar { dayLedgerCalendar = calendar }
        if dayLedgerShowsDeclined != showDeclined { dayLedgerShowsDeclined = showDeclined }
        if period.view == .day { readPresentedEvent() }
    }

    var dayLedgerEvent: CalendarOccurrence? {
        guard let calendar = dayLedgerCalendar, period.view == .day, service.access == .fullAccess,
            case .event(let key)? = selection, let event = occurrences[key],
            dayLedgerShowsDeclined || event.ownStatus != .declined
        else { return nil }
        let projected = CalendarWeekGrid.project(event, to: calendar.timeZone)
        return CalendarOccurrenceCache.overlaps(projected, period.interval) ? projected : nil
    }

    var dayLedgerLostAccess: Bool {
        guard period.view == .day, dayLedgerCalendar != nil, service.access != .fullAccess,
            let key = presentedDayLedgerKey
        else { return false }
        return selection == .event(key)
    }

    func weekPopoverEvent(for key: OccurrenceKey, in calendar: Calendar) -> CalendarOccurrence? {
        guard service.access == .fullAccess, openPopover == .event(key), let event = occurrences[key] else {
            return nil
        }
        return CalendarWeekGrid.project(event, to: calendar.timeZone)
    }

    func weekPopoverMove(for key: OccurrenceKey, in calendar: Calendar) -> CalendarOccurrence? {
        guard service.access == .fullAccess, period.view == .week, openPopover == .event(key) else { return nil }
        let drawn = weekPopoverEvent(for: key, in: calendar)
        guard let event = drawn ?? resolvedWeekMove.map({ CalendarWeekGrid.project($0, to: calendar.timeZone) })
        else { return nil }
        if let weekStrip {
            let isVisible = weekStrip.visibleDays.contains { day in
                guard let interval = calendar.dateInterval(of: .day, for: day) else { return false }
                return CalendarOccurrenceCache.overlaps(event, interval)
            }
            return isVisible && drawn != nil ? nil : event
        }
        return drawn != nil && CalendarOccurrenceCache.overlaps(event, period.interval) ? nil : event
    }

    /// The native child keeps its opening key even when EventKit changes the occurrence's identity.
    func weekPopoverKey(openedAt origin: OccurrenceKey) -> OccurrenceKey? {
        guard weekPopoverOrigin == origin, case .event(let key)? = popoverTarget else { return nil }
        return key
    }

    func beginWeekPopover(for key: OccurrenceKey, router: (any CalendarLinkRouter)?) {
        weekEventRouter = router
        openPopover = .event(key)
    }

    /// An arrow moved the open event popover to another event (D12): the same native child, another occurrence.
    func moveEventPopover(to key: OccurrenceKey) {
        guard case .event(let current)? = popoverTarget, current != key, occurrences[key] != nil else { return }
        forgetWeekPresentation()
        popoverTarget = .event(key)
        readPresentedEvent()
    }

    private func forgetWeekPresentation() {
        if let weekPresentation {
            let store = service.store
            Task { await store.forget(weekPresentation) }
        }
        weekPresentation = nil
        lastWeekEvent = nil
        resolvedWeekMove = nil
        deletedWeekEvent = nil
        weekPopoverNavigation = nil
    }

    func lastPresentedWeekEvent(for key: OccurrenceKey, in calendar: Calendar) -> CalendarOccurrence? {
        guard service.access == .fullAccess, openPopover == .event(key),
            let event = lastWeekEvent, event.key == key
        else { return nil }
        return CalendarWeekGrid.project(event, to: calendar.timeZone)
    }

    /// Reads every Halo item source over the drawn interval; a source that fails keeps the items it had.
    func reloadHaloItems() async {
        haloGeneration += 1
        let started = haloGeneration
        let interval = drawnInterval
        var items: [CalendarHaloItem] = []
        var dictationReadSucceeded = false
        for source in haloSources {
            do {
                items += try await source.items(in: interval)
                if source.kind == .dictation { dictationReadSucceeded = true }
            } catch {
                items += haloItems.filter { $0.kind == source.kind }
            }
        }
        guard started == haloGeneration else { return }
        if items != haloItems { haloItems = items }
        if dictationReadSucceeded { dictationContentRevision += 1 }
        if case .halo(let kind, let id)? = selection, !items.contains(where: { $0.kind == kind && $0.id == id }) {
            clearSelectionSilently()
        }
    }

    // MARK: Private

    /// Names belong to an open popover or the visible Day ledger, not the prefetch cache.
    private func readPresentedEvent() {
        // After revocation keep only the selection identity, never a copy of the event or its detail.
        let ledgerKey = dayLedgerEvent?.key
        if let ledgerKey, let occurrence = occurrences[ledgerKey] {
            if presentedDayLedgerKey != ledgerKey || deletedDayLedgerEvent != nil { clearDayLedgerPresentation() }
            presentedDayLedgerKey = ledgerKey
            lastDayLedgerEvent = occurrence
            if dayLedgerPresentation == nil { dayLedgerPresentation = UUID() }
        } else if dayLedgerLostAccess {
            clearDayLedgerPresentation()
        } else if period.view == .day, dayLedgerCalendar != nil, let previous = lastDayLedgerEvent,
            selection == .event(previous.key), occurrences[previous.key] == nil,
            !service.hiddenCalendarIDs.contains(previous.calendarID)
        {
            if deletedDayLedgerEvent == nil { resolveMissingDayLedgerEvent(previous) }
            return
        } else {
            let hadSelection = presentedDayLedgerKey.map { selection == .event($0) } ?? false
            presentedDayLedgerKey = nil
            clearDayLedgerPresentation()
            if hadSelection, case .event(let key)? = selection, occurrences[key] == nil {
                clearSelectionSilently()
            }
        }
        let next: OccurrenceKey?
        if service.access != .fullAccess {
            lastWeekEvent = nil
            if resolvedWeekMove != nil { resolvedWeekMove = nil }
            if deletedWeekEvent != nil { deletedWeekEvent = nil }
            next = nil
        } else if period.view == .day {
            next = ledgerKey
        } else if case .event(let key)? = openPopover, period.view == .week || period.view == .month {
            next = key
        } else {
            next = nil
        }
        // Day, Week and Month use the full cache. Private rows can change without a change to a drawn occurrence.
        let generation = next == nil ? nil : service.cache.latestGeneration
        guard next != detailKey || generation != detailGeneration else { return }
        if next != detailKey { presentedEventDetail = nil }
        detailKey = next
        detailGeneration = generation
        detailRead?.cancel()
        isReadingEventDetail = false
        guard let next, deletedWeekEvent != next else { return }
        if period.view != .day, weekPresentation == nil { weekPresentation = UUID() }
        let presentation = period.view == .day ? dayLedgerPresentation : weekPresentation
        let service = self.service
        guard let occurrence = occurrences[next] else {
            // A far move has no block in the prefetch. Absence alone says nothing about what happened.
            guard let previous = lastWeekEvent, previous.key == next else { return }
            detailRead = Task { [weak self] in
                guard !Task.isCancelled else { return }
                let result = await service.resolve(previous, presentation: presentation)
                guard !Task.isCancelled, let self, service.access == .fullAccess else { return }
                switch result {
                case .hidden:
                    openPopover = nil
                    if selection == .event(next) { selection = nil }
                case .deleted:
                    resolvedWeekMove = nil
                    deletedWeekEvent = next
                    await weekEventRouter?.perform(.forgetRecordIntent(next))
                case .present(let current), .readOnly(let current):
                    if service.hiddenCalendarIDs.contains(current.calendarID) {
                        openPopover = nil
                        if selection == .event(next) { selection = nil }
                    } else if current.key != next {
                        followResolvedWeekEvent(current, replacing: next)
                    }
                case .moved(let current):
                    // Resolve either found the unique external-ID and date match, or refreshed an existing
                    // object. Only a move of the same series can change the date part of the key.
                    if current.key.instance != next.instance {
                        guard next.instance != .single, current.key.instance != .single,
                            current.key.itemID == next.itemID, current.externalID == previous.externalID
                        else { return }
                    }
                    followResolvedWeekEvent(current, replacing: next)
                case .accessLost, .unresolved:
                    break
                }
            }
            return
        }
        if period.view != .day {
            lastWeekEvent = occurrence
            if resolvedWeekMove != nil { resolvedWeekMove = nil }
        }
        isReadingEventDetail =
            presentedEventDetail == nil && (occurrence.hasNotes || occurrence.hasInvitees || occurrence.hasAlarms)
        detailRead = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let detail = await service.detail(for: occurrence, presentation: presentation)
            guard !Task.isCancelled, let self else { return }
            isReadingEventDetail = false
            guard service.access == .fullAccess else { return }
            // A failed refresh is not proof that the event was deleted. Keep the rows that are already visible.
            if let detail, detail.key == next, detail != presentedEventDetail { presentedEventDetail = detail }
        }
    }

    private func clearDayLedgerPresentation() {
        lastDayLedgerEvent = nil
        if deletedDayLedgerEvent != nil { deletedDayLedgerEvent = nil }
        if let presentation = dayLedgerPresentation {
            dayLedgerPresentation = nil
            detailRead?.cancel()
            detailKey = nil
            detailGeneration = nil
            presentedEventDetail = nil
            let store = service.store
            Task { await store.forget(presentation) }
        }
    }

    private func resolveMissingDayLedgerEvent(_ previous: CalendarOccurrence) {
        let generation = service.cache.latestGeneration
        guard detailKey != nil || detailGeneration != generation else { return }
        detailKey = nil
        detailGeneration = generation
        presentedEventDetail = nil
        detailRead?.cancel()
        let service = self.service
        let presentation = dayLedgerPresentation
        detailRead = Task { [weak self] in
            let result = await service.resolve(previous, presentation: presentation)
            guard !Task.isCancelled, let self, dayLedgerPresentation == presentation,
                service.access == .fullAccess
            else { return }
            if case .deleted = result, let calendar = dayLedgerCalendar {
                deletedDayLedgerEvent = CalendarWeekGrid.project(previous, to: calendar.timeZone)
            } else {
                clearSelectionSilently()
            }
        }
    }

    private func followResolvedWeekEvent(_ event: CalendarOccurrence, replacing key: OccurrenceKey) {
        if service.hiddenCalendarIDs.contains(event.calendarID) {
            openPopover = nil
            if selection == .event(key) { selection = nil }
            return
        }
        if resolvedWeekMove != event { resolvedWeekMove = event }
        guard event.key != key else { return }
        // Keep the native child and the store's held presentation. A new key invalidates the private rows
        // and any pending action captured from the old key.
        if selection == .event(key) { selection = .event(event.key) }
        lastWeekEvent = event
        popoverTarget = .event(event.key)
        readPresentedEvent()
    }

    /// A selection whose object left the range clears with no announcement, unless its popover is open (D10, D14).
    private func clearSelectionSilently() {
        guard openPopover != selection else { return }
        selection = nil
    }

    private func rebuild() {
        drawn = Self.emptyDrawn()
        let interval = drawnInterval
        generation += 1
        _ = drawn.apply(generation: generation, interval: interval, items: currentItems(in: interval))
        if drawn.items != occurrences { occurrences = drawn.items }
        updateHasReadPeriod()
        if case .event(let key)? = selection, occurrences[key] == nil { clearSelectionSilently() }
    }

    private func updateHasReadPeriod() {
        let hasRead = service.hasRead(period.interval)
        if hasRead != hasReadPeriod { hasReadPeriod = hasRead }
    }

    private func currentItems(in interval: DateInterval) -> [OccurrenceKey: CalendarOccurrence] {
        let cache = period.view == .year ? service.yearCache : service.cache
        return Dictionary(cache.occurrences(in: interval).map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Reloads after every change to the service's occurrences, on the main actor.
    private func observeService() {
        withObservationTracking {
            _ = service.cache
            _ = service.yearCache
            _ = service.access
            _ = service.calendars
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.reload()
                self?.observeService()
            }
        }
    }

    private func readAccessibility() {
        let options = accessibility()
        if options.reduceMotion != reduceMotion { reduceMotion = options.reduceMotion }
        if options.increaseContrast != increaseContrast { increaseContrast = options.increaseContrast }
    }

    private static func scale(_ view: CalendarViewKind) -> CalendarService.Scale {
        switch view {
        case .day, .week: .days
        case .month: .month
        case .year: .year
        }
    }

    private static func emptyDrawn() -> CalendarDrawnSet<OccurrenceKey, CalendarOccurrence> {
        CalendarDrawnSet { occurrence in
            DateInterval(start: occurrence.start, end: max(occurrence.start, occurrence.end))
        }
    }
}
