import Foundation
import HaloCore
import Observation

/// A question asked before a change (add-calendar-editing D3, D10).
nonisolated enum CalendarEditPrompt: Hashable, Sendable, Identifiable {
    /// The one-time choice to let Halo change calendars.
    case consent
    /// Change a repeating event. `seriesOnly`: the calendar or repeat changed, which applies to the series.
    case changeRepeating(first: Bool, guests: Bool, seriesOnly: Bool)
    case deleteRepeating(first: Bool, guests: Bool)
    /// A single event with guests the person organizes.
    case guests(deleting: Bool)

    var id: Self { self }
}

nonisolated enum CalendarEditAnswer: Sendable {
    case cancel, confirm, thisEvent, futureEvents
}

/// One toast; the words come only from `CalendarToastCopy`.
struct CalendarToast {
    var title: String
    var detail: String? = nil
    var undo: (() -> Void)? = nil
}

/// How a save ended, for the editor (D14).
nonisolated enum CalendarSaveOutcome: Equatable, Sendable {
    case saved
    case cancelled
    case failed(CalendarWriteError)
}

/// What the writer needs from the app. Every one is a plain closure, so tests drive the writer without a window.
struct CalendarWriterEnvironment {
    /// `CalendarEditing.isAvailable` in the app.
    var isAvailable: () -> Bool = { CalendarEditing.isAvailable }
    /// The person chose Allow Changes.
    var isAllowed: () -> Bool
    var allow: () -> Void
    var undoManager: () -> UndoManager?
    /// 10 seconds, or 20 when notices stay longer (D9). The writer's own clock, never the toast's life.
    var deleteDelay: () -> Duration = { .seconds(10) }
    var displayZone: () -> TimeZone = { .current }
    var forgetRecordIntent: @MainActor (OccurrenceKey) async -> Void = { _ in }
    var postToast: (CalendarToast) -> Void
    var retireToast: () -> Void = {}
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
}

/// The one way a calendar is changed (add-calendar-editing D7, D9, D12): it asks first, draws the change at once
/// through `CalendarService.pending`, writes through `CalendarStore`, keeps Undo and Redo, and says what happened.
/// Event text stays in memory here and is never logged or put in a toast.
@MainActor @Observable final class CalendarWriter {
    /// One event across its changes: earlier Undo steps still find it after its key changes or it is made again.
    fileprivate final class Record {
        var occurrence: CalendarOccurrence
        var draft: CalendarEventDraft
        /// False once a removal was written, so an Undo of a removal the account refused makes no second event.
        var exists = true
        /// Writes on this event queued or under way.
        var writes = 0

        init(_ occurrence: CalendarOccurrence) {
            self.occurrence = occurrence
            draft = CalendarEventDraft(occurrence: occurrence)
        }
    }

    /// What an Undo or Redo does.
    private enum Step {
        /// Make the record's event again.
        case create
        case remove(refusingGuests: Bool)
        case apply(CalendarEventChange, CalendarSpan)

        var inverse: Step {
            switch self {
            case .create: .remove(refusingGuests: true)
            case .remove: .create
            case .apply(let change, let span): .apply(change.inverse, span)
            }
        }
    }

    /// A delete inside its Undo wait.
    private final class Waiting {
        let record: Record
        /// The event as it is hidden, whose key an earlier write can still change in `record`.
        var hidden: CalendarOccurrence
        let span: CalendarSpan
        var timer: Task<Void, Never>?
        var written = false

        init(record: Record, span: CalendarSpan) {
            self.record = record
            hidden = record.occurrence
            self.span = span
        }
    }

    /// One entry in Edit > Undo. A change has its entry from the moment it is drawn, so Undo takes back the last thing
    /// done, never the one before it. What it does follows the change: before the write it only takes the drawing back.
    final class UndoToken {
        fileprivate var record: Record
        fileprivate var run: (UndoToken) -> Void
        /// Undo or Redo has used it.
        fileprivate(set) var isUsed = false
        /// The change was not written, so there is nothing to undo.
        fileprivate var isRefused = false

        fileprivate init(_ record: Record, run: @escaping (UndoToken) -> Void) {
            self.record = record
            self.run = run
        }
    }

