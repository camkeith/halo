import AppKit
import HaloCore
import HaloPlatform
import HaloUI
import Observation
import SwiftUI

/// The Calendar section's controller (add-calendar-views D2, D10): the model, Halo's calendar settings, the one clock
/// and its `now`, the router and the date picker provider. The main window's owner seam draws `CalendarSectionView`
/// over it; the palette's period commands and the menus act through it.
@MainActor @Observable final class CalendarSection {
    let model: CalendarModel
    private(set) var settings: CalendarSettings
    private(set) var now: Date
    /// The grid has keyboard focus (selection outlines draw graphite only then, D5).
    var isGridFocused = true
    /// A request to scroll the hours to a minute; the strip applies each id once.
    private(set) var scrollRequest = CalendarScrollRequest(minute: 0, id: 0)
    /// The civil day to focus after applying Go to Date in Year.
    private(set) var yearDateFocus: Date?
    /// The Halo kinds that have a source in this build (D29): only these are listed, drawn or named as hidden.
    var sourcedKinds: Set<CalendarHaloKind> { model.sourcedKinds }
    /// The toolbar subtitle changed; the main window shows it.
    @ObservationIgnored var onSubtitle: (@MainActor (String) -> Void)?
    /// The toolbar subtitle while a query is active ("3 results", "" while the first answer is pending), nil when none
    /// is: Calendar searches its own events, so the library's count of its items would be wrong here.
    @ObservationIgnored var onSearchSubtitle: (@MainActor (String?) -> Void)?
    /// Whether New Event can act changed; the Command-K palette lists it only then.
    @ObservationIgnored var onCanAddEvents: (@MainActor (Bool) -> Void)?
    /// The mounted title's action, also invoked by the View menu.
    @ObservationIgnored var activatePeriodTitle: (() -> Void)?
    @ObservationIgnored var activateHiddenList: (() -> Void)?
    @ObservationIgnored var revealCalendarSidebar: (() -> Void)?
    @ObservationIgnored var focusToolbarSearch: (() -> Bool)?
    private(set) var calendarListRevealID = 0
    private(set) var calendarListFlashID = 0

    @ObservationIgnored let router: any CalendarLinkRouter
    @ObservationIgnored let datePicker: any CalendarDatePickerProvider
    @ObservationIgnored let popovers: CalendarPopoverCoordinator
    @ObservationIgnored private let clock: any CalendarClock
    @ObservationIgnored private let dictationState: @MainActor () -> DictationState
    @ObservationIgnored private let settingsStore: CalendarSettingsStore
    @ObservationIgnored private let baseCalendar: Calendar
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private var hasAppeared = false
    @ObservationIgnored private(set) var sectionShown = false
    @ObservationIgnored private(set) var windowVisible = false
    @ObservationIgnored private var mountedView: UUID?
    /// The header on screen, whose title and hidden button the menus act through.
    @ObservationIgnored var mountedHeader: UUID?
    private var dismissedAccessPrompt = false
    private(set) var requestingCalendarAccess = false
    private(set) var searchSnapshot: CalendarSearchSnapshot?
    var selectedSearchResult: CalendarObjectKey?
    private var searchEpoch = 0
    private var searching = false

    init(
        model: CalendarModel, settingsStore: CalendarSettingsStore, clock: any CalendarClock,
        router: any CalendarLinkRouter, datePicker: any CalendarDatePickerProvider, calendar: Calendar = .current,
        dictationState: @escaping @MainActor () -> DictationState = { .idle }, popover: NSPopover = NSPopover(),
        dictationText: CalendarDictationTextReader? = nil
    ) {
        self.model = model
        self.settingsStore = settingsStore
        self.clock = clock
        self.dictationState = dictationState
        self.router = router
        self.datePicker = datePicker
        popovers = CalendarPopoverCoordinator(
            datePicker: datePicker, router: router, popover: popover, dictationText: dictationText)
        baseCalendar = calendar
        settings = settingsStore.load()
        now = clock.now
        model.setHiddenCalendars(settingsStore.loadHiddenCalendars())
        model.service.onEventDataInvalidated = { [weak self] in self?.invalidateSearch() }
        popovers.goToWeekEvent = { [weak self] event in self?.goToMovedWeekEvent(event) }
        popovers.currentTime = { [weak self] in self?.now ?? .now }
        popovers.viewKey = { [weak self] in self?.handleViewKey($0) == true }
        popovers.monthAnchor = { [weak self] in self?.monthPill($0)?.anchor.view }
        popovers.focusMonthPill = { [weak self] in self?.focusMonthPill($0) }
        popovers.canAddEvents = { [weak self] in self?.canAddEvents ?? false }
        popovers.newEvent = { [weak self] in self?.newEvent() }
        popovers.newAllDayEvent = { [weak self] in self?.newEvent(at: $0, allDay: true) }
        popovers.editEvent = { [weak self] in self?.editEvent($0) }
        popovers.cancelNudge = { [weak self] in self?.cancelNudge() ?? false }
        popovers.moveEvent = { [weak self] key, minutes, days in
            guard let self else { return }
            // Details open on another event would take the move.
            if let open = model.openPopover, open != .event(key) { dismissGridPopovers() }
            model.selection = .event(key)
            nudgeSelection(minutes: minutes, days: days, fromKeyboard: false)
        }
        popovers.showsEventZone = { [weak self] in self?.settings.timeZoneSupport ?? false }
        updateTodayInterval()
        let ticks = clock.ticks()
        tickTask = Task { [weak self] in
            for await date in ticks {
                guard let self else { return }
                now = date
                updateTodayInterval()
            }
        }
    }

    isolated deinit {
        tickTask?.cancel()
    }

    /// The display calendar: the Mac's, with Settings › Calendar's first weekday.
    var calendar: Calendar { settings.calendar(base: baseCalendar) }

    /// Read the live controller state in the view's observation scope; no second timer or state feed.
    var isLive: Bool { LibraryWindowModel.isLive(dictationState()) }

    /// A mounted section view appeared. SwiftUI can run a replacement view's `onAppear` before the old view's
    /// `onDisappear` (a branch change in the library's detail column), so only the latest mount hides the section.
    func viewAppeared(_ mount: UUID) {
        mountedView = mount
        setVisible(true)
    }

    func viewDisappeared(_ mount: UUID) {
        guard mountedView == mount else { return }
        mountedView = nil
        setVisible(false)
    }

    /// Only the header on screen takes its actions with it: a replacement's `onAppear` can run before the old header's
    /// `onDisappear`, which had left Go to Date and the hidden list without a target.
    func headerDisappeared(_ mount: UUID) {
        guard mountedHeader == mount else { return }
        mountedHeader = nil
        activatePeriodTitle = nil
        activateHiddenList = nil
        datePicker.closeGoToDate(restoreFocus: false)
        dismissHiddenList()
    }

    /// The section root appeared or disappeared, independently of the window's occlusion (review E11).
    func setVisible(_ shown: Bool) {
        guard shown != sectionShown else { return }
        sectionShown = shown
        if !shown { dismissGridPopovers() }
        if shown && !hasAppeared {
            hasAppeared = true
            now = clock.now
            updateTodayInterval()
            if model.period.interval.contains(now) { scrollNearNow() }
        }
        updateSurfaceVisibility()
    }

    func setWindowVisible(_ visible: Bool) {
        guard visible != windowVisible else { return }
        windowVisible = visible
        if !visible { dismissGridPopovers() }
        updateSurfaceVisibility()
    }

    func dismissGridPopovers() {
        popovers.dismissGridPopovers()
        model.openPopover = nil
    }

    private func updateSurfaceVisibility() {
        let visible = sectionShown && windowVisible
        if !visible {
            // Occlusion does not unmount search. Its results live outside the service's expiring grid caches.
            invalidateSearch()
        }
        model.service.updateVisibility(sectionShown: sectionShown, windowVisible: windowVisible)
        // Five minutes out of sight drops the overlay, and with it the unsaved event's block.
        if visible, editor != nil { drawDraft() }
        (clock as? LibraryCalendarClock)?.setSurfaceVisible(visible)
        updateDayLedgerDisplay()
    }

    private func updateDayLedgerDisplay() {
        model.setDayLedgerDisplay(
            calendar: sectionShown && windowVisible && !searching ? calendar : nil,
            showDeclined: settings.showDeclined)
    }

