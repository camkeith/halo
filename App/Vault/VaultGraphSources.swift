import AppKit
import HaloCore
import HaloData
import Observation
import Synchronization

/// A provider or database call may suspend across Cancel, a permission change, or a guard transition.
private nonisolated final class VaultSourceRun: Sendable {
    private let valid = Mutex(true)
    private let paused = Mutex(false)

    var isCurrent: Bool { valid.withLock { $0 } }
    var wasPaused: Bool { paused.withLock { $0 } }
    func retire() { valid.withLock { $0 = false } }
    func setPaused(_ value: Bool) { paused.withLock { $0 = value } }
}

nonisolated struct VaultContactsReadAccess: Sendable {
    let id: UUID
    let revision: UUID
    let mayProceed: @Sendable () -> Bool
    let authorized: @MainActor @Sendable () -> Bool
    let wait: @MainActor @Sendable () async throws -> Void
}

@MainActor @Observable
final class VaultGraphSources {
    enum Source: Hashable, Sendable, Identifiable {
        case calendar, contacts

        var id: Self { self }
    }
    enum Phase: Equatable { case available, choosing, working, recoveryRequired, denied, changed, failed }
    private nonisolated struct WorkPaused: Error {}

    private(set) var calendarGrant: CalendarGraphGrant?
    private(set) var contactsGrant: UUID?
    private(set) var calendarReadAccess: GraphCalendarSourceAccess?
    private(set) var contactsReadAccess: VaultContactsReadAccess?
    private(set) var limitedContacts = false
    private(set) var choices: [CalendarInfo] = []
    private(set) var phases: [Source: Phase] = [:]
    private(set) var refreshing: Set<Source> = []