    private(set) var prompt: CalendarEditPrompt?
    var hasWaitingDeletes: Bool { !waiting.isEmpty }
    /// A delete still waits or a write is under way: quitting now would lose it.
    var hasUnfinishedWork: Bool { hasWaitingDeletes || running > 0 }

    @ObservationIgnored private let service: CalendarService
    @ObservationIgnored private let environment: CalendarWriterEnvironment
    @ObservationIgnored private var answering: CheckedContinuation<CalendarEditAnswer, Never>?
    @ObservationIgnored private var records: [OccurrenceKey: Record] = [:]
    @ObservationIgnored private var waiting: [Waiting] = []
    @ObservationIgnored private var tokens: [ObjectIdentifier: (token: UndoToken, manager: UndoManager)] = [:]
    /// The Undo entry the toast on screen offers. The toast goes with it, so the two never both run.
    @ObservationIgnored private var toastToken: UndoToken?
    /// Writes run one at a time and in order, so an Undo follows the write it undoes.
    @ObservationIgnored private var tail: Task<Void, Never>?
    @ObservationIgnored private var running = 0
    @ObservationIgnored private var serial = 0

    init(service: CalendarService, environment: CalendarWriterEnvironment) {
        self.service = service
        self.environment = environment
        observeAccess()
    }