    func update(_ change: (inout CalendarSettings) -> Void) {
        var next = settings
        change(&next)
        guard next != settings else { return }
        let stoppedEditing = settings.editing && !next.editing
        defer { if stoppedEditing { finishChanges() } }
        let previousCalendar = calendar
        let nextCalendar = next.calendar(base: baseCalendar)
        let weekdayChanged = previousCalendar.firstWeekday != nextCalendar.firstWeekday
        let zoneChanged = previousCalendar.timeZone != nextCalendar.timeZone
        let view = model.period.view
        let days = weekdayChanged || zoneChanged ? visibleDays : []
        // Keep the middle of the visible week in view when its boundaries change.
        let anchor = days.isEmpty ? yearDateFocus ?? model.period.interval.start : days[days.count / 2]
        // A new number of days per week redraws every block; D32 closes the event popover rather than follow it.
        let daysPerWeekChanged = settings.daysPerWeek != next.daysPerWeek
        let changesDictationGrid =
            settings.haloKinds.contains(.dictation) && !next.haloKinds.contains(.dictation)
            || settings.daysPerWeek != next.daysPerWeek || settings.timeZoneSupport != next.timeZoneSupport
        settings = next
        settingsStore.save(next)
        if changesDictationGrid, case .halo(.dictation, _)? = model.openPopover {
            dismissGridPopovers()
        }
        if daysPerWeekChanged, !weekdayChanged, !zoneChanged { dismissGridPopovers() }
        if weekdayChanged || zoneChanged {
            dismissGridPopovers()
            if zoneChanged {
                let day =
                    CalendarTimeRules.wallClockDate(anchor, from: previousCalendar.timeZone, to: nextCalendar.timeZone)
                    ?? anchor
                let restoreYearFocus = yearDateFocus != nil
                show(view, containing: day)
                if restoreYearFocus { yearDateFocus = nextCalendar.startOfDay(for: day) }
            } else if view == .week {
                show(.week, containing: anchor)
            }
        }
        updateTodayInterval()
        updateDayLedgerDisplay()
    }

    func setHiddenCalendars(_ hidden: Set<HiddenCalendar>) {
        model.setHiddenCalendars(hidden)
        settingsStore.saveHiddenCalendars(hidden)
    }

    private func updateTodayInterval() {
        let displayCalendar = calendar
        model.service.showToday(displayCalendar.dateInterval(of: .day, for: now), in: displayCalendar.timeZone)
    }

    // MARK: Access

    var showsCalendarAccessPrompt: Bool {
        model.service.access == .notDetermined && !dismissedAccessPrompt
    }

    var offersCalendarAccessRecovery: Bool {
        model.service.access == .denied || model.service.access == .writeOnly
    }

    func dismissCalendarAccessPrompt() {
        dismissedAccessPrompt = true
    }

    func requestCalendarAccess() async {
        guard model.service.access == .notDetermined, !requestingCalendarAccess else { return }
        requestingCalendarAccess = true
        defer { requestingCalendarAccess = false }
        await model.service.requestFullAccess()
    }

    func openCalendarAccessSettings() async {
        guard offersCalendarAccessRecovery else { return }
        await router.perform(.openCalendarAccessSettings)
    }

    // MARK: Header

    /// The days Day and Week name: from the strip's leading day (at least half visible), as many as the view shows.
    var visibleDays: [Date] {
        let view = model.period.view
        guard view == .day || view == .week else { return [] }
        let count = view == .day ? 1 : (settings.weekdaysOnly ? 5 : 7)
        var days: [Date] = []
        var day = calendar.startOfDay(for: model.stripPosition.leadingDay)
        while days.count < count {
            if !(settings.weekdaysOnly && view == .week && calendar.isDateInWeekend(day)) { days.append(day) }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return days
    }

    /// The period title; in Day and Week it follows the strip live (D27).
    var title: String {
        CalendarHeaderText.title(
            view: model.period.view, days: visibleDays, period: model.period.interval, calendar: calendar)
    }

    /// The events the period shows, for the toolbar subtitle (D3).
    var periodEventCount: Int {
        let days = visibleDays
        let displayCalendar = calendar
        // Month and Year use a single interval. The five-day Week strip can skip a weekend within its span.
        let intervals =
            days.isEmpty
            ? [model.period.interval]
            : days.compactMap { displayCalendar.dateInterval(of: .day, for: $0) }
        return model.occurrences.values.count { event in
            guard settings.showDeclined || event.ownStatus != .declined else { return false }
            let projected = CalendarWeekGrid.project(event, to: displayCalendar.timeZone)
            return intervals.contains { CalendarOccurrenceCache.overlaps(projected, $0) }
        }
    }

    /// Empty until the period has been read, so "No events" is never shown for a calendar Halo has not looked at.
    var subtitle: String {
        let count = periodEventCount
        guard count > 0 || model.service.hasRead(model.period.interval) else { return "" }
        return CalendarHeaderText.subtitle(count: count, view: model.period.view)
    }

    /// The hidden calendars that still exist, by identifier or by source and title (review E12).
    var hiddenCalendarCount: Int { model.service.hiddenCalendarIDs.count }

    var hiddenKinds: [CalendarHaloKind] {
        sourcedKinds.subtracting(settings.haloKinds).sorted { $0.rawValue < $1.rawValue }
    }

    var hiddenLabel: String? { CalendarHeaderText.hidden(calendars: hiddenCalendarCount, kinds: hiddenKinds) }

    /// Keep the opening set of rows while the popover is up. Their check states and the count remain live.
    var hiddenListRows: HiddenListRows?

    struct HiddenListRows {
        let calendarIDs: Set<String>
        let kinds: Set<CalendarHaloKind>
    }

    var hiddenRowsToShow: HiddenListRows? {
        let ids = model.service.hiddenCalendarIDs
        let kinds = Set(hiddenKinds)
        guard !ids.isEmpty || !kinds.isEmpty else { return nil }
        return HiddenListRows(calendarIDs: ids, kinds: kinds)
    }

    func showHiddenList() { activateHiddenList?() }

    func showCalendarList() {
        guard let revealCalendarSidebar else { return }
        dismissHiddenList()
        revealCalendarSidebar()
        if !model.service.calendars.isEmpty { calendarListRevealID += 1 }
    }

    /// Consume the request only when the sidebar header has mounted, and only once across remounts.
    func beginCalendarListFlash(for id: Int) -> Bool {
        guard id == calendarListRevealID, id > calendarListFlashID else { return false }
        calendarListFlashID = id
        return true
    }

    func showAllCalendars() {
        setHiddenCalendars([])
        update { $0.haloKinds.formUnion(sourcedKinds) }
        popovers.dismissHiddenList(restoreFocus: true)
    }

    func dismissHiddenList() { popovers.dismissHiddenList() }

    // MARK: Changes (add-calendar-editing)

    /// What the writer takes from the app; the app sets these after it makes the section.
    @ObservationIgnored var undoManager: () -> UndoManager? = { nil }
    @ObservationIgnored var postCalendarToast: (CalendarToast) -> Void = { _ in }
    @ObservationIgnored var retireCalendarToast: () -> Void = {}
    @ObservationIgnored var deleteDelay: () -> Duration = { .seconds(10) }

    @ObservationIgnored private(set) lazy var writer = CalendarWriter(
        service: model.service,
        environment: CalendarWriterEnvironment(
            isAvailable: { [weak self] in self?.isEditingAvailable() ?? false },
            isAllowed: { [weak self] in self?.settings.editing ?? false },
            allow: { [weak self] in self?.update { $0.editing = true } },
            undoManager: { [weak self] in self?.undoManager() },
            deleteDelay: { [weak self] in self?.deleteDelay() ?? .seconds(10) },
            displayZone: { [weak self] in self?.calendar.timeZone ?? .current },
            forgetRecordIntent: { [weak self] key in _ = await self?.router.perform(.forgetRecordIntent(key)) },
            postToast: { [weak self] in self?.postCalendarToast($0) },
            retireToast: { [weak self] in self?.retireCalendarToast() }))

    func deleteEvent(_ key: OccurrenceKey) {
        // Presses not yet saved go: the calendar still holds the event where it was, and saving them after the delete
        // would bring the event back.
        let unmoved = nudge.flatMap { $0.occurrence.key == key ? $0.occurrence : nil }
        if unmoved != nil { _ = cancelNudge() }
        guard let drawn = unmoved ?? model.occurrences[key] else { return }
        if model.openPopover == .event(key) { dismissGridPopovers() }
        let moving = savingNudges.last { $0.occurrence.key == key }
        Task {
            // Moves made before are saved first, with their questions; one of this event would draw it again.
            await saveNudge()
            await writer.delete(moving.map { $0.saved ?? $0.occurrence } ?? drawn)
        }
    }

    // MARK: Editor

    /// The event being typed. It outlives the sheet, so a cancelled question brings it back.
    private(set) var editor: CalendarEventEditorModel?
    /// `CalendarEditing.isAvailable`; tests replace it before the writer is made.
    @ObservationIgnored var isEditingAvailable: () -> Bool = { CalendarEditing.isAvailable }
    @ObservationIgnored private var openingEditor = false
    @ObservationIgnored private var nudge: CalendarNudge?
    /// Presses being saved, oldest first.
    @ObservationIgnored private var savingNudges: [CalendarNudge] = []
    @ObservationIgnored var nudgeDelay = Duration.milliseconds(600)
    /// While VoiceOver runs, Control-Option is its own chord and the nudges do nothing (D18).
    @ObservationIgnored var isVoiceOverRunning: () -> Bool = { NSWorkspace.shared.isVoiceOverEnabled }

    /// The editor or a question is up.
    var showsSheet: Bool { writer.prompt != nil || editor != nil }

    var canAddEvents: Bool { isEditingAvailable() && model.service.access == .fullAccess }

    /// The selected event when this build may change it.
    var changeableSelection: CalendarOccurrence? {
        guard canAddEvents, !searching, editor == nil, case .event(let key)? = model.openPopover ?? model.selection,
            let occurrence = model.occurrences[key], occurrence.readOnlyReason == nil
        else { return nil }
        return occurrence
    }

    private var writableCalendars: [CalendarInfo] {
        model.service.calendars.filter { $0.isWritable && $0.kind == .standard }
    }

    /// Every way to add an event ends here (1.12). `date`: the clicked slot or day; nil picks the slot cursor, else
    /// the next half hour when today is on screen, else 9 AM on the first day on screen.
    func newEvent(at date: Date? = nil, allDay: Bool = false) {
        guard canAddEvents, editor == nil, !openingEditor else { return }
        if model.period.view == .year { show(.day, containing: date ?? now) }
        let (start, end) = newEventTimes(at: date, allDay: allDay)
        openingEditor = true
        Task {
            defer { openingEditor = false }
            guard await writer.ensureAllowed() else { return }
            await saveNudge()
            guard let calendarID = await newEventCalendarID() else { return }
            popovers.dismissGridPopovers()
            model.openPopover = nil
            present(
                .new,
                draft: CalendarEventDraft(
                    calendarID: calendarID, start: start, end: end, isAllDay: allDay,
                    timeZone: allDay ? nil : calendar.timeZone))
        }
    }

    /// A double-click on a Month day: the next half hour today, else 9 AM.
    func newEvent(onDay day: Date) {
        let start =
            calendar.isDate(day, inSameDayAs: now)
            ? CalendarWriteTimes.newEvent(at: now, calendar: calendar).start
            : calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day
        newEvent(at: start)
    }

    private func newEventTimes(at date: Date?, allDay: Bool) -> (Date, Date) {
        let calendar = self.calendar
        let days = visibleDays
        // The cursor outlives a change of period or view, where nobody sees it.
        let cursor = model.slotCursor.flatMap { slot in
            days.contains { calendar.isDate($0, inSameDayAs: slot) } ? slot : nil
        }
        let today =
            days.isEmpty
            ? model.period.interval.contains(now) : days.contains { calendar.isDate($0, inSameDayAs: now) }
        let first = days.first ?? model.period.interval.start
        if allDay {
            let day = calendar.startOfDay(for: date ?? cursor ?? (today ? now : first))
            return (day, calendar.date(byAdding: .day, value: 1, to: day) ?? day)
        }
        if let slot = date ?? cursor {
            return (slot, slot.addingTimeInterval(Double(CalendarWriteTimes.defaultMinutes) * 60))
        }
        if today {
            let interval = CalendarWriteTimes.newEvent(at: now, calendar: calendar)
            return (interval.start, interval.end)
        }
        let nine = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: first) ?? first
        return (nine, nine.addingTimeInterval(Double(CalendarWriteTimes.defaultMinutes) * 60))
    }