    @ObservationIgnored private let store: LocalStore
    @ObservationIgnored private let calendar: CalendarService
    @ObservationIgnored private let contacts: VaultGraphContacts
    @ObservationIgnored private let gate: NotesWorkGate
    @ObservationIgnored private let verifyRecovery: @MainActor () async -> Bool
    @ObservationIgnored private let civilCalendar: @MainActor () -> Calendar
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private var jobs: [Source: (run: VaultSourceRun, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []
    @ObservationIgnored private var calendarChanges: (any CalendarChangeObservation)?
    @ObservationIgnored private var cleanupTask: Task<Void, Never>?
    @ObservationIgnored private var readRuns: [Source: VaultSourceRun] = [:]
    @ObservationIgnored private var withdrawals: [Source: Bool] = [:]
    @ObservationIgnored private var calendarPermissionCheck = UUID()
    @ObservationIgnored private var opening = false
    @ObservationIgnored private var opened = false
    @ObservationIgnored private let notifications: NotificationCenter

    init(
        store: LocalStore, calendar: CalendarService, contacts: VaultGraphContacts = .live, gate: NotesWorkGate,
        verifyRecovery: @escaping @MainActor () async -> Bool,
        civilCalendar: @escaping @MainActor () -> Calendar, now: @escaping @MainActor () -> Date = { Date() },
        notifications: NotificationCenter = .default
    ) {
        self.store = store
        self.calendar = calendar
        self.contacts = contacts
        self.gate = gate
        self.verifyRecovery = verifyRecovery
        self.civilCalendar = civilCalendar
        self.now = now
        self.notifications = notifications
        observe(NSApplication.didBecomeActiveNotification) { $0.checkPermissions(contactsMayHaveChanged: false) }
        observe(NSWorkspace.didWakeNotification, center: NSWorkspace.shared.notificationCenter) {
            $0.checkPermissions(contactsMayHaveChanged: false)
        }
        observe(VaultGraphContacts.changeNotification) { $0.checkContactsPermission(changed: true) }
        calendarChanges = calendar.store.observeChanges { [weak self] in self?.checkCalendarPermission() }
    }

    #if DEBUG
        /// Fixed display state for a snapshot: Contacts connected, Calendar not. It never reads a provider.
        func showSnapshot() {
            opened = true
            contactsGrant = UUID()
        }
    #endif

    isolated deinit {
        for run in readRuns.values { run.retire() }
        for job in jobs.values {
            job.run.retire()
            job.task.cancel()
        }
        for observer in observers { observer.center.removeObserver(observer.token) }
        calendarChanges?.cancel()
        cleanupTask?.cancel()
    }

    func open() async {
        guard !opening, !opened else { return }
        opening = true
        defer { opening = false }
        do {
            let calendar = try await store.calendarGraphGrant()
            let contacts = try await store.contactsGraphGrant()
            if jobs[.calendar] == nil { calendarGrant = calendar }
            if jobs[.contacts] == nil { contactsGrant = contacts }
            opened = true
            checkPermissions(contactsMayHaveChanged: true)
            cleanRetired()
        } catch {
            // The library can still be opening. The Sources view retries once available.
        }
    }

    func connected(_ source: Source) -> Bool {
        source == .calendar ? calendarGrant != nil : contactsGrant != nil
    }

    func connect(_ source: Source) {
        guard !connected(source), jobs[source] == nil else { return }
        start(source) { run in
            guard await self.recovery(source, run: run) else { return }
            switch source {
            case .calendar:
                let access = await self.calendar.graphSourceAccess()
                if access != .fullAccess {
                    guard access == .notDetermined || access == .writeOnly,
                        await self.calendar.requestFullAccess() == .fullAccess
                    else {
                        self.set(.denied, for: source, run: run)
                        return
                    }
                }
                try self.requireCurrent(run)
                let choices = await self.calendar.graphSourceCalendars().filter {
                    CalendarGraphScope(sourceID: $0.sourceID, calendarID: $0.id).isValid
                }
                try self.requireCurrent(run)
                guard await self.calendar.graphSourceAccess() == .fullAccess else {
                    self.set(.denied, for: source, run: run)
                    return
                }
                try self.requireCurrent(run)
                self.choices = choices
                self.set(.choosing, for: source, run: run)
            case .contacts:
                if self.contacts.access() == .notDetermined { try await self.contacts.request() }
                let access = self.contacts.access()
                guard access.canRead else {
                    self.set(.denied, for: source, run: run)
                    return
                }
                try await self.wait(run)
                let revision = try await self.store.grantContactsGraphAccess()
                self.contactsGrant = revision
                self.limitedContacts = access == .limited
                self.checkContactsPermission(changed: self.contacts.access() != access)
            }
        }
    }

    func chooseCalendars(_ scopes: Set<CalendarGraphScope>) {
        let offered = Set(choices.map { CalendarGraphScope(sourceID: $0.sourceID, calendarID: $0.id) })
        guard phases[.calendar] == .choosing, jobs[.calendar] == nil, !scopes.isEmpty, scopes.isSubset(of: offered)
        else { return }
        start(.calendar) { run in
            guard await self.recovery(.calendar, run: run) else { return }
            guard await self.calendar.graphSourceAccess() == .fullAccess else {
                self.set(.denied, for: .calendar, run: run)
                return
            }
            try await self.wait(run)
            self.calendarGrant = try await self.store.grantCalendarGraphAccess(
                scopes: scopes, endingAt: self.now(), calendar: self.civilCalendar())
            self.choices = []
            self.checkCalendarPermission()
        }
    }

    func refresh(_ source: Source) {
        guard connected(source), jobs[source] == nil else { return }
        start(source, refresh: true) { run in
            guard await self.recovery(source, run: run) else { return }
            switch source {
            case .calendar:
                guard let grant = self.calendarGrant else { return }
                guard await self.calendar.graphSourceAccess() == .fullAccess else {
                    self.withdraw(source, revision: grant.revision, forget: true, phase: .denied)
                    return
                }
                try await self.importCalendar(grant, run: run)
                self.checkCalendarPermission()
            case .contacts:
                guard let revision = self.contactsGrant else { return }
                let access = self.contacts.access()
                guard access.canRead else {
                    self.withdraw(source, revision: revision, forget: true, phase: .denied)
                    return
                }
                try await self.importContacts(revision, access: access, run: run)
                try self.requireCurrent(run)
                self.invalidateReadAccess(.contacts)
                self.checkContactsPermission(changed: self.contacts.access() != access)
            }
            self.cleanRetired()
        }
    }

    func cancel(_ source: Source) {
        if let job = jobs.removeValue(forKey: source) {
            job.run.retire()
            job.task.cancel()
        }
        refreshing.remove(source)
        if source == .calendar { choices = [] }
        phases[source] = .available
    }

    func forget(_ source: Source) {
        guard let revision = revision(source) else { return }
        withdraw(source, revision: revision, forget: true, phase: .available)
    }

    private func importCalendar(_ grant: CalendarGraphGrant, run: VaultSourceRun) async throws {
        let admit = admission(run)
        let cutoff = now()
        let viewingCalendar = civilCalendar()
        let permit = try await guarded(run) {
            try await store.beginCalendarGraphRefresh(
                grant: grant, endingAt: cutoff, calendar: viewingCalendar, mayProceed: admit)
        }
        guard let window = permit.calendarWindow else { throw StoreError.conflict }
        for scope in grant.scopes.sorted(by: { ($0.sourceID, $0.calendarID) < ($1.sourceID, $1.calendarID) }) {
            var start = window.start
            while start < window.end {
                let end = min(start.addingTimeInterval(28 * 86_400), window.end)
                try await importCalendarPage(
                    DateInterval(start: start, end: end), scope: scope, permit: permit, run: run)
                start = end
            }
        }
        guard await calendar.graphSourceAccess() == .fullAccess else { throw CalendarFetchFailed() }
        try await guarded(run) {
            try await store.publishGraphSource(permit, mayProceed: admit)
        }
    }

    private func importCalendarPage(
        _ interval: DateInterval, scope: CalendarGraphScope, permit: GraphSourcePermit, run: VaultSourceRun
    ) async throws {
        let admit = admission(run)
        let page = try await guarded(run) {
            try await store.admitCalendarGraphPage(refresh: permit, scope: scope, interval: interval)
        }
        let records: [CalendarGraphInvitation]
        do {
            records = try await guarded(run) {
                try await calendar.graphSourcePage(page) {
                    guard admit() else { throw WorkPaused() }
                }
            }
        } catch is CalendarGraphPageTooLarge {
            guard interval.duration > 1 else { throw CalendarGraphPageTooLarge() }
            let midpoint = interval.start.addingTimeInterval(interval.duration / 2)
            try await importCalendarPage(
                DateInterval(start: interval.start, end: midpoint), scope: scope, permit: permit, run: run)
            try await importCalendarPage(
                DateInterval(start: midpoint, end: interval.end), scope: scope, permit: permit, run: run)
            return
        }
        let occurrences = try records.compactMap { record -> CalendarGraphOccurrence? in
            try requireCurrent(run)
            guard record.interval.start >= interval.start, record.interval.start < interval.end else { return nil }
            let event = record.identity.event
            guard event.sourceID == scope.sourceID, event.calendarID == scope.calendarID else {
                throw CalendarFetchFailed()
            }
            let original: Date?
            switch record.identity.instance {
            case .single: original = nil
            case .occurrence(let date): original = date
            case .wallClock: throw CalendarFetchFailed()
            }
            return CalendarGraphOccurrence(
                itemID: event.itemID, original: original, title: record.title, interval: record.interval,
                timeZone: record.timeZone, inviteeNames: record.inviteeNames)
        }
        try await guarded(run) {
            try await store.stageCalendarGraph(occurrences, page: page, refresh: permit, mayProceed: admit)
        }
    }

    private func importContacts(_ revision: UUID, access: VaultContactsAccess, run: VaultSourceRun) async throws {
        let admit = admission(run)
        let provider = contacts
        let store = store
        // Restart with fresh staging if the work gate interrupts enumeration after a committed page.
        try await guarded(run) {
            let permit = try await store.beginContactsGraphRefresh(revision: revision, mayProceed: admit)
            let allowed: @Sendable () -> Bool = { admit() && provider.access() == access }
            let count = try await provider.stageNames {
                try permit.check()
                guard provider.access() == access else { throw StoreError.conflict }
                guard admit() else { throw WorkPaused() }
            } stage: { batch, offset in
                try await store.stageContactsGraph(batch, startingAt: offset, refresh: permit, mayProceed: allowed)
            }
            try await store.publishGraphSource(permit, completedContactCount: count, mayProceed: allowed)
        }
    }

    private func recovery(_ source: Source, run: VaultSourceRun) async -> Bool {
        let verified = await verifyRecovery()
        if !verified { set(.recoveryRequired, for: source, run: run) }
        return verified && run.isCurrent
    }

    private func revision(_ source: Source) -> UUID? {
        source == .calendar ? calendarGrant?.revision : contactsGrant
    }

    private func requireCurrent(_ run: VaultSourceRun) throws {
        try Task.checkCancellation()
        guard run.isCurrent else { throw CancellationError() }
    }

    private func wait(_ run: VaultSourceRun) async throws {
        try await gate.waitForVaultWork()
        try requireCurrent(run)
    }

    private func admission(_ run: VaultSourceRun) -> @Sendable () -> Bool {
        let gate = gate
        return {
            guard run.isCurrent else { return false }
            guard gate.canPublishVaultWrite else {
                run.setPaused(true)
                return false
            }
            return true
        }
    }

    private func guarded<Value>(_ run: VaultSourceRun, _ operation: () async throws -> Value) async throws -> Value {
        while true {
            try await wait(run)
            run.setPaused(false)
            // WorkPaused distinguishes an admission pause from a cancelled caller even if the guard
            // has reopened by the time the provider continuation reaches the main actor.
            do {
                return try await operation()
            } catch is WorkPaused {
                continue
            } catch is CancellationError {
                try requireCurrent(run)
                if gate.isHeld || run.wasPaused { continue }
                throw CancellationError()
            }
        }
    }

    private func start(
        _ source: Source, refresh: Bool = false, operation: @escaping @MainActor (VaultSourceRun) async throws -> Void
    ) {
        let run = VaultSourceRun()
        phases[source] = .working
        if refresh { refreshing.insert(source) }
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                if jobs[source]?.run === run {
                    jobs.removeValue(forKey: source)
                    refreshing.remove(source)
                    if phases[source] == .working { phases[source] = .available }
                }
            }
            do {
                try await operation(run)
            } catch StoreError.recoveryRequired {
                set(.recoveryRequired, for: source, run: run)
            } catch is CancellationError {
                if run.isCurrent, refresh { await handleRefreshFailure(source, run: run) }
            } catch {
                guard jobs[source]?.run === run, run.isCurrent else { return }
                if refresh { await handleRefreshFailure(source, run: run) } else { set(.failed, for: source, run: run) }
            }
        }
        jobs[source] = (run, task)
    }

