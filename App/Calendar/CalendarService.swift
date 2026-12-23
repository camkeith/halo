import AppKit
import HaloCore
import HaloData
import Observation

/// The time source of the sync rules: the coalescing timer, the 60 s source refresh limit and the 5-minute cache drop.
/// Tests pass a clock they move by hand.
nonisolated struct CalendarSyncClock: Sendable {
    /// Time since a fixed origin.
    var now: @Sendable () -> Duration
    var sleep: @Sendable (Duration) async throws -> Void

    static var continuous: CalendarSyncClock {
        let clock = ContinuousClock()
        let origin = clock.now
        return CalendarSyncClock(now: { origin.duration(to: clock.now) }, sleep: { try await clock.sleep(for: $0) })
    }
}

/// The main-actor face of `CalendarStore` (add-calendar-views D9): access, the fetched occurrences of the shown
/// period with their prefetch, and the live sync rules. It observes the event store's change message only while a
/// calendar surface is visible (L6, review E11) and coalesces messages into one fetch (120 ms trailing, 500 ms cap, one
/// follow-up for a message during a fetch); it refetches on appear (E6) and on time zone, clock and day changes, calls
/// `refreshSourcesIfNecessary()` on activation, appear, wake and ⌘R (at most once a minute but for ⌘R, never on a
/// timer, E10), and drops event data 5 minutes after the last surface hides or at once when access is lost.
@MainActor @Observable final class CalendarService {
    /// How the shown period fetches: Day and Week keep 14 days loaded each side (the day strip, D27), Month and Year
    /// one period each side; Year reads light.
    enum Scale: Sendable, Equatable {
        case days, month, year
    }

    static let coalesceDelay = Duration.milliseconds(120)
    static let coalesceCap = Duration.milliseconds(500)
    static let sourcesInterval = Duration.seconds(60)
    static let dropAfter = Duration.seconds(300)
    static let prefetchDays = 14
    static let refetchAheadDays = 7

    private(set) var access: CalendarAccessState = .notDetermined
    /// Day, Week and Month occurrences.
    private(set) var cache = CalendarOccurrenceCache()
    /// Year's light occurrences.
    private(set) var yearCache = CalendarOccurrenceCache()
    /// Today's fetched events as stored; `todayOccurrences` draws them.
    private var fetchedToday: [CalendarOccurrence]?
    /// Changes drawn before the calendar reads them back (add-calendar-editing D8).
    private(set) var pending = CalendarPendingOverlay()
    private(set) var calendars: [CalendarInfo] = []
    private(set) var hidden: Set<HiddenCalendar> = []
    /// The last fetch failed ("Couldn't read your calendar.", D11); drawn occurrences stay.
    private(set) var fetchFailed = false
    private(set) var isVisible = false
    private(set) var skeletonDue = false

    /// The section's search snapshot lives outside the grid caches and must be purged in the same turn.
    @ObservationIgnored var onEventDataInvalidated: (() -> Void)?
    /// Publish a catalog-resolved visibility change to the drawn model after both caches are filtered.
    @ObservationIgnored var onHiddenCalendarIDsChanged: (() -> Void)?
    @ObservationIgnored let store: CalendarStore
    @ObservationIgnored private let clock: CalendarSyncClock
    @ObservationIgnored private var period: (interval: DateInterval, scale: Scale)?
    @ObservationIgnored private var today: DisplayDay?
    @ObservationIgnored private var observation: (any CalendarChangeObservation)?
    @ObservationIgnored private var coalescing: (count: Int, first: Duration, task: Task<Void, Never>)?
    @ObservationIgnored private var fetching = false
    @ObservationIgnored private var skeletonTask: Task<Void, Never>?
    @ObservationIgnored private var followUp = false
    /// A read started before a purge or visibility filter change cannot publish.
    @ObservationIgnored private var eventDataEpoch = 0 {
        didSet { onEventDataInvalidated?() }
    }
    /// A grid read started before a disjoint jump or depth change cannot restore the evicted window.
    @ObservationIgnored private var gridEpoch = 0
    /// A fetch started since the surface last appeared, so appearing need not start another.
    @ObservationIgnored private var fetchedSinceAppear = false
    @ObservationIgnored private var lastFetchCenter: Date?
    @ObservationIgnored private var lastSourcesRefresh: Duration?
    @ObservationIgnored private var dropTask: Task<Void, Never>?
    @ObservationIgnored private var dropDeadline: Duration?
    @ObservationIgnored private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []

    init(
        store: CalendarStore, clock: CalendarSyncClock = .continuous, center: NotificationCenter = .default,
        workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter
    ) {
        self.store = store
        self.clock = clock
        observe(center, NSApplication.didBecomeActiveNotification) { $0.appDidActivate() }
        observe(workspaceCenter, NSWorkspace.didWakeNotification) { $0.didWake() }
        observe(center, .NSSystemTimeZoneDidChange) { service in
            NSTimeZone.resetSystemTimeZone()
            service.timeDidChange()
        }
        observe(center, .NSSystemClockDidChange) { $0.timeDidChange() }
        observe(center, .NSCalendarDayChanged) { $0.timeDidChange() }
        Task { [weak self] in await self?.checkAccess() }
    }

    isolated deinit {
        coalescing?.task.cancel()
        dropTask?.cancel()
        skeletonTask?.cancel()
        observation?.cancel()
        for observer in observers { observer.center.removeObserver(observer.token) }
    }

    // MARK: Surface

    /// A calendar surface is visible when the Calendar section is selected (or the Day ledger shows) and the main
    /// window's occlusion state includes visible (review E11). Becoming visible counts as appearing.
    func updateVisibility(sectionShown: Bool, windowVisible: Bool) {
        let visible = sectionShown && windowVisible
        guard visible != isVisible else { return }
        expireEventDataIfDue()
        isVisible = visible
        if visible {
            fetchedSinceAppear = false
            dropTask?.cancel()
            dropTask = nil
            dropDeadline = nil
            Task { await appear() }
        } else {
            clearLoadingSkeleton()
            stopObserving()
            coalescing?.task.cancel()
            coalescing = nil
            scheduleDrop()
        }
    }

    /// The period the surface shows. Day and Week fetch ahead once the visible days have moved 7 days from the last
    /// fetch's center, or at once when they are not loaded; Month and Year fetch on each period change.
    func show(_ interval: DateInterval, scale: Scale) {
        let previous = period
        period = (interval, scale)
        if let previous, previous.interval != interval || previous.scale != scale {
            let oldWindow = Self.fetchInterval(for: previous.interval, scale: previous.scale)
            let window = Self.fetchInterval(for: interval, scale: scale)
            if (previous.scale == .year) != (scale == .year)
                || CalendarOccurrenceCache.intersection(oldWindow, window) == nil
            {
                gridEpoch += 1
                cache.removeAll()
                yearCache.removeAll()
                lastFetchCenter = nil
            }
        }
        guard isVisible else { return }
        switch scale {
        case .days:
            let moved = lastFetchCenter.map {
                abs(Self.days(from: $0, to: Self.center(interval))) >= Self.refetchAheadDays
            }
            if previous?.scale != .days || moved ?? true || !cache.covers(interval) { refetch() }
        case .month, .year:
            if previous?.scale != scale || previous?.interval != interval { refetch() }
        }
    }

    func setHidden(_ hidden: Set<HiddenCalendar>) {
        guard hidden != self.hidden else { return }
        self.hidden = hidden
        eventDataEpoch += 1
        let hiddenIDs = hiddenCalendarIDs
        cache.removeOccurrences(inCalendars: hiddenIDs)
        yearCache.removeOccurrences(inCalendars: hiddenIDs)
        fetchedToday = nil
        refetch()
    }

    var hiddenCalendarIDs: Set<String> {
        HiddenCalendar.resolvedIDs(hidden, in: calendars)
    }

    private struct DisplayDay: Equatable {
        let interval: DateInterval
        let zone: TimeZone
    }