    /// The Mac's default calendar when it can be written, else the first that can; says so when none can (D16).
    private func newEventCalendarID() async -> String? {
        let id = await model.service.store.defaultCalendarID()
        await model.service.loadCalendars()
        guard let id, !writableCalendars.isEmpty else {
            postCalendarToast(CalendarToast(title: CalendarToastCopy.noneWritable))
            return nil
        }
        return id
    }

    /// Opens the editor on an existing event. Notes and alerts follow; Save waits for them.
    func editEvent(_ key: OccurrenceKey) {
        guard canCopyOrChange(key) else { return }
        openingEditor = true
        Task {
            defer { openingEditor = false }
            guard await writer.ensureAllowed(), let occurrence = await settledEvent(key) else { return }
            popovers.dismissGridPopovers()
            model.openPopover = nil
            let editorModel = present(.existing(occurrence), draft: shownDraft(occurrence))
            editorModel.isLoadingDetail = true
            if let read = await model.service.detail(for: occurrence, presentation: nil) {
                editorModel.loaded(notes: read.notes, alerts: read.alerts)
            } else if model.service.access != .fullAccess {
                guard editor === editorModel else { return }
                closeEditor()
                postCalendarToast(CalendarToast(title: CalendarToastCopy.failure(.accessLost, undoing: false)))
            } else {
                editorModel.isLoadingDetail = false
                editorModel.isGone = true
            }
        }
    }

    /// A copy at the same time as an unsaved new event: no guests and no repeat (5.3).
    func duplicateEvent(_ key: OccurrenceKey) {
        guard canCopyOrChange(key) else { return }
        openingEditor = true
        Task {
            defer { openingEditor = false }
            guard await writer.ensureAllowed(), let occurrence = await settledEvent(key) else { return }
            let read = await model.service.detail(for: occurrence, presentation: nil)
            var copy = shownDraft(occurrence)
            copy.recurrence = nil
            copy.notes = CalendarEventDraft.text(read?.notes)
            copy.alerts = read?.alerts ?? []
            if !writableCalendars.contains(where: { $0.id == copy.calendarID }) {
                guard let id = await newEventCalendarID() else { return }
                copy.calendarID = id
            }
            popovers.dismissGridPopovers()
            model.openPopover = nil
            present(.new, draft: copy)
        }
    }

    private func canCopyOrChange(_ key: OccurrenceKey) -> Bool {
        guard canAddEvents, editor == nil, !openingEditor, let occurrence = model.occurrences[key] else { return false }
        return occurrence.readOnlyReason == nil
    }

    /// The event as the calendar holds it. Waiting arrow presses are saved first, with their question: the editor
    /// compares with what it opened on, and a question about another event would come up over it. Nil when presses on
    /// this event were not saved.
    private func settledEvent(_ key: OccurrenceKey) async -> CalendarOccurrence? {
        let moved = nudge?.occurrence.key == key ? nudge : savingNudges.last { $0.occurrence.key == key }
        await saveNudge()
        guard let event = moved == nil ? model.occurrences[key] : moved?.saved else { return nil }
        return await writer.written(event)
    }

    private func shownDraft(_ occurrence: CalendarOccurrence) -> CalendarEventDraft {
        var draft = CalendarEventDraft(occurrence: CalendarWeekGrid.project(occurrence, to: displayZone))
        if let fetchZone = occurrence.fetchZone {
            draft.recurrence = CalendarWriteTimes.movingEnd(of: draft.recurrence, from: fetchZone, to: displayZone)
        }
        return draft
    }

    @discardableResult private func present(_ target: CalendarEditorTarget, draft: CalendarEventDraft)
        -> CalendarEventEditorModel
    {
        let moment = now
        let editorModel = CalendarEventEditorModel(
            target: target, draft: draft, calendars: writableCalendars,
            hiddenCalendarIDs: model.service.hiddenCalendarIDs, calendar: calendar, now: { moment })
        editorModel.onChange = { [weak self] in self?.drawDraft() }
        editor = editorModel
        drawDraft()
        return editorModel
    }

    /// The new event follows the fields on the grid while they change (D6).
    private func drawDraft() {
        let block: CalendarOccurrence? =
            if let editor, editor.isNew, !editor.isSaving {
                writer.draftBlock(editor.result)
            } else {
                nil
            }
        model.service.updatePending {
            if let block {
                $0.set(.init(value: block, after: CalendarPendingOverlay.writing), for: CalendarPendingOverlay.draftKey)
            } else {
                $0.discard(CalendarPendingOverlay.draftKey)
            }
        }
    }

    func saveEditor() {
        guard let current = editor, current.canSave else { return }
        let draft = current.result
        current.isSaving = true
        // The writer draws its own block for a new event.
        drawDraft()
        Task {
            switch current.target {
            case .new:
                finishEditor(current, await writer.create(draft))
            case .existing(let occurrence):
                finishEditor(current, await writer.save(occurrence, from: current.base, to: draft))
            }
        }
    }