    private func handleRefreshFailure(_ source: Source, run: VaultSourceRun) async {
        guard let revision = revision(source) else { return }
        let allowed =
            source == .calendar
            ? await calendar.graphSourceAccess() == .fullAccess
            : contacts.access().canRead
        guard jobs[source]?.run === run, run.isCurrent else { return }
        withdraw(source, revision: revision, forget: !allowed, phase: allowed ? .failed : .denied)
    }

    private func set(_ phase: Phase, for source: Source, run: VaultSourceRun) {
        guard jobs[source]?.run === run, run.isCurrent else { return }
        phases[source] = phase
    }

    private func withdraw(_ source: Source, revision: UUID, forget: Bool, phase: Phase) {
        invalidateReadAccess(source)
        if let pending = withdrawals[source], pending || !forget { return }
        withdrawals[source] = forget
        cancel(source)
        start(source) { run in
            defer {
                if self.withdrawals[source] == forget { self.withdrawals.removeValue(forKey: source) }
            }
            switch source {
            case .calendar:
                if forget {
                    _ = try await self.store.revokeCalendarGraphAccess(revision: revision)
                    self.calendarGrant = nil
                } else {
                    try await self.store.quarantineCalendarGraph(revision: revision)
                }
            case .contacts:
                if forget {
                    _ = try await self.store.revokeContactsGraphAccess(revision: revision)
                    self.contactsGrant = nil
                    self.limitedContacts = false
                } else {
                    try await self.store.quarantineContactsGraph(revision: revision)
                    self.limitedContacts = self.contacts.access() == .limited
                }
            }
            self.set(phase, for: source, run: run)
            self.cleanRetired()
        }
    }