    /// Losing access takes every waiting delete and calendar Undo entry with it (D12).
    private func observeAccess() {
        let had = service.access == .fullAccess
        withObservationTracking {
            _ = service.access
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if had, service.access != .fullAccess { accessLost() }
                observeAccess()
            }
        }
    }

    // MARK: Questions

    func answer(_ answer: CalendarEditAnswer) {
        prompt = nil
        let continuation = answering
        answering = nil
        continuation?.resume(returning: answer)
    }

    private func ask(_ question: CalendarEditPrompt) async -> CalendarEditAnswer {
        guard answering == nil else { return .cancel }
        return await withCheckedContinuation { continuation in
            answering = continuation
            prompt = question
        }
    }

    /// False while this build cannot write; else asks once. Not Now changes nothing and asks again next time.
    func ensureAllowed() async -> Bool {
        guard environment.isAvailable() else { return false }
        if environment.isAllowed() { return true }
        guard await ask(.consent) == .confirm else { return false }
        environment.allow()
        return true
    }

    // MARK: Changes

    /// Saves a new event. `draft` is as the editor and grid show it.
    @discardableResult func create(_ draft: CalendarEventDraft) async -> CalendarSaveOutcome {
        guard await ensureAllowed() else { return .cancelled }
        let stored = stored(draft)
        serial += 1
        let key = OccurrenceKey(itemID: "halo.pending.\(serial)", instance: .single)
        let record = Record(optimistic(stored, key: key))
        // A delete of the drawn block finds the write under way.
        records[key] = record
        service.updatePending {
            $0.set(.init(value: record.occurrence, after: CalendarPendingOverlay.writing), for: key)
        }
        let undo = Step.remove(refusingGuests: true)
        let token = register("Add Event", undo, record)
        return await enqueue(record) { [self] () async -> CalendarSaveOutcome in
            let started = ContinuousClock.now
            do throws(CalendarWriteError) {
                let result = try await service.store.create(stored)
                guard let occurrence = result.occurrence else { throw .gone }
                service.updatePending { $0.set(.init(value: occurrence, after: result.generation), for: key) }
                service.didWrite()
                log(.add, since: started)
                adopt(occurrence, record)
                let hidden = service.hiddenCalendarIDs.contains(occurrence.calendarID)
                post(CalendarToastCopy.added, detail: hidden ? CalendarToastCopy.addedHidden : nil, token: token) {
                    [weak self] in self?.perform(undo, record)
                }
                return .saved
            } catch {
                service.updatePending { $0.discard(key) }
                records[key] = nil
                record.exists = false
                if let token { refuse(token) }
                return fail(error, action: .add)
            }
        }.value
    }

    /// Saves the fields that differ between `from` and `to`, both as shown, to exactly `occurrence`. `moved`: a drag
    /// or a nudge, which is named "Move". `presses`: the Undo entry the move already has.
    @discardableResult func save(
        _ occurrence: CalendarOccurrence, from: CalendarEventDraft, to: CalendarEventDraft, moved: Bool = false,
        presses: UndoToken? = nil
    ) async -> CalendarSaveOutcome {
        guard await ensureAllowed() else { return .cancelled }
        // Only what the person changed, converted to stored dates; an untouched time keeps its stored value.
        let edited = CalendarEventChange(from: from, to: to)
        guard !edited.isEmpty else { return .saved }
        let base = CalendarEventDraft(occurrence: occurrence)
        var origin = base
        // Notes and alerts are read only for the editor, so their old values come from it.
        origin.notes = from.notes
        origin.alerts = from.alerts
        var target = origin.applying(edited)
        if edited.changedFields.contains(.time) {
            let time = stored(to)
            target.start = time.start
            target.end = time.end
        }
        if edited.changedFields.contains(.recurrence) { target.recurrence = stored(to).recurrence }
        let change = CalendarEventChange(from: origin, to: target)
        guard !change.isEmpty else { return .saved }

        let guests = Self.hasGuests(occurrence)
        let first = occurrence.seriesStart == occurrence.occurrenceDate
        var span = CalendarSpan.this
        if Self.repeats(occurrence) {
            let seriesOnly = !change.changedFields.isDisjoint(with: [.calendar, .recurrence])
            switch await ask(.changeRepeating(first: first, guests: guests, seriesOnly: seriesOnly)) {
            case .thisEvent where !seriesOnly: span = .this
            case .futureEvents: span = .future
            default: return .cancelled
            }
        } else if guests {
            guard await ask(.guests(deleting: false)) == .confirm else { return .cancelled }
        }
        // Undo took the presses back while they waited for an earlier save.
        if presses?.isUsed == true { return .cancelled }
        // Splitting a series from a later occurrence cannot be put back (D10).
        let undoable = span == .this || first
        let inverseSpan: CalendarSpan =
            change.changedFields.contains(.recurrence) && to.recurrence != nil
            ? .future : span
        let name = moved ? "Move Event" : "Change Event"
        let record = remember(occurrence)
        service.updatePending {
            var value = record.occurrence
            apply(change, to: &value)
            $0.set(
                .init(original: record.occurrence, value: value, after: CalendarPendingOverlay.writing),
                for: record.occurrence.key)
        }
        let inverse = Step.apply(change.inverse, inverseSpan)
        if !undoable { removeUndo(presses) }
        let token = undoable ? register(name, inverse, record, as: presses) : nil
        return await enqueue(record) { [self] () async -> CalendarSaveOutcome in
            let key = record.occurrence.key
            let outcome = await write(change, record, span: span, action: moved ? .move : .change)
            guard case .saved = outcome else {
                service.updatePending { $0.discard(key) }
                if let token { refuse(token) }
                return outcome
            }
            post(moved ? CalendarToastCopy.moved : CalendarToastCopy.changed, token: token) { [weak self] in
                self?.perform(inverse, record)
            }
            return .saved
        }.value
    }

    /// Saving a change to this event asks a question first (D10).
    static func asks(before occurrence: CalendarOccurrence) -> Bool {
        repeats(occurrence) || hasGuests(occurrence)
    }

    private static func repeats(_ occurrence: CalendarOccurrence) -> Bool {
        occurrence.recurrence != nil || occurrence.isDetached
    }

    private static func hasGuests(_ occurrence: CalendarOccurrence) -> Bool {
        occurrence.hasInvitees && !occurrence.isInvitation
    }

    /// Hides the event now and writes the removal after the Undo wait (D9).
    @discardableResult func delete(_ drawn: CalendarOccurrence) async -> CalendarSaveOutcome {
        guard await ensureAllowed() else { return .cancelled }
        guard let occurrence = await written(drawn) else { return .saved }
        // Delete pressed again before the event has left the grid.
        guard !waiting.contains(where: { $0.hidden.key == occurrence.key }) else { return .saved }
        let guests = Self.hasGuests(occurrence)
        var span = CalendarSpan.this
        if Self.repeats(occurrence) {
            let first = occurrence.seriesStart == occurrence.occurrenceDate
            switch await ask(.deleteRepeating(first: first, guests: guests)) {
            case .thisEvent: span = .this
            case .futureEvents: span = .future
            default: return .cancelled
            }
        } else if guests {
            guard await ask(.guests(deleting: true)) == .confirm else { return .cancelled }
        }
        let entry = schedule(remember(occurrence), span: span)
        post(CalendarToastCopy.deleted, token: registerDelete(entry)) { [weak self] in
            guard let self else { return }
            // The toast can outlive the wait: the pointer over it keeps it up.
            if entry.written { perform(.create, entry.record) } else { cancel(entry) }
        }
        return .saved
    }

    /// Writes every delete still waiting: the window closes, editing is turned off or Halo quits.
    func flush() async {
        for entry in waiting {
            entry.timer?.cancel()
            commit(entry)
        }
        while let current = tail {
            await current.value
            if tail == current { break }
        }
    }

    /// Removes every calendar entry from Undo (D2, D12).
    func clearUndo() {
        for (_, entry) in tokens { entry.manager.removeAllActions(withTarget: entry.token) }
        tokens.removeAll()
        records.removeAll()
        if let toastToken { retireToast(of: toastToken) }
    }

    /// Access is gone: nothing waiting can be written.
    func accessLost() {
        for entry in waiting { cancel(entry) }
        clearUndo()
    }

    // MARK: Delete

    /// `occurrence` once the writes under way on it are done: until then it is drawn with values the calendar may never
    /// hold, and what is drawn over it is drawn over again when they end. Nil when one of them removed the event.
    func written(_ occurrence: CalendarOccurrence) async -> CalendarOccurrence? {
        guard let record = records[occurrence.key], record.writes > 0 else { return occurrence }
        while record.writes > 0, let last = tail { await last.value }
        return record.exists ? record.occurrence : nil
    }

    private func schedule(_ record: Record, span: CalendarSpan) -> Waiting {
        let entry = Waiting(record: record, span: span)
        waiting.append(entry)
        hide(entry)
        let delay = environment.deleteDelay()
        let sleep = environment.sleep
        entry.timer = Task { [weak self] in
            do { try await sleep(delay) } catch { return }
            guard !Task.isCancelled else { return }
            self?.commit(entry)
        }
        return entry
    }

    private func cancel(_ entry: Waiting) {
        guard let index = waiting.firstIndex(where: { $0 === entry }) else { return }
        waiting.remove(at: index)
        entry.timer?.cancel()
        restore(entry)
    }

    private func hide(_ entry: Waiting) {
        service.updatePending {
            if entry.span == .future {
                $0.remove(CalendarSeriesRemoval(entry.hidden), after: CalendarPendingOverlay.writing)
            } else {
                $0.set(
                    .init(original: entry.hidden, after: CalendarPendingOverlay.writing), for: entry.hidden.key)
            }
        }
    }

    private func restore(_ entry: Waiting) {
        service.updatePending {
            if entry.span == .future {
                $0.discard(CalendarSeriesRemoval(entry.hidden))
            } else {
                $0.discard(entry.hidden.key)
            }
        }
    }

    private func commit(_ entry: Waiting) {
        guard let index = waiting.firstIndex(where: { $0 === entry }) else { return }
        waiting.remove(at: index)
        entry.written = true
        let record = entry.record
        // EventKit can make a simple event again; a series or guests it cannot, so their Undo ends here.
        let isFinal = Self.repeats(entry.hidden) || entry.hidden.hasInvitees
        if isFinal { removeUndo(of: entry) }
        enqueue(record) { [self] in
            let started = ContinuousClock.now
            let occurrence = record.occurrence
            do throws(CalendarWriteError) {
                let result = try await service.store.remove(occurrence, expected: record.draft, span: entry.span)
                record.draft = result.removed ?? record.draft
                record.exists = false
                service.updatePending {
                    if entry.span == .future {
                        $0.remove(CalendarSeriesRemoval(entry.hidden), after: result.generation)
                    } else {
                        $0.set(.init(original: entry.hidden, after: result.generation), for: entry.hidden.key)
                    }
                }
                service.didWrite()
                log(.delete, since: started)
                if isFinal { removeEarlierUndo(of: entry) }
                await environment.forgetRecordIntent(occurrence.key)
            } catch {
                restore(entry)
                removeUndo(of: entry)
                _ = fail(error, action: .delete)
            }
        }
    }

    /// The one Undo entry of a delete: before the write it only stops it; after, it makes the event again.
    private func registerDelete(_ entry: Waiting) -> UndoToken? {
        registerUndo("Delete Event", of: entry.record, for: ObjectIdentifier(entry)) { [weak self] _ in
            guard let self else { return }
            if !entry.written {
                cancel(entry)
                registerRedoDelete(entry.record, span: entry.span)
            } else {
                let redo = register("Delete Event", .remove(refusingGuests: false), entry.record)
                perform(.create, entry.record, redo: redo)
            }
        }
    }

    private func registerRedoDelete(_ record: Record, span: CalendarSpan) {
        _ = registerUndo("Delete Event", of: record, for: ObjectIdentifier(record)) { [weak self] _ in
            guard let self else { return }
            _ = registerDelete(schedule(record, span: span))
        }
    }

    // MARK: Undo

    /// Arrow presses have their entry from the first one on, and until they are saved Undo only takes them back. `save`
    /// goes on with the entry; presses that end without a change take it out with `removeUndo`.
    func registerPresses(on occurrence: CalendarOccurrence, takeBack: @escaping () -> Void) -> UndoToken? {
        // The toast on screen would undo the change before the presses.
        if let toastToken { retireToast(of: toastToken) }
        return registerUndo("Move Event", of: Record(occurrence)) { _ in takeBack() }
    }

    /// `entry`: the one the change already has, which keeps its place among the others.
    @discardableResult private func register(
        _ name: String, _ step: Step, _ record: Record, as entry: UndoToken? = nil
    ) -> UndoToken? {
        let token = entry ?? registerUndo(name, of: record) { _ in }
        token?.record = record
        token?.run = { [weak self] token in
            guard let self else { return }
            // Registered inside the handler, so NSUndoManager files it as Redo.
            let redo = register(name, step.inverse, record)
            perform(step, record, redo: redo, undoing: token)
        }
        return token
    }

    /// Each entry has its own target, so one can be removed alone.
    private func registerUndo(
        _ name: String, of record: Record, for owner: ObjectIdentifier? = nil,
        _ run: @escaping (UndoToken) -> Void
    ) -> UndoToken? {
        guard let manager = environment.undoManager() else { return nil }
        let token = UndoToken(record, run: run)
        let group = !manager.isUndoing && !manager.isRedoing
        // Grouping by event would open a second group around this one, which stays in the menu as a step that does
        // nothing when the entry is removed before the next event.
        let groupsByEvent = manager.groupsByEvent
        if group {
            manager.groupsByEvent = false
            manager.beginUndoGrouping()
        }
        manager.registerUndo(withTarget: token) { [weak self, token] _ in
            MainActor.assumeIsolated {
                token.isUsed = true
                self?.retireToast(of: token)
                token.run(token)
            }
        }
        manager.setActionName(name)
        if group {
            manager.endUndoGrouping()
            manager.groupsByEvent = groupsByEvent
        }
        tokens[owner ?? ObjectIdentifier(token)] = (token, manager)
        return token
    }

    func removeUndo(_ token: UndoToken?) {
        guard let token else { return }
        for (owner, entry) in tokens where entry.token === token {
            entry.manager.removeAllActions(withTarget: token)
            tokens[owner] = nil
        }
        retireToast(of: token)
    }

    /// The change behind this entry was not written. An Undo or Redo of it that is already queued does nothing either.
    private func refuse(_ token: UndoToken) {
        token.isRefused = true
        removeUndo(token)
    }

    private func removeUndo(of entry: Waiting) {
        guard let registered = tokens[ObjectIdentifier(entry)] else { return }
        removeUndo(registered.token)
    }

    /// Halo cannot make this event again, so earlier steps on it, or on the rest of the series removed with it, have
    /// nothing left to act on.
    private func removeEarlierUndo(of entry: Waiting) {
        let series = entry.span == .future ? CalendarSeriesRemoval(entry.hidden) : nil
        for token in tokens.values.map({ $0.token })
        where token.record === entry.record || series?.hides(token.record.occurrence) == true {
            removeUndo(token)
        }
    }

    /// Runs one Undo or Redo step after every write before it. A refused step takes its Redo with it. `undoing`: the
    /// entry that was used.
    private func perform(_ step: Step, _ record: Record, redo: UndoToken? = nil, undoing entry: UndoToken? = nil) {
        enqueue(record) { [self] in
            if entry?.isRefused == true {
                // Why was already said.
                if let redo { refuse(redo) }
                return
            }
            let started = ContinuousClock.now
            let occurrence = record.occurrence
            do throws(CalendarWriteError) {
                switch step {
                case .create where record.exists:
                    // The removal it undoes was refused, and that was already said.
                    if let redo { refuse(redo) }
                    return
                case .create:
                    let result = try await service.store.create(record.draft)
                    if let made = result.occurrence { adopt(made, record) }
                case .remove(let refusingGuests):
                    let result = try await service.store.remove(
                        occurrence, expected: record.draft, span: occurrence.recurrence == nil ? .this : .future,
                        refusingGuests: refusingGuests)
                    record.draft = result.removed ?? record.draft
                    record.exists = false
                    service.updatePending {
                        $0.set(.init(original: occurrence, after: result.generation), for: occurrence.key)
                    }
                case .apply(let change, let span):
                    let result = try await service.store.write(change, to: occurrence, span: span)
                    if let now = result.occurrence { draw(now, over: occurrence, record, after: result.generation) }
                }
                service.didWrite()
                log(.undo, since: started)
            } catch {
                if let redo { refuse(redo) }
                _ = fail(error, action: .undo)
            }
        }
    }

    // MARK: Drawing

    /// Draws the event as a write left it, unless a delete is waiting on it: that one hides it where it is now.
    private func draw(_ now: CalendarOccurrence, over before: CalendarOccurrence, _ record: Record, after write: Int) {
        adopt(now, record)
        let deleting = waiting.first { $0.record === record }
        if let deleting { restore(deleting) }
        service.updatePending {
            $0.set(.init(original: before, value: deleting == nil ? now : nil, after: write), for: before.key)
        }
        if let deleting {
            deleting.hidden = now
            hide(deleting)
        }
    }

    /// The editor's unsaved event as a block (D6).
    func draftBlock(_ draft: CalendarEventDraft) -> CalendarOccurrence {
        optimistic(stored(draft), key: CalendarPendingOverlay.draftKey)
    }

    /// The block of an event moved on the grid and not yet saved.
    func block(_ occurrence: CalendarOccurrence, shownAs draft: CalendarEventDraft) -> CalendarOccurrence {
        let time = stored(draft)
        var target = CalendarEventDraft(occurrence: occurrence)
        target.start = time.start
        target.end = time.end
        return self.occurrence(occurrence, updatedTo: target)
    }

    /// `occurrence` with the values the calendar holds now, after a conflict (D14).
    func occurrence(_ occurrence: CalendarOccurrence, updatedTo newer: CalendarEventDraft) -> CalendarOccurrence {
        var value = occurrence
        apply(CalendarEventChange(from: CalendarEventDraft(occurrence: occurrence), to: newer), to: &value)
        value.availability = newer.availability
        value.recurrence = newer.recurrence
        return value
    }

    // MARK: Private

    private func write(
        _ change: CalendarEventChange, _ record: Record, span: CalendarSpan, action: CalendarLogLine.Action
    ) async -> CalendarSaveOutcome {
        let started = ContinuousClock.now
        let occurrence = record.occurrence
        do throws(CalendarWriteError) {
            let result = try await service.store.write(change, to: occurrence, span: span)
            if let now = result.occurrence { draw(now, over: occurrence, record, after: result.generation) }
            service.didWrite()
            log(action, since: started)
            return .saved
        } catch {
            return fail(error, action: action)
        }
    }

    private func remember(_ occurrence: CalendarOccurrence) -> Record {
        if let record = records[occurrence.key] {
            record.occurrence = occurrence
            record.draft = CalendarEventDraft(occurrence: occurrence)
            record.exists = true
            return record
        }
        let record = Record(occurrence)
        records[occurrence.key] = record
        return record
    }

    private func adopt(_ occurrence: CalendarOccurrence, _ record: Record) {
        records[record.occurrence.key] = nil
        record.occurrence = occurrence
        record.draft = CalendarEventDraft(occurrence: occurrence)
        record.exists = true
        records[occurrence.key] = record
    }

    /// Runs `body`, a write on `record`, after every write before it.
    @discardableResult private func enqueue<Value: Sendable>(
        _ record: Record? = nil, _ body: @escaping @MainActor () async -> Value
    ) -> Task<Value, Never> {
        let previous = tail
        running += 1
        record?.writes += 1
        let task = Task {
            await previous?.value
            let value = await body()
            running -= 1
            record?.writes -= 1
            return value
        }
        tail = Task { _ = await task.value }
        return task
    }

    /// `undo` runs once the matching menu entry is gone, so the two never both run. A change that Undo took back while
    /// it was written says nothing.
    private func post(_ title: String, detail: String? = nil, token: UndoToken? = nil, undo: (() -> Void)? = nil) {
        if token?.isUsed == true { return }
        toastToken = token
        var action: (() -> Void)?
        if let token, let undo {
            action = { [weak self] in
                self?.toastToken = nil
                self?.removeUndo(token)
                undo()
            }
        }
        environment.postToast(CalendarToast(title: title, detail: detail, undo: action))
    }

    private func retireToast(of token: UndoToken) {
        guard toastToken === token else { return }
        toastToken = nil
        environment.retireToast()
    }

    private func fail(_ error: CalendarWriteError, action: CalendarLogLine.Action) -> CalendarSaveOutcome {
        HaloLog.calendar.info(
            "\(CalendarLogLine.writeFailed(action: action, reason: error.reason), privacy: .public)")
        if error == .accessLost {
            accessLost()
            Task { await service.checkAccess() }
        }
        post(CalendarToastCopy.failure(error, undoing: action == .undo))
        return .failed(error)
    }

    private func log(_ action: CalendarLogLine.Action, since started: ContinuousClock.Instant) {
        let elapsed = (ContinuousClock.now - started).milliseconds
        HaloLog.calendar.info("\(CalendarLogLine.write(action: action, milliseconds: elapsed), privacy: .public)")
    }

    /// The draft with its times as EventKit stores them (D15).
    private func stored(_ draft: CalendarEventDraft) -> CalendarEventDraft {
        var result = draft
        let dates = CalendarWriteTimes.storedDates(
            for: draft, displayZone: environment.displayZone(), fetchZone: .current)
        result.start = dates.start
        result.end = dates.end
        if draft.isAllDay || draft.timeZone == nil {
            result.recurrence = CalendarWriteTimes.movingEnd(
                of: draft.recurrence, from: environment.displayZone(), to: .current)
        }
        result.location = CalendarEventDraft.text(draft.location)
        result.notes = CalendarEventDraft.text(draft.notes)
        return result
    }

    private func optimistic(_ draft: CalendarEventDraft, key: OccurrenceKey) -> CalendarOccurrence {
        let neutral = CalendarRGBA(red: 0.5, green: 0.5, blue: 0.5)
        return CalendarOccurrence(
            key: key, occurrenceDate: draft.start, calendarID: draft.calendarID,
            color: service.calendars.first { $0.id == draft.calendarID }?.color
                ?? CalendarColor(light: neutral, dark: neutral),
            title: draft.title, start: draft.start, end: draft.end, isAllDay: draft.isAllDay,
            timeZone: draft.isAllDay ? nil : draft.timeZone, location: draft.location, url: draft.url,
            fetchZone: draft.isAllDay || draft.timeZone == nil ? .current : nil)
    }

    private func apply(_ change: CalendarEventChange, to value: inout CalendarOccurrence) {
        let to = change.to
        if change.changedFields.contains(.title) { value.title = to.title }
        if change.changedFields.contains(.calendar) {
            value.calendarID = to.calendarID
            value.color = service.calendars.first { $0.id == to.calendarID }?.color ?? value.color
        }
        if change.changedFields.contains(.time) {
            value.start = to.start
            value.end = to.end
            value.isAllDay = to.isAllDay
            value.timeZone = to.isAllDay ? nil : to.timeZone
            value.fetchZone = to.isAllDay || to.timeZone == nil ? .current : nil
        }
        if change.changedFields.contains(.location) { value.location = to.location }
        if change.changedFields.contains(.url) { value.url = to.url }
    }
}