    func deleteFromEditor() {
        guard let current = editor, !current.isSaving, case .existing(let occurrence) = current.target else { return }
        current.isSaving = true
        Task { finishEditor(current, await writer.delete(occurrence)) }
    }

    private func finishEditor(_ current: CalendarEventEditorModel, _ outcome: CalendarSaveOutcome) {
        guard editor === current else { return }
        current.isSaving = false
        switch outcome {
        case .saved, .failed(.accessLost): closeEditor()
        case .failed(.changedElsewhere(let newer)): current.conflicted(with: newer)
        case .failed(.gone): current.isGone = true
        case .failed(let error):
            // The toast is on the window behind the sheet.
            current.refusal = CalendarToastCopy.failure(error, undoing: false)
            drawDraft()
        case .cancelled: drawDraft()
        }
    }

    /// Use Newer Version and Keep Mine (D14). `newer` is as stored; the occurrence takes it so the next save compares
    /// with what the calendar holds now.
    func resolveConflict(keepingMine: Bool) {
        guard let current = editor, let newer = current.conflict, case .existing(let occurrence) = current.target
        else { return }
        let updated = writer.occurrence(occurrence, updatedTo: newer)
        var shown = shownDraft(updated)
        shown.notes = newer.notes
        shown.alerts = newer.alerts
        if keepingMine {
            current.keepMine(over: shown, occurrence: updated)
            saveEditor()
        } else {
            current.useNewer(shown, occurrence: updated)
        }
    }

    /// Cancel, Escape or Close: the typed event goes.
    func closeEditor() {
        guard editor != nil else { return }
        editor = nil
        drawDraft()
    }

    // MARK: Nudges