    private func invalidateReadAccess(_ source: Source) {
        readRuns.removeValue(forKey: source)?.retire()
        switch source {
        case .calendar:
            calendarPermissionCheck = UUID()
            calendarReadAccess = nil
        case .contacts:
            contactsReadAccess = nil
        }
    }

    private func checkPermissions(contactsMayHaveChanged: Bool) {
        checkCalendarPermission()
        checkContactsPermission(changed: contactsMayHaveChanged)
    }

    private func checkCalendarPermission() {
        let revision = calendarGrant?.revision
        guard withdrawals[.calendar] == nil, revision != nil || phases[.calendar] == .choosing else { return }
        // The framework check is asynchronous. Hide any old snapshot while waiting for the answer.
        invalidateReadAccess(.calendar)
        let check = calendarPermissionCheck
        Task { [weak self] in
            guard let self else { return }
            let allowed = await calendar.graphSourceAccess() == .fullAccess
            guard calendarPermissionCheck == check, calendarGrant?.revision == revision else { return }
            if allowed, let grant = calendarGrant {
                let run = VaultSourceRun()
                readRuns[.calendar] = run
                do {
                    let generation = try await store.graphCalendarGeneration(
                        grant: grant, mayProceed: { run.isCurrent })
                    guard calendarPermissionCheck == check, run.isCurrent else { return }
                    calendarReadAccess = GraphCalendarSourceAccess(
                        grant: grant, mayProceed: { run.isCurrent }, generation: generation)
                } catch {
                    if calendarPermissionCheck == check { invalidateReadAccess(.calendar) }
                }
            } else if !allowed, let revision {
                withdraw(.calendar, revision: revision, forget: true, phase: .denied)
            } else if !allowed, phases[.calendar] == .choosing {
                cancel(.calendar)
                phases[.calendar] = .denied
            }
        }
    }