    func showToday(_ interval: DateInterval?, in zone: TimeZone) {
        let day = interval.map { DisplayDay(interval: $0, zone: zone) }
        guard today != day else { return }
        today = day
        fetchedToday = nil
        refetch()
    }

    /// Today's visible events in display time, independent of the displayed period. Nil until read successfully.
    var todayOccurrences: [CalendarOccurrence]? {
        guard let today, let fetched = fetchedToday else { return nil }
        return drawn(fetched, in: today.interval)
            .map { CalendarWeekGrid.project($0, to: today.zone) }
            .filter { CalendarOccurrenceCache.overlaps($0, today.interval) }
    }

    /// A fetch's occurrences, in its order, with the waiting changes laid over them and without the draft. Events that
    /// start together keep one order, so the now and next line never swaps two of them.
    private func drawn(_ occurrences: [CalendarOccurrence], in interval: DateInterval) -> [CalendarOccurrence] {
        guard !pending.isEmpty else { return occurrences }
        let place = Dictionary(
            occurrences.enumerated().map { ($0.element.key, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let items = Dictionary(occurrences.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        return applyingPending(to: items, in: interval, draft: false).values.sorted {
            ($0.start, place[$0.key] ?? .max, $0.key.itemID) < ($1.start, place[$1.key] ?? .max, $1.key.itemID)
        }
    }

    /// `occurrences` with the waiting changes laid over them. The editor's unsaved event is drawn only on the grid.
    func applyingPending(
        to occurrences: [OccurrenceKey: CalendarOccurrence], in interval: DateInterval, draft: Bool = true
    ) -> [OccurrenceKey: CalendarOccurrence] {
        guard !pending.isEmpty else { return occurrences }
        var result = pending.apply(to: occurrences, in: interval)
        let hiddenIDs = hiddenCalendarIDs
        result = result.filter { !hiddenIDs.contains($0.value.calendarID) }
        if !draft { result[CalendarPendingOverlay.draftKey] = nil }
        return result
    }

    func updatePending(_ body: (inout CalendarPendingOverlay) -> Void) {
        var next = pending
        body(&next)
        if next != pending { pending = next }
    }

    /// A write finished: read the calendar again.
    func didWrite() {
        refetch()
    }

    /// A finished read covers `interval`, at either depth.
    func hasRead(_ interval: DateInterval) -> Bool { cache.covers(interval) || yearCache.covers(interval) }

    /// View › Refresh (⌘R): asks the accounts to sync whatever the minute limit, then refetches.
    func refreshCommand() {
        refreshSources(force: true)
        refetch()
    }

    /// Try Again after a failed fetch.
    func retry() {
        refetch()
    }

    // MARK: Access

    /// Show My Calendar (D11): asks for full access; a grant resets the store and fetches.
    @discardableResult func requestFullAccess() async -> CalendarAccessState {
        let check = await store.requestFullAccess()
        if apply(check) { refetch() }
        return access
    }

    /// Re-reads the authorization; true when full access changed.
    @discardableResult func checkAccess() async -> Bool {
        apply(await store.checkAccess())
    }

    func detail(for occurrence: CalendarOccurrence, presentation: UUID?) async -> CalendarEventDetail? {
        let hidden = self.hidden
        return await readPresentedEvent(fallback: nil) { store throws(CalendarReadNotAuthorized) in
            try await store.detail(for: occurrence, presentation: presentation, hidden: hidden)
        }
    }

    func resolve(_ occurrence: CalendarOccurrence, presentation: UUID?) async -> PopoverResolve {
        let hidden = self.hidden
        return await readPresentedEvent(fallback: .unresolved) { store throws(CalendarReadNotAuthorized) in
            try await store.resolve(occurrence, presentation: presentation, hidden: hidden)
        }
    }

    /// Search needs titles and dates, not detailed event fields. Its wider fetch never enters the grid caches.
    func searchEvents(in interval: DateInterval) async -> CalendarFetch? {
        guard !Task.isCancelled, isVisible, access == .fullAccess else { return nil }
        let epoch = eventDataEpoch
        do {
            let result = try await store.fetch(interval, hidden: hidden, depth: .light)
            guard !Task.isCancelled, isVisible, epoch == eventDataEpoch else { return nil }
            var shown = result
            shown.occurrences = drawn(result.occurrences, in: interval)
            return shown
        } catch let denied as CalendarReadNotAuthorized {
            if epoch == eventDataEpoch { _ = apply(denied.check) }
            return nil
        } catch {
            return nil
        }
    }

    private func readPresentedEvent<Value>(
        fallback: Value, read: (CalendarStore) async throws(CalendarReadNotAuthorized) -> Value
    ) async -> Value {
        guard access == .fullAccess else { return fallback }
        let epoch = eventDataEpoch
        do {
            let result = try await read(store)
            return epoch == eventDataEpoch ? result : fallback
        } catch {
            if epoch == eventDataEpoch { _ = apply(error.check) }
            return fallback
        }
    }

    /// The API meeting capture becomes a client of (D9): every calendar's occurrences overlapping `interval`, read on
    /// the store's utility queue, never on the main thread.
    func occurrences(overlapping interval: DateInterval) async -> [CalendarOccurrence] {
        await store.occurrences(overlapping: interval)
    }

    /// Reads the calendars when no fetch has brought them yet, so a new event always has them to choose from.
    func loadCalendars() async {
        guard calendars.isEmpty, access == .fullAccess else { return }
        let epoch = eventDataEpoch
        let read = await store.calendars()
        if calendars.isEmpty, epoch == eventDataEpoch, access == .fullAccess { take(read) }
    }

    func graphSourceAccess() async -> CalendarAccessState {
        _ = await checkAccess()
        return access
    }

    func graphSourceCalendars() async -> [CalendarInfo] {
        await store.storeDidChange()
        return await store.calendars()
    }

    func graphSourcePage(
        _ permit: CalendarGraphReadPermit, check: @escaping @Sendable () throws -> Void
    ) async throws -> [CalendarGraphInvitation] {
        try await store.graphPage(in: permit.interval, scope: permit.scope) {
            try permit.check()
            try check()
        }
    }

    // MARK: Private

    /// Appearing always refetches (review E6): cached occurrences stay drawn and the fetch diffs over them.
    private func appear() async {
        _ = await checkAccess()
        guard isVisible else { return }
        refreshSources(force: false)
        if !fetchedSinceAppear { refetch() }
    }

    private func appDidActivate() {
        Task {
            let changed = await checkAccess()
            guard isVisible else { return }
            refreshSources(force: false)
            if changed { refetch() }
        }
    }

    private func didWake() {
        guard isVisible else { return }
        refreshSources(force: false)
        refetch()
    }

    private func timeDidChange() {
        guard isVisible else { return }
        refetch()
    }

    /// The change message (also posted when the user changes access, per the EventKit header): re-read the calendars
    /// and the authorization, and coalesce a refetch.
    private func storeChanged() {
        Task { [store] in
            await store.storeDidChange()
            await checkAccess()
        }
        if fetching {
            followUp = true
            return
        }
        let now = clock.now()
        let count = (coalescing?.count ?? 0) + 1
        let first = coalescing?.first ?? now
        coalescing?.task.cancel()
        let wait = min(Self.coalesceDelay, first + Self.coalesceCap - now)
        let task = Task { [weak self, clock] in
            do { try await clock.sleep(wait) } catch { return }
            guard !Task.isCancelled else { return }
            self?.fireCoalesced()
        }
        coalescing = (count, first, task)
    }

    private func fireCoalesced() {
        guard let coalescing else { return }
        self.coalescing = nil
        let line = CalendarLogLine.changed(
            coalesced: coalescing.count, milliseconds: (clock.now() - coalescing.first).milliseconds)
        HaloLog.calendar.info("\(line, privacy: .public)")
        refetch()
    }

    /// Applies an authorization check: on any state but full access every cached occurrence is dropped and the
    /// observer removed (D11); with full access the observer runs while visible.
    private func apply(_ check: CalendarAccessCheck) -> Bool {
        let fullAccessChanged = (access == .fullAccess) != (check.state == .fullAccess)
        if check.state != access {
            HaloLog.calendar.info("\(CalendarLogLine.access(check.state), privacy: .public)")
            access = check.state
        }
        if check.state == .fullAccess {
            if isVisible { startObserving() }
        } else {
            stopObserving()
            coalescing?.task.cancel()
            coalescing = nil
            dropEventData()
            calendars = []
            fetchFailed = false
        }
        return fullAccessChanged || check.fullAccessChanged
    }

    private func startObserving() {
        guard observation == nil, isVisible, access == .fullAccess else { return }
        observation = store.observeChanges { [weak self] in self?.storeChanged() }
    }

    private func stopObserving() {
        observation?.cancel()
        observation = nil
    }

    private func refreshSources(force: Bool) {
        guard access == .fullAccess else { return }
        let now = clock.now()
        if !force, let last = lastSourcesRefresh, now - last < Self.sourcesInterval { return }
        lastSourcesRefresh = now
        Task { [store] in await store.refreshSourcesIfNecessary() }
    }

    /// One fetch at a time; a request during a fetch runs once after it, for the period shown then.
    private func refetch() {
        guard isVisible, access == .fullAccess, let period else { return }
        if fetching {
            followUp = true
            return
        }
        fetching = true
        if period.scale == .days, !cache.covers(period.interval) { scheduleLoadingSkeleton() }
        let interval = Self.fetchInterval(for: period.interval, scale: period.scale)
        if period.scale == .days { lastFetchCenter = Self.center(period.interval) }
        let scale = period.scale
        let hidden = self.hidden
        let today = self.today
        let epoch = eventDataEpoch
        let gridEpoch = self.gridEpoch
        fetchedSinceAppear = true
        Task { [weak self, store] in
            do {
                let result = try await store.fetch(interval, hidden: hidden, depth: scale == .year ? .light : .full)
                if let today, self?.canPublishToday(today, hidden: hidden, epoch: epoch) == true {
                    let todayRange = CalendarTimeRules.fetchInterval(for: today.interval, in: .current)
                    let todayResult: CalendarFetch?
                    // Now/Next needs reply status and notes-derived call links. Year shading has neither.
                    if scale != .year, interval.start <= todayRange.start, todayRange.end <= interval.end {
                        todayResult = result
                    } else {
                        do {
                            todayResult = try await store.fetch(todayRange, hidden: hidden, depth: .full)
                        } catch is CalendarFetchFailed {
                            todayResult = nil
                        }
                    }
                    if let self, let todayResult, canPublishToday(today, hidden: hidden, epoch: epoch) {
                        if fetchedToday != todayResult.occurrences { fetchedToday = todayResult.occurrences }
                    }
                }
                self?.finishFetch(result, epoch: epoch, gridEpoch: gridEpoch)
            } catch let denied as CalendarReadNotAuthorized {
                if let self, epoch == eventDataEpoch { _ = apply(denied.check) }
                self?.finishFetch(nil, epoch: epoch, gridEpoch: gridEpoch)
            } catch {
                self?.finishFetch(nil, epoch: epoch, gridEpoch: gridEpoch)
            }
        }
    }

    private func canPublishToday(_ day: DisplayDay, hidden: Set<HiddenCalendar>, epoch: Int) -> Bool {
        epoch == eventDataEpoch && isVisible && access == .fullAccess && today == day && self.hidden == hidden
    }

    private func finishFetch(_ result: CalendarFetch?, epoch: Int, gridEpoch: Int) {
        fetching = false
        clearLoadingSkeleton()
        defer {
            if followUp {
                followUp = false
                refetch()
            }
        }
        expireEventDataIfDue()
        guard epoch == eventDataEpoch, gridEpoch == self.gridEpoch, access == .fullAccess, let period else { return }
        if var result {
            // Keep the previous loaded edge while a nearby swipe's fetch is in flight, then trim to the
            // current prefetch. An older overlapping read can still fill the part the strip can use.
            let window = Self.fetchInterval(for: period.interval, scale: period.scale)
            guard let covered = CalendarOccurrenceCache.intersection(result.interval, window) else { return }
            result.interval = covered
            if period.scale == .year {
                yearCache.apply(result)
                yearCache.retain(in: window)
            } else {
                cache.apply(result)
                cache.retain(in: window)
            }
            take(result.calendars)
            let loaded = period.scale == .year ? yearCache.loaded : cache.loaded
            updatePending { $0.settle(generation: result.generation, interval: result.interval, loaded: loaded) }
            fetchFailed = false
        } else {
            fetchFailed = true
            // An error may mean access was revoked (eventStoreNotAuthorized, D11).
            Task { await checkAccess() }
        }
    }

    private func take(_ read: [CalendarInfo]) {
        guard read != calendars else { return }
        let previousHiddenIDs = hiddenCalendarIDs
        calendars = read
        let hiddenIDs = hiddenCalendarIDs
        cache.removeOccurrences(inCalendars: hiddenIDs)
        yearCache.removeOccurrences(inCalendars: hiddenIDs)
        if hiddenIDs != previousHiddenIDs { onHiddenCalendarIDsChanged?() }
    }

    private func scheduleLoadingSkeleton() {
        let deadline = clock.now() + .milliseconds(300)
        skeletonTask = Task { [weak self, clock] in
            do { try await clock.sleep(deadline - clock.now()) } catch { return }
            guard !Task.isCancelled else { return }
            self?.skeletonDue = true
        }
    }

    private func clearLoadingSkeleton() {
        skeletonTask?.cancel()
        skeletonTask = nil
        skeletonDue = false
    }

    private func scheduleDrop() {
        dropTask?.cancel()
        let deadline = clock.now() + Self.dropAfter
        dropDeadline = deadline
        dropTask = Task { [weak self, clock] in
            do { try await clock.sleep(deadline - clock.now()) } catch { return }
            guard !Task.isCancelled else { return }
            self?.expireEventDataIfDue()
        }
    }

    private func expireEventDataIfDue() {
        // Reopening or a fetch completion can reach the main actor ahead of the timer's continuation.
        guard let dropDeadline, clock.now() >= dropDeadline else { return }
        self.dropDeadline = nil
        dropEventData()
    }

    private func dropEventData() {
        clearLoadingSkeleton()
        eventDataEpoch += 1
        cache.removeAll()
        yearCache.removeAll()
        fetchedToday = nil
        updatePending { $0 = CalendarPendingOverlay() }
        lastFetchCenter = nil
    }

    private func observe(
        _ center: NotificationCenter, _ name: Notification.Name,
        _ action: @escaping @MainActor (CalendarService) -> Void
    ) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                action(self)
            }
        }
        observers.append((center, token))
    }

    /// The fetch interval for a shown period (D9): 14 days each side in Day and Week, one period each side in Month
    /// and Year, widened by a day for floating and all-day events (rule g), never more than four years.
    static func fetchInterval(for interval: DateInterval, scale: Scale, calendar: Calendar = .current) -> DateInterval {
        let (component, amount): (Calendar.Component, Int) =
            switch scale {
            case .days: (.day, prefetchDays)
            case .month: (.month, 1)
            case .year: (.year, 1)
            }
        let start = calendar.date(byAdding: component, value: -amount, to: interval.start) ?? interval.start
        let end = calendar.date(byAdding: component, value: amount, to: interval.end) ?? interval.end
        let widened = CalendarTimeRules.fetchInterval(for: DateInterval(start: start, end: end), in: calendar)
        let cap = 4 * 365.25 * 86_400
        guard widened.duration > cap else { return widened }
        let middle = center(interval)
        return DateInterval(start: middle.addingTimeInterval(-cap / 2), duration: cap)
    }

    private static func center(_ interval: DateInterval) -> Date {
        interval.start.addingTimeInterval(interval.duration / 2)
    }

    private static func days(from start: Date, to end: Date) -> Int {
        let calendar = Calendar.current
        return calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: start), to: calendar.startOfDay(for: end)
        ).day ?? 0
    }
}