    /// ⌃⌥ arrows: the block moves at once and one save follows the last press (D18, 5.4).
    func nudgeSelection(minutes: Int = 0, days: Int = 0, fromKeyboard: Bool = true) {
        guard !openingEditor, !fromKeyboard || !isVoiceOverRunning() else { return }
        let selected: OccurrenceKey? =
            if case .event(let key)? = model.openPopover ?? model.selection { key } else { nil }
        let next: CalendarNudge
        if let nudge, nudge.occurrence.key == selected {
            next = nudge
            next.timer.cancel()
        } else {
            guard let occurrence = changeableSelection else { return }
            next = CalendarNudge(occurrence: occurrence, from: shownDraft(occurrence))
            if let nudge { startSaving(nudge) }
        }
        next.to = CalendarDragMath.move(next.to, byMinutes: minutes, days: days, calendar: calendar)
        if next.undo == nil, next.to != next.from {
            next.undo = writer.registerPresses(on: next.occurrence) { [weak self, weak next] in
                if let next { self?.takeBack(next) }
            }
        }
        let block = writer.block(next.occurrence, shownAs: next.to)
        model.service.updatePending {
            $0.set(
                .init(original: next.occurrence, value: block, after: CalendarPendingOverlay.writing),
                for: next.occurrence.key)
        }
        let delay = nudgeDelay
        next.timer = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            await self?.saveNudge()
        }
        nudge = next
    }

    /// Saves the waiting presses and lets those before them finish. False when the last ones were not saved.
    @discardableResult func saveNudge() async -> Bool {
        if let pending = nudge {
            nudge = nil
            startSaving(pending)
        }
        return await savingNudges.last?.save?.value ?? true
    }

    /// Presses are saved one event after the other, so their questions come one at a time.
    private func startSaving(_ pending: CalendarNudge) {
        pending.timer.cancel()
        let earlier = savingNudges.last?.save
        savingNudges.append(pending)
        pending.save = Task {
            _ = await earlier?.value
            let saved = await save(pending)
            savingNudges.removeAll { $0 === pending }
            return saved
        }
    }

    private func save(_ pending: CalendarNudge) async -> Bool {
        let key = pending.occurrence.key
        let outcome = await writer.save(
            pending.occurrence, from: pending.from, to: pending.to, moved: true, presses: pending.undo)
        // Nothing was written, because of an answer or because the presses cancelled out, so no write will settle the
        // drawn block. A write that failed took it away itself, and so did Undo.
        if outcome == .cancelled || pending.from == pending.to {
            if pending.undo?.isUsed != true { model.service.updatePending { $0.discard(key) } }
            writer.removeUndo(pending.undo)
        }
        guard outcome == .saved else { return false }
        // A moved series has a new key.
        pending.saved = model.service.pending.entries[key]?.value ?? pending.occurrence
        return true
    }

    /// Escape before the save.
    func cancelNudge() -> Bool {
        guard let pending = nudge else { return false }
        writer.removeUndo(pending.undo)
        takeBack(pending)
        return true
    }

    /// The block goes back and nothing is written. The writer stops presses that already wait for their save.
    private func takeBack(_ pending: CalendarNudge) {
        if nudge === pending { nudge = nil }
        pending.timer.cancel()
        model.service.updatePending { $0.discard(pending.occurrence.key) }
    }

    var hasNudge: Bool { nudge != nil }

    /// Saves the waiting presses when nobody can answer a question anymore: a move that would ask one goes back.
    func settleNudge() async {
        if let nudge, !settings.editing || CalendarWriter.asks(before: nudge.occurrence) { _ = cancelNudge() }
        await saveNudge()
    }

    /// The window closes or editing is turned off: write what is waiting, then take the entries out of Undo, so
    /// Undo cannot write afterwards. An open question is answered with Cancel.
    func finishChanges() {
        if writer.prompt != nil { writer.answer(.cancel) }
        closeEditor()
        Task {
            await settleNudge()
            await writer.flush()
            writer.clearUndo()
        }
    }

    var eventMenuActions: [CalendarEventActions.Item] {
        guard !searching else { return [] }
        switch model.openPopover ?? model.selection {
        case .event(let key) where model.service.access == .fullAccess:
            return CalendarEventActions.items(for: model.occurrences[key], now: now, router: router)
        case .halo(.dictation, let id) where settings.haloKinds.contains(.dictation):
            return popovers.dictationActions(for: id, in: model)
        default:
            return []
        }
    }

    func performEventMenuAction(_ command: CalendarEventActions.Command) {
        guard let item = eventMenuActions.first(where: { $0.command == command }) else { return }
        Task { await router.perform(item.action) }
    }

    var monthPills: [OccurrenceKey: [Date: CalendarMonthPillAction]] = [:]
    weak var lastMonthPill: CalendarAnchor?

    private var selectedMonthPill: CalendarMonthPillAction? {
        guard case .event(let key) = model.selection else { return nil }
        return monthPill(key)
    }

    private func monthPill(_ key: OccurrenceKey) -> CalendarMonthPillAction? {
        guard model.period.view == .month, model.service.access == .fullAccess, model.occurrences[key] != nil,
            let pills = monthPills[key]
        else { return nil }
        let visible = pills.sorted { $0.key < $1.key }.map(\.value).filter {
            guard let view = $0.anchor.view else { return false }
            return view.window != nil && !view.visibleRect.isEmpty
        }
        return visible.first { $0.anchor === lastMonthPill } ?? visible.first
    }

    /// An arrow in Month (D12, D20): up and down step through the drawn pills in time, left and right go to the nearest
    /// one on the previous or next day that has any.
    func monthNeighbor(of key: OccurrenceKey, _ direction: CalendarGridDirection) -> OccurrenceKey? {
        let first = model.period.interval.start
        let stops = CalendarGridStops(
            monthPills.compactMap { key, pills -> CalendarGridStops<OccurrenceKey>.Stop? in
                guard monthPill(key) != nil, let event = model.occurrences[key],
                    let day = pills.keys.min(),
                    let column = calendar.dateComponents([.day], from: first, to: day).day
                else { return nil }
                let start = CalendarWeekGrid.project(event, to: displayZone).start
                let minute =
                    event.isAllDay || start < day
                    ? -1 : Double(CalendarTimeRules.wallClockMinute(of: start, in: calendar))
                return .init(id: key, column: column, minute: minute)
            })
        switch direction {
        case .up: return stops.next(after: key, backward: true)
        case .down: return stops.next(after: key)
        case .left, .right: return stops.nearest(direction, to: key)
        }
    }

    func focusMonthPill(_ key: OccurrenceKey) {
        guard let pill = monthPill(key) else { return }
        model.selection = .event(key)
        lastMonthPill = pill.anchor
        pill.focus()
    }

    var canGetEventInfo: Bool {
        guard !searching else { return false }
        if case .halo(.dictation, let id) = model.openPopover ?? model.selection {
            return settings.haloKinds.contains(.dictation) && popovers.canShowDictation(id, in: model)
        }
        if model.period.view == .month { return selectedMonthPill != nil }
        return model.period.view == .day ? popovers.canFocusDayLedger(in: model) : canGetWeekEventInfo
    }

    func getEventInfo() {
        guard canGetEventInfo else { return }
        if case .halo(.dictation, let id) = model.openPopover ?? model.selection {
            popovers.toggleDictation(id, in: model, calendar: calendar)
        } else if model.period.view == .day {
            popovers.focusDayLedger(in: model)
        } else if let pill = selectedMonthPill {
            if model.openPopover != nil { popovers.dismissEventImmediately() } else { pill.open() }
        } else {
            getWeekEventInfo()
        }
    }

    var canGetWeekEventInfo: Bool {
        guard !searching, model.period.view == .week else { return false }
        if case .event = model.openPopover { return true }
        return popovers.canOpenSelectedWeekEvent(in: model)
    }

    func getWeekEventInfo() {
        guard canGetWeekEventInfo else { return }
        if case .event = model.openPopover {
            popovers.dismissEventImmediately()
        } else {
            popovers.openSelectedWeekEvent(in: model, calendar: calendar)
        }
    }

    // MARK: Search

    var searchScope: CalendarSearchScope? {
        let day = calendar.startOfDay(for: now)
        guard let start = calendar.date(byAdding: .year, value: -1, to: day),
            let end = calendar.date(byAdding: .year, value: 1, to: day)
        else { return nil }
        let service = model.service
        return CalendarSearchScope(
            interval: DateInterval(start: start, end: end), calendar: calendar, access: service.access,
            visible: service.isVisible, hidden: model.hiddenCalendars, kinds: settings.haloKinds,
            generation: max(service.cache.latestGeneration ?? 0, service.yearCache.latestGeneration ?? 0),
            epoch: searchEpoch)
    }

    func loadSearch(_ scope: CalendarSearchScope) async {
        guard scope.visible, !Task.isCancelled, searchScope == scope else { return }
        let halo = await model.searchHaloItems(in: scope.interval, kinds: scope.kinds)
        guard !Task.isCancelled, searchScope == scope else { return }
        let interval = CalendarTimeRules.fetchInterval(for: scope.interval, in: scope.calendar)
        let fetch = await model.service.searchEvents(in: interval)
        guard !Task.isCancelled, searchScope == scope else { return }
        searchSnapshot = CalendarSearchSnapshot(scope: scope, fetch: fetch, halo: halo)
    }

    func beginSearch() {
        searching = true
        updateDayLedgerDisplay()
        dismissGridPopovers()
    }

    func closeSearch() {
        invalidateSearch()
        searching = false
        updateDayLedgerDisplay()
    }

    private func invalidateSearch() {
        searchSnapshot = nil
        selectedSearchResult = nil
        searchEpoch += 1
    }

    func searchRows(query: String) -> [CalendarSearchRow]? {
        guard let searchSnapshot, searchSnapshot.scope == searchScope else { return nil }
        return searchSnapshot.rows(matching: query)
    }

    /// "1 result", "3 results"; "" until the first answer for `query` arrives; nil with no query.
    func searchSubtitle(query: String) -> String? {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        guard let count = searchRows(query: query)?.count else { return "" }
        return count == 1 ? "1 result" : "\(count.formatted(.number.locale(calendar.locale ?? .current))) results"
    }

    func searchGroups(query: String) -> [CalendarSearchGroup]? {
        guard let rows = searchRows(query: query) else { return nil }
        let calendar = self.calendar
        let groups = Dictionary(grouping: rows) { calendar.startOfDay(for: $0.start) }
        return groups.keys.sorted().map { CalendarSearchGroup(day: $0, rows: groups[$0] ?? []) }
    }

    func openSearchResult(query: String, id: CalendarObjectKey? = nil) -> Bool {
        guard let rows = searchRows(query: query) else { return false }
        let row =
            if let id {
                rows.first { $0.id == id }
            } else {
                rows.first { $0.id == selectedSearchResult } ?? rows.first
            }
        guard let row else { return false }
        openDay(row.start)
        model.selection = row.id
        let parts = calendar.dateComponents([.hour, .minute], from: row.start)
        requestScroll(to: max(0, (parts.hour ?? 0) * 60 + (parts.minute ?? 0) - 30))
        return true
    }

    /// The zone the grid shows.
    var displayZone: TimeZone { calendar.timeZone }

    /// The time zone menu: the Mac's zone, the zone shown, and the zones of the period's events.
    var timeZoneChoices: [TimeZone] {
        var zones = [baseCalendar.timeZone, displayZone]
        zones += model.occurrences.values.compactMap(\.timeZone)
        var seen = Set<String>()
        return zones.filter { seen.insert($0.identifier).inserted }
    }

    func setDisplayZone(_ zone: TimeZone) {
        update { $0.displayZoneID = zone.identifier == baseCalendar.timeZone.identifier ? nil : zone.identifier }
    }

    func showView(_ view: CalendarViewKind) {
        guard view != model.period.view else { return }
        let anchor =
            model.period.interval.contains(now) ? now : (visibleDays.first ?? model.period.interval.start)
        show(view, containing: anchor)
    }

    /// Today (review M11): always enabled. Return to today's period, then bring the current hours into view
    /// in Day and Week without selecting an event.
    func today() {
        let view = model.period.view
        if view == .day || view == .week {
            let todayIsVisible = visibleDays.contains { calendar.isDate($0, inSameDayAs: now) }
            if !todayIsVisible || !model.period.interval.contains(now) { goToToday() }
            model.openPopover = nil
            model.selection = nil
            scrollNearNow(stripPeriod: model.period)
        } else if !model.period.interval.contains(now) {
            goToToday()
        }
    }

    private func scrollNearNow(stripPeriod: CalendarPeriod? = nil) {
        let parts = calendar.dateComponents([.hour, .minute], from: now)
        requestScroll(to: max(0, (parts.hour ?? 0) * 60 + (parts.minute ?? 0) - 60), stripPeriod: stripPeriod)
    }

    private func requestScroll(to minute: Int, stripPeriod: CalendarPeriod? = nil) {
        model.scrollAnchor.minute = minute
        scrollRequest = CalendarScrollRequest(minute: minute, id: scrollRequest.id + 1, stripPeriod: stripPeriod)
    }

    /// The title button: Go to Date below it (D17).
    func toggleGoToDate(below anchor: NSView?, restoreTitleFocus: @escaping () -> Void = {}) {
        guard let anchor else { return }
        let day = visibleDays.first ?? yearDateFocus ?? model.period.interval.start
        (datePicker as? SharedCalendarDatePickerProvider)?.configure(calendar: calendar, now: now)
        popovers.toggleGoToDate(below: anchor, day: day, trigger: NSApp.currentEvent) { [weak self] result in
            guard let self else { return }
            switch result {
            case .go(let date):
                goToDate(date)
                if model.period.view != .year { restoreTitleFocus() }
            case .cancel: restoreTitleFocus()
            case .outside, .surfaceChanged: break
            }
        }
    }

    var datePickerEvents: [CalendarOccurrence] {
        let zone = displayZone
        return model.occurrences.values
            .filter { settings.showDeclined || $0.ownStatus != .declined }
            .map { CalendarWeekGrid.project($0, to: zone) }
    }

    static func datePickerMarks(
        in interval: DateInterval, events: [CalendarOccurrence], calendar: Calendar
    ) -> Set<Date> {
        let intersecting = events.filter { CalendarOccurrenceCache.overlaps($0, interval) }
        var day = calendar.startOfDay(for: interval.start)
        var marks: Set<Date> = []
        while day < interval.end, let next = calendar.date(byAdding: .day, value: 1, to: day), next > day {
            let span = DateInterval(start: day, end: next)
            if intersecting.contains(where: { CalendarOccurrenceCache.overlaps($0, span) }) { marks.insert(day) }
            day = next
        }
        return marks
    }

    /// Go to a civil day; Year focuses the day in place.
    func goToDate(_ date: Date) {
        let view = viewForDateDestination(date)
        show(view, containing: date)
        if view == .year { yearDateFocus = calendar.startOfDay(for: date) }
    }

    /// A five-day Week has no weekend columns. Use Day for that destination without changing the setting.
    private func viewForDateDestination(_ date: Date) -> CalendarViewKind {
        let view = model.period.view
        if view == .week && settings.weekdaysOnly && calendar.isDateInWeekend(date) { return .day }
        return view
    }

    /// The now and next line (U5) is independent of the period. Wait for a successful read of today.
    var nowNext: NowNext<OccurrenceKey>? {
        guard let today = model.service.todayOccurrences else { return nil }
        let events =
            today
            .filter { settings.showDeclined || $0.ownStatus != .declined }
            .map { occurrence in
                NowNextEvent(
                    key: occurrence.key, title: occurrence.title.isEmpty ? "New Event" : occurrence.title,
                    start: occurrence.start, end: occurrence.end, isAllDay: occurrence.isAllDay,
                    isArmed: router.availability(.recordIntent(occurrence.key)) != .hidden
                        && router.isRecordIntentOn(occurrence.key))
            }
        return NowNext(events: events, now: now, calendar: calendar, recordServed: events.contains { $0.isArmed })
    }

    /// An event name in the now and next line: today's period, the event selected and its hour in view.
    func jump(to key: OccurrenceKey) {
        guard let occurrence = model.service.todayOccurrences?.first(where: { $0.key == key }) else { return }
        let view = model.period.view
        if settings.weekdaysOnly && calendar.isDateInWeekend(now) && view != .day {
            show(.day, containing: now)
        } else if view == .month || view == .year {
            show(.week, containing: now)
        } else if !visibleDays.contains(where: { calendar.isDate($0, inSameDayAs: now) }) {
            show(view, containing: now)
        }
        model.selection = .event(key)
        let parts = calendar.dateComponents([.hour, .minute], from: occurrence.start)
        let minute = max(0, (parts.hour ?? 0) * 60 + (parts.minute ?? 0) - 30)
        requestScroll(to: minute)
    }

    // MARK: Periods

    /// The period of `view` that contains `date`: the day, the week from the first weekday (weekdays only with a
    /// 5-day week), the month or the year.
    static func period(
        _ view: CalendarViewKind, containing date: Date, settings: CalendarSettings, calendar: Calendar
    ) -> CalendarPeriod {
        let day = calendar.startOfDay(for: date)
        switch view {
        case .day, .week:
            let probe = CalendarPeriod(view: view, interval: DateInterval(start: day, duration: 0))
            let days = CalendarWeekGrid.days(for: probe, settings: settings, calendar: calendar)
            return CalendarPeriod(view: view, interval: CalendarWeekGrid.interval(of: days, calendar: calendar))
        case .month:
            let interval = calendar.dateInterval(of: .month, for: day) ?? DateInterval(start: day, duration: 0)
            return CalendarPeriod(view: .month, interval: interval)
        case .year:
            let interval = calendar.dateInterval(of: .year, for: day) ?? DateInterval(start: day, duration: 0)
            return CalendarPeriod(view: .year, interval: interval)
        }
    }

    /// The period after (`steps` > 0) or before the shown one, by its own unit.
    func stepped(_ steps: Int) -> CalendarPeriod {
        let period = model.period
        let component: Calendar.Component =
            switch period.view {
            case .day: .day
            case .week: .weekOfYear
            case .month: .month
            case .year: .year
            }
        let date = calendar.date(byAdding: component, value: steps, to: period.interval.start) ?? period.interval.start
        return Self.period(period.view, containing: date, settings: settings, calendar: calendar)
    }

    func show(_ view: CalendarViewKind, containing date: Date) {
        let period = Self.period(view, containing: date, settings: settings, calendar: calendar)
        yearDateFocus = nil
        model.show(period)
        model.stripPosition = CalendarStripPosition(leadingDay: period.interval.start)
    }

    /// A Month day number, the overflow header or a Year day: Day on that date.
    func openDay(_ date: Date) {
        show(.day, containing: date)
    }

    /// A Year month title's double-click: Month on that month.
    func openMonth(_ date: Date) {
        show(.month, containing: date)
    }

    func goToToday() {
        show(viewForDateDestination(now), containing: now)
    }

    private func goToMovedWeekEvent(_ event: CalendarOccurrence) {
        let period = Self.period(.week, containing: event.start, settings: settings, calendar: calendar)
        model.show(period, keepingWeekEvent: event.key)
        let time = calendar.dateComponents([.hour, .minute], from: event.start)
        requestScroll(to: max(0, (time.hour ?? 0) * 60 + (time.minute ?? 0) - 60))
    }

    /// The palette's and the menus' period commands (D20).
    func perform(_ command: PaletteCommand) {
        switch command {
        case .previousPeriod:
            yearDateFocus = nil
            model.show(stepped(-1))
        case .nextPeriod:
            yearDateFocus = nil
            model.show(stepped(1))
        case .today: today()
        case .calendarView(let index):
            let views = CalendarViewKind.allCases
            if views.indices.contains(index - 1) { showView(views[index - 1]) }
        case .goToDate: activatePeriodTitle?()
        case .newEvent: newEvent()
        default: break
        }
    }

    /// Shows a library notice at the window's bottom edge (D36); the App sets it.
    @ObservationIgnored var showNotice: ((LibraryNotice) -> Void)?
    /// Whether a menu binds ⌘T in this build (D36); the App sets it from its registry.
    @ObservationIgnored var commandTIsFree = CalendarChordTip.commandTIsFree(registry: .shipping)

    /// A dictation is listening, paused or finishing.
    private var isDictating: Bool {
        switch dictationState() {
        case .listening, .paused, .finalizing: true
        case .idle, .inserted, .failed: false
        }
    }

    /// Shows `tip` once, never during a dictation (D36). True when it showed.
    @discardableResult func offerTip(_ tip: CalendarChordTip, leftCalendar: Bool = false) -> Bool {
        guard !isDictating, !settingsStore.tipShown(tip), let showNotice else { return false }
        settingsStore.markTipShown(tip)
        showNotice(tip.notice(leftCalendar: leftCalendar))
        return true
    }

    /// D, W, M and Y in the grid show Day, Week, Month and Year; T goes to today (D20). The AppKit strip
    /// handles ⌘F directly because the enclosing SwiftUI root may never receive it. A free ⌘T offers a tip (D36).
    func handleViewKey(_ key: String, command: Bool = false) -> Bool {
        let key = key.lowercased()
        if command {
            if key == "f" { return focusToolbarSearch?() == true }
            guard key == "t", commandTIsFree else { return false }
            offerTip(.today)
            return true
        }
        if key == "t" {
            today()
            return true
        }
        guard let index = LibraryShortcuts.calendarViewKeys.firstIndex(of: key) else { return false }
        perform(.calendarView(index + 1))
        return true
    }

    /// View › Previous Day and Next Day (⌃⌘← ⌃⌘→, D20): one column along the strip in Day and Week.
    var canStepDay: Bool { model.period.view == .day || model.period.view == .week }

    func stepDay(_ columns: Int) {
        guard canStepDay else { return }
        if let strip = model.stripCoordinator?.view {
            strip.move(byColumns: columns)
        } else {
            let start = model.period.interval.start
            show(model.period.view, containing: calendar.date(byAdding: .day, value: columns, to: start) ?? start)
        }
    }

    /// View › Zoom In and Zoom Out (⌘+ ⌘−, pinch; D4, U11): one hour height step in Day and Week, stopping at the
    /// ends; block text follows the height. Month and Year keep their size (Decisions). The minute at the top of
    /// the hours stays put.
    func zoom(_ steps: Int) {
        guard canStepDay else { return }
        let next = CalendarZoom.hourHeight(from: settings.hourHeight, steps: steps)
        guard next != settings.hourHeight else { return }
        let minute = model.scrollAnchor.minute
        update { $0.hourHeight = next }
        requestScroll(to: minute)
    }

    func canZoom(_ steps: Int) -> Bool {
        canStepDay && CalendarZoom.hourHeight(from: settings.hourHeight, steps: steps) != settings.hourHeight
    }
}