    private func checkContactsPermission(changed: Bool) {
        guard let revision = contactsGrant else { return }
        let access = contacts.access()
        if access == .full && limitedContacts { invalidateReadAccess(.contacts) }
        if !access.canRead {
            withdraw(.contacts, revision: revision, forget: true, phase: .denied)
        } else if access == .limited && (changed || !limitedContacts) {
            withdraw(.contacts, revision: revision, forget: false, phase: .changed)
        } else if withdrawals[.contacts] == nil, contactsReadAccess == nil {
            let run = VaultSourceRun()
            let gate = gate
            let provider = contacts
            readRuns[.contacts] = run
            contactsReadAccess = VaultContactsReadAccess(
                id: UUID(), revision: revision, mayProceed: { run.isCurrent },
                authorized: { run.isCurrent && provider.access() == access },
                wait: { try await gate.waitForVaultWork() })
        }
        limitedContacts = access == .limited
    }

    private func cleanRetired() {
        guard cleanupTask == nil else { return }
        let store = store
        let gate = gate
        cleanupTask = Task(priority: .utility) { [weak self] in
            defer { self?.cleanupTask = nil }
            while !Task.isCancelled {
                do {
                    try await gate.waitForVaultWork()
                    let more = try await store.advanceGraphSourceCleanup(mayProceed: { gate.canPublishVaultWrite })
                    if !more { return }
                    await Task.yield()
                } catch is CancellationError {
                    if !gate.isHeld { return }
                } catch {
                    return
                }
            }
        }
    }

    private func observe(
        _ name: Notification.Name, center: NotificationCenter? = nil,
        react: @escaping @MainActor (VaultGraphSources) -> Void
    ) {
        let center = center ?? notifications
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { react(self) } }
        }
        observers.append((center, token))
    }
}