/// Arrow presses on one event until they are saved: what it was and where it is drawn now.
final class CalendarNudge {
    let occurrence: CalendarOccurrence
    let from: CalendarEventDraft
    var to: CalendarEventDraft
    var timer: Task<Void, Never> = Task {}
    /// Their entry in Edit > Undo, from the first press that moves the event.
    var undo: CalendarWriter.UndoToken?
    /// Runs from the moment they are being saved. False when they were not.
    var save: Task<Bool, Never>?
    /// The event as the save left it.
    var saved: CalendarOccurrence?

    init(occurrence: CalendarOccurrence, from: CalendarEventDraft) {
        self.occurrence = occurrence
        self.from = from
        to = from
    }
}

/// A drawn Month pill: where its popover points, how it opens and how it takes keyboard focus.
struct CalendarMonthPillAction {
    let anchor: CalendarAnchor
    let open: () -> Void
    let focus: () -> Void
}

/// A scroll of the hours to `minute`, applied once per `id`.
nonisolated struct CalendarScrollRequest: Equatable, Sendable {
    var minute: Int
    var id: Int
    /// Today owns the horizontal destination as well, even if a swipe settles before the next view update.
    var stripPeriod: CalendarPeriod? = nil
}

/// The Calendar section root (D2): Day and Week on the day strip, Month and Year.
struct CalendarSectionView: View {
    @Bindable var section: CalendarSection
    @Binding var query: String
    @State private var mount = UUID()

    init(section: CalendarSection, query: Binding<String> = .constant("")) {
        self.section = section
        _query = query
    }

    var body: some View {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        Group {
            if search.isEmpty {
                content
            } else {
                let scope = section.searchScope
                CalendarSearchResultsView(section: section, query: search, open: activateSearchResult) { query = "" }
                    .task(id: scope) {
                        if let scope { await section.loadSearch(scope) }
                    }
                    .onAppear { section.beginSearch() }
                    .onDisappear { section.closeSearch() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                CalendarSectionHeader(section: section)
                accessBanner
            }
            .background(HaloTokens.Color.ground.color)
        }
        .background { ColumnGround() }
        .sheet(isPresented: sheet) {
            // A question asked while saving replaces the editor inside the same sheet, so neither is lost.
            if let prompt = section.writer.prompt {
                CalendarEditPromptView(question: CalendarEditQuestion(prompt)) { section.writer.answer($0) }
            } else if let editor = section.editor {
                CalendarEventEditorView(
                    model: editor, save: { section.saveEditor() }, cancel: { section.closeEditor() },
                    delete: editor.isNew ? nil : { section.deleteFromEditor() },
                    useNewer: { section.resolveConflict(keepingMine: false) },
                    keepMine: { section.resolveConflict(keepingMine: true) })
            }
        }
        .onAppear { section.viewAppeared(mount) }
        .onDisappear { section.viewDisappeared(mount) }
        .onChange(of: section.subtitle, initial: true) { _, subtitle in section.onSubtitle?(subtitle) }
        .onChange(of: section.canAddEvents, initial: true) { _, can in section.onCanAddEvents?(can) }
        .onChange(of: section.searchSubtitle(query: query), initial: true) { _, subtitle in
            section.onSearchSubtitle?(subtitle)
        }
    }

    /// Dismissing a question any other way answers Cancel. The editor closes only through its own buttons.
    private var sheet: Binding<Bool> {
        Binding(
            get: { section.showsSheet },
            set: { shown in
                if !shown, section.writer.prompt != nil { section.writer.answer(.cancel) }
            })
    }

    func activateSearchResult(_ id: CalendarObjectKey?) -> Bool {
        // Read the live query binding in case the action came from an older render.
        guard section.openSearchResult(query: query, id: id) else { return false }
        query = ""
        return true
    }

    @ViewBuilder private var accessBanner: some View {
        switch section.model.service.access {
        case .notDetermined where section.showsCalendarAccessPrompt:
            banner("See your calendar here. Halo shows your events next to your dictations.") {
                CalendarBannerButton(title: "Show My Calendar", enabled: !section.requestingCalendarAccess) {
                    Task { await section.requestCalendarAccess() }
                }
                .fixedSize()
                Button("Not Now") { section.dismissCalendarAccessPrompt() }
                    .buttonStyle(HaloButtonStyle(.plain, size: .small))
                    .disabled(section.requestingCalendarAccess)
            }
        case .denied:
            banner("Halo can't see your calendar.", warning: true) { recoveryButton }
        case .writeOnly:
            banner("Halo needs Full Access to show your events.") { recoveryButton }
        case .restricted:
            banner("Calendar access is turned off on this Mac by its administrator.") {}
        case .fullAccess where section.model.service.fetchFailed:
            banner("Couldn't read your calendar.", warning: true) {
                CalendarBannerButton(title: "Try Again") { section.model.service.retry() }
                    .fixedSize()
            }
        case .notDetermined, .fullAccess:
            EmptyView()
        }
    }

    @ViewBuilder private var recoveryButton: some View {
        if case .shown(let help) = section.router.availability(.openCalendarAccessSettings) {
            CalendarBannerButton(title: "Open System Settings", help: help) {
                Task { await section.openCalendarAccessSettings() }
            }
            .fixedSize()
        }
    }

    private func banner<Actions: View>(
        _ message: String, warning: Bool = false, @ViewBuilder actions: () -> Actions
    ) -> some View {
        HStack(spacing: HaloTokens.Spacing.sm) {
            if warning { StatusGlyph(.attention) }
            Text(message)
                .haloTextStyle(HaloTokens.Typography.callout)
                .foregroundStyle(HaloTokens.Color.ink.color)
            Spacer(minLength: HaloTokens.Spacing.sm)
            actions()
        }
        .padding(.horizontal, HaloTokens.Spacing.lg)
        .padding(.vertical, HaloTokens.Spacing.sm)
        .background(HaloTokens.Color.surface.color)
    }

    @ViewBuilder private var content: some View {
        let model = section.model
        switch model.period.view {
        case .day, .week:
            HStack(spacing: 0) {
                CalendarDayWeekView(
                    model: model, settings: section.settings, calendar: section.calendar, now: section.now,
                    isFocused: section.isGridFocused, isLive: section.isLive,
                    scrollRequest: section.scrollRequest, popovers: section.popovers,
                    openDay: { [weak section] in section?.openDay($0) },
                    goToToday: { [weak section] in section?.today() },
                    openPeriodPicker: { [weak section] in section?.activatePeriodTitle?() },
                    viewKey: { [weak section] in section?.handleViewKey($0, command: $1) == true },
                    zoom: { [weak section] in section?.zoom($0) }
                )
                // Rebuild the strip's mapping when its display calendar or number of weekdays changes.
                .id(model.period.view == .week && section.settings.weekdaysOnly)
                .id(section.calendar)
                if model.period.view == .day {
                    Rectangle().fill(HaloTokens.Color.rule.color).frame(width: 1)
                    CalendarDayLedgerView(
                        model: model, settings: section.settings, calendar: section.calendar, router: section.router,
                        currentTime: { section.now }, popovers: section.popovers
                    )
                    .frame(width: 280)
                }
            }
        case .month:
            CalendarMonthView(section: section).modifier(CalendarViewKeys(section: section))
                .onAppear { [weak section] in
                    // Weak here too: Xcode 27 rejects a weak capture below a closure that holds the section strongly.
                    section?.popovers.neighbor = { [weak section] object, direction in
                        guard case .event(let key) = object else { return nil }
                        return section?.monthNeighbor(of: key, direction)
                    }
                }
        case .year:
            CalendarYearView(section: section).modifier(CalendarViewKeys(section: section))
        }
    }
}

/// A column's ground: an empty scroll view that fills the column, so ground runs under the sidebar and the toolbar
/// in every view (fix-main-window-chrome D3). Day's grid and ledger share the column and Month's weeks are laid out to
/// fit it, so neither has a scroll view of its own that reaches the window's top. The graph pages start below the
/// toolbar in a native host of their own.
struct ColumnGround: View {
    var body: some View {
        ScrollView(.vertical) { Color.clear.frame(height: 0) }
            .scrollDisabled(true)
            .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct CalendarSearchScope: Equatable {
    let interval: DateInterval
    let calendar: Calendar
    let access: CalendarAccessState
    let visible: Bool
    let hidden: Set<HiddenCalendar>
    let kinds: Set<CalendarHaloKind>
    let generation: Int
    let epoch: Int
}

struct CalendarSearchRow: Identifiable {
    let id: CalendarObjectKey
    let start: Date
    let title: String
    var isAllDay = false
    var calendarName: String?
    var color: CalendarColor?
}

struct CalendarSearchGroup: Identifiable {
    let day: Date
    let rows: [CalendarSearchRow]
    var id: Date { day }
}

struct CalendarSearchSnapshot {
    let scope: CalendarSearchScope
    private let rows: [CalendarSearchRow]

    init(scope: CalendarSearchScope, fetch: CalendarFetch?, halo: [CalendarHaloItem]) {
        self.scope = scope
        let names = Dictionary(uniqueKeysWithValues: (fetch?.calendars ?? []).map { ($0.id, $0.title) })
        let events = (fetch?.occurrences ?? [])
            .map { CalendarWeekGrid.project($0, to: scope.calendar.timeZone) }
            .filter { scope.interval.start <= $0.start && $0.start < scope.interval.end }
            .map {
                CalendarSearchRow(
                    id: .event($0.key), start: $0.start, title: $0.title.isEmpty ? "New Event" : $0.title,
                    isAllDay: $0.isAllDay, calendarName: names[$0.calendarID], color: $0.color)
            }
        let items = halo.filter { scope.interval.start <= $0.start && $0.start < scope.interval.end }.map {
            CalendarSearchRow(id: .halo($0.kind, $0.id), start: $0.start, title: $0.title)
        }
        var seen = Set<CalendarObjectKey>()
        rows = (events + items).sorted { ($0.start, $0.title) < ($1.start, $1.title) }
            .filter { seen.insert($0.id).inserted }
    }

    func rows(matching query: String) -> [CalendarSearchRow] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        return rows.filter {
            $0.title.localizedStandardContains(text) || $0.calendarName?.localizedStandardContains(text) == true
        }
    }
}

private struct CalendarSearchResultsView: View {
    @Bindable var section: CalendarSection
    let query: String
    let open: (CalendarObjectKey?) -> Bool
    let clear: () -> Void

    var body: some View {
        let groups = section.searchGroups(query: query)
        List(selection: $section.selectedSearchResult) {
            if let groups, groups.isEmpty { Text("No matching calendar items.") }
            ForEach(groups ?? []) { group in
                dayGroup(group, calendar: section.calendar)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(HaloTokens.Color.ground.color)
        .onKeyPress(.return) { open(nil) ? .handled : .ignored }
        .onExitCommand(perform: clear)
        .onChange(of: query) { section.selectedSearchResult = nil }
    }

    private func dayGroup(_ group: CalendarSearchGroup, calendar: Calendar) -> some View {
        var style = Date.FormatStyle.dateTime.weekday(.wide).month(.wide).day().year()
        style.timeZone = calendar.timeZone
        return Section {
            ForEach(group.rows) { row in result(row, calendar: calendar).tag(row.id) }
        } header: {
            Text(group.day.formatted(style))
        }
    }

    private func result(_ row: CalendarSearchRow, calendar: Calendar) -> some View {
        let activate: @MainActor () -> Void = { _ = open(row.id) }
        return HStack(spacing: HaloTokens.Spacing.sm) {
            if let color = row.color {
                CalendarSwatchDot(swatch: CalendarBlockContent.swatch(color))
            } else if case .halo(let kind, _) = row.id {
                Image(systemName: kind == .dictation ? "waveform" : "mic")
                    .accessibilityHidden(true)
            }
            Text(row.isAllDay ? "All day" : CalendarTimeText.time(row.start, calendar: calendar))
                .haloTextStyle(HaloTokens.Typography.monoMeta)
                .foregroundStyle(HaloTokens.Color.ink2.color)
            Text(row.title)
                .haloTextStyle(HaloTokens.Typography.callout)
            Spacer()
            if let name = row.calendarName {
                Text(name).foregroundStyle(HaloTokens.Color.ink2.color)
            }
        }
        .nativeTableRowAction(activate)
        .accessibilityElement(children: .combine)
        .accessibilityActions {
            Button("Open", action: activate)
        }
    }
}

struct CalendarBannerButton: NSViewRepresentable {
    let title: String
    var enabled = true
    var help: String? = nil
    var keyEquivalent = ""
    let action: () -> Void

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: title, target: context.coordinator, action: #selector(Coordinator.press))
        button.controlSize = .small
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.action = action
        button.title = title
        button.isEnabled = enabled
        button.toolTip = help
        button.keyEquivalent = keyEquivalent
    }

    func makeCoordinator() -> Coordinator { Coordinator(action: action) }

    final class Coordinator: NSObject {
        var action: () -> Void
        init(action: @escaping () -> Void) { self.action = action }

        @objc func press() { action() }
    }
}

struct CalendarDayLedgerView: View {
    let model: CalendarModel
    let settings: CalendarSettings
    let calendar: Calendar
    var router: (any CalendarLinkRouter)? = nil
    var currentTime: () -> Date = { .now }
    var popovers: CalendarPopoverCoordinator? = nil

    private var returnToGrid: (() -> Void)? { popovers.map { $0.returnFocusToDayGrid } }
    private var announce: @MainActor (String, NSAccessibilityPriorityLevel) -> Void {
        popovers?.announce ?? CalendarPopoverCoordinator.post
    }

    var body: some View {
        Group {
            if model.dayLedgerLostAccess {
                CalendarEventPopoverView(
                    model: model, source: .ledgerAccessLost, calendar: calendar, router: router, announce: announce,
                    onEscape: returnToGrid
                ) {
                    model.selection = nil
                }
            } else if let event = model.dayLedgerEvent ?? model.deletedDayLedgerEvent {
                CalendarEventPopoverView(
                    model: model, source: .ledger(event), calendar: calendar, router: router,
                    currentTime: currentTime, announce: announce, showsEventZone: settings.timeZoneSupport,
                    onEscape: returnToGrid
                ) {
                    model.selection = nil
                }
            } else {
                agenda
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            if let popovers { CalendarDayLedgerFocusView(popovers: popovers) }
        }
        .background(HaloTokens.Color.ground.color)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Day ledger")
    }

    private var agenda: some View {
        let interval = model.period.interval
        let events = model.occurrences.values
            .filter { settings.showDeclined || $0.ownStatus != .declined }
            .map { CalendarWeekGrid.project($0, to: calendar.timeZone) }
            .filter { CalendarOccurrenceCache.overlaps($0, interval) }
            .sorted { ($0.start, $0.end, $0.title) < ($1.start, $1.end, $1.title) }
        let items = haloItems
        return ScrollView {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                Text("Agenda").accessibilityAddTraits(.isHeader)
                if events.isEmpty && items.isEmpty { Text("Nothing on the agenda.") }
                ForEach(events, id: \.key) { event in
                    Button {
                        model.selection = .event(event.key)
                    } label: {
                        VStack(alignment: .leading) {
                            Text(event.title.isEmpty ? "New Event" : event.title)
                            Text(event.isAllDay ? "All day" : CalendarTimeText.time(event.start, calendar: calendar))
                                .foregroundStyle(HaloTokens.Color.ink2.color)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .modifier(CalendarRowHover(reduceMotion: model.reduceMotion))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                ForEach(items) { item in
                    Label(item.title, systemImage: symbol(for: item.kind))
                }
            }
            .haloTextStyle(HaloTokens.Typography.callout)
            .foregroundStyle(HaloTokens.Color.ink.color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(HaloTokens.Spacing.lg)
        }
    }

    var haloItems: [CalendarHaloItem] {
        let interval = model.period.interval
        return model.haloItems.filter {
            settings.haloKinds.contains($0.kind) && $0.start < interval.end
                && ($0.start >= interval.start || $0.end > interval.start)
        }.sorted { $0.start < $1.start }
    }

    private func symbol(for kind: CalendarHaloKind) -> String {
        switch kind {
        case .meeting: "person.2"
        case .recording: "record.circle"
        case .dictation: "waveform"
        }
    }
}

struct CalendarRowHover: ViewModifier {
    let reduceMotion: Bool
    var isSelected = false
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: HaloTokens.Radius.sm)
                    .fill(HaloTokens.Color.sunken.color)
                    .opacity(hovered && !isSelected ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .onHover { inside in
                let duration = inside ? HaloTokens.Motion.reduceMotionFade : HaloTokens.Motion.detent
                withAnimation(reduceMotion ? nil : .easeOut(duration: duration)) { hovered = inside }
            }
    }
}

private struct CalendarDayLedgerFocusView: NSViewRepresentable {
    let popovers: CalendarPopoverCoordinator

    func makeNSView(context: Context) -> FocusView {
        let view = FocusView()
        view.popovers = popovers
        popovers.dayLedgerRoot = view
        return view
    }

    func updateNSView(_ view: FocusView, context: Context) {}

    final class FocusView: NSView {
        weak var popovers: CalendarPopoverCoordinator?

        override var acceptsFirstResponder: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func keyDown(with event: NSEvent) {
            if event.keyCode == 53 { popovers?.returnFocusToDayGrid() } else { super.keyDown(with: event) }
        }
    }
}

/// D, W, M, Y and T for Month and Year, whose focus is SwiftUI's (Day and Week take them in the strip, D20).
private struct CalendarViewKeys: ViewModifier {
    let section: CalendarSection

    func body(content: Content) -> some View {
        content.onKeyPress(characters: CharacterSet(charactersIn: "dwmytDWMYT"), phases: .down) { press in
            guard press.modifiers.isDisjoint(with: [.option, .control, .shift]) else { return .ignored }
            let command = press.modifiers.contains(.command)
            return section.handleViewKey(press.characters, command: command) ? .handled : .ignored
        }
    }
}
