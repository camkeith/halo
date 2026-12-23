import Foundation
import HaloCore
import Observation

/// What the editor is editing (add-calendar-editing D5): a new event, or one occurrence already in the calendar.
nonisolated enum CalendarEditorTarget: Hashable, Sendable {
    case new
    case existing(CalendarOccurrence)
}

/// The event editor's fields and rules (add-calendar-editing D4, D5, D14, D15, D19), apart from the views so they can
/// be tested. Every date is as the grid shows it, in the display zone; `CalendarWriter` turns it into stored dates.
/// The section holds this model, so what the person typed survives the sheet going away.
@MainActor @Observable final class CalendarEventEditorModel {
    /// Offsets from the start that a new alert can have, nearest first (D15).
    static let timedAlerts: [TimeInterval] = [0, -300, -600, -900, -1800, -3600, -7200, -86_400, -172_800, -604_800]
    /// 1 day, 2 days and 1 week before at 9 AM: offsets from the all-day event's midnight.
    static let allDayAlerts: [TimeInterval] = [-54_000, -140_400, -572_400]

    var target: CalendarEditorTarget
    /// The event as it was read, which Save compares the draft with.
    private(set) var base: CalendarEventDraft
    var draft: CalendarEventDraft {
        didSet {
            guard draft != oldValue else { return }
            refusal = nil
            onChange?()
        }
    }
    /// The URL as typed. Text that is not a link stays here and leaves the draft's link alone.
    var urlText: String {
        didSet {
            guard urlText != oldValue else { return }
            urlIsValid = Self.url(from: urlText) != .invalid
            switch Self.url(from: urlText) {
            case .empty: draft.url = nil
            case .valid(let url): draft.url = url
            case .invalid: break
            }
        }
    }
    private(set) var urlIsValid = true
    /// The calendars the event may be saved to.
    var calendars: [CalendarInfo]
    var hiddenCalendarIDs: Set<String>
    /// The notes and alerts of an existing event are still being read; Save waits for them.
    var isLoadingDetail = false
    /// The event changed in another app since it was read: the newer version, until one side is picked (D14).
    private(set) var conflict: CalendarEventDraft?
    /// The event was deleted in another app: only Close is left.
    var isGone = false
    /// A save or delete is under way, so a second press does nothing.
    var isSaving = false { didSet { if isSaving { refusal = nil } } }
    /// Why the last Save did not go through, until the next one or the next change.
    var refusal: String?
    /// The draft or the target changed; the section redraws the block.
    @ObservationIgnored var onChange: (() -> Void)?

    let calendar: Calendar
    private let now: @Sendable () -> Date

    init(
        target: CalendarEditorTarget, draft: CalendarEventDraft, calendars: [CalendarInfo],
        hiddenCalendarIDs: Set<String> = [], calendar: Calendar, now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.target = target
        base = draft
        self.draft = draft
        urlText = draft.url?.absoluteString ?? ""
        self.calendars = calendars
        self.hiddenCalendarIDs = hiddenCalendarIDs
        self.calendar = calendar
        self.now = now
    }

    var isNew: Bool { target == .new }

    var heading: String { isNew ? "New Event" : "Edit Event" }

    var isDirty: Bool { !CalendarEventChange(from: base, to: result).isEmpty }

    /// The draft as it is saved: an emptied field and a missing one are the same.
    var result: CalendarEventDraft {
        var value = draft
        value.location = CalendarEventDraft.text(draft.location)
        value.notes = CalendarEventDraft.text(draft.notes)
        return value
    }

    /// The notes and alerts arrived for the existing event. Fields the person already changed keep their values.
    func loaded(notes: String?, alerts: [CalendarAlert]) {
        let text = CalendarEventDraft.text(notes)
        if draft.notes == base.notes { draft.notes = text }
        if draft.alerts == base.alerts { draft.alerts = alerts }
        base.notes = text
        base.alerts = alerts
        isLoadingDetail = false
    }

    // MARK: Saving

    var problemText: String? {
        if draft.validate() == .endsBeforeStart { return "The event ends before it starts." }
        if !urlIsValid { return "That link doesn't look right." }
        if draft.recurrence != base.recurrence, case .onDate(let end) = repeatEnd, end < draft.start {
            return "The repeat ends before the event starts."
        }
        return nil
    }

    var canSave: Bool {
        !isGone && !isSaving && !isLoadingDetail && conflict == nil && problemText == nil && selectedCalendar != nil
    }

    var selectedCalendar: CalendarInfo? { calendars.first { $0.id == draft.calendarID } }

    /// Where the event goes, named before the person saves (D4).
    var footer: String {
        guard let info = selectedCalendar else { return "" }
        return info.accountType == .local
            ? "Saves on this Mac · \(info.title)" : "Saves to \(info.accountTitle) · \(info.title)"
    }

    func title(of info: CalendarInfo) -> String {
        hiddenCalendarIDs.contains(info.id) ? "\(info.title) (hidden)" : info.title
    }

    /// The writable calendars by account, accounts and calendars in name order.
    var accounts: [Account] {
        Dictionary(grouping: calendars, by: \.accountTitle).sorted { $0.key < $1.key }.map {
            Account(title: $0.key, calendars: $0.value.sorted { ($0.title, $0.id) < ($1.title, $1.id) })
        }
    }

    struct Account {
        let title: String
        let calendars: [CalendarInfo]
    }

    // MARK: Conflicts

    func conflicted(with newer: CalendarEventDraft) {
        conflict = newer
    }

    /// Use Newer Version: the fields show what the calendar holds now.
    func useNewer(_ newer: CalendarEventDraft, occurrence: CalendarOccurrence) {
        target = .existing(occurrence)
        base = newer
        conflict = nil
        urlText = newer.url?.absoluteString ?? ""
        urlIsValid = true
        draft = newer
    }

    /// Keep Mine: the fields the person changed go over the newer version, which is the new base.
    func keepMine(over newer: CalendarEventDraft, occurrence: CalendarOccurrence) {
        let mine = CalendarEventChange(from: base, to: result)
        target = .existing(occurrence)
        base = newer
        conflict = nil
        draft = newer.applying(mine)
        if urlIsValid { urlText = draft.url?.absoluteString ?? "" }
    }

    // MARK: Times

    /// Moving the start keeps the length.
    func setStart(_ date: Date) {
        var next = draft
        if draft.isAllDay {
            let day = calendar.startOfDay(for: date)
            next.start = day
            next.end = calendar.date(byAdding: .day, value: dayCount, to: day) ?? day
        } else {
            next.start = date
            next.end = date.addingTimeInterval(draft.end.timeIntervalSince(draft.start))
        }
        draft = next
    }

    func setEnd(_ date: Date) {
        draft.end = date
    }

    /// The last day an all-day event covers, which the Ends field shows; the stored end is the midnight after it.
    var lastDay: Date {
        get { calendar.date(byAdding: .day, value: -1, to: draft.end) ?? draft.start }
        set {
            let day = calendar.startOfDay(for: newValue)
            draft.end = calendar.date(byAdding: .day, value: 1, to: day) ?? day
        }
    }

    private var dayCount: Int {
        max(1, calendar.dateComponents([.day], from: draft.start, to: draft.end).day ?? 1)
    }

    /// Timed to all-day keeps the day; all-day to timed makes an hour at 9 AM. Alerts of the other kind go, and the
    /// change shows before Save.
    func setAllDay(_ allDay: Bool) {
        guard allDay != draft.isAllDay else { return }
        var next = draft
        if allDay {
            let span = CalendarTimeRules.allDaySpan(start: draft.start, end: draft.end, in: calendar)
            next.start = span.firstDay
            next.end =
                CalendarTimeRules.addingDays(span.dayCount, to: span.firstDay, in: calendar) ?? span.firstDay
            next.timeZone = nil
        } else {
            let start = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: draft.start) ?? draft.start
            next.start = start
            next.end = start.addingTimeInterval(Double(CalendarWriteTimes.defaultMinutes) * 60)
            next.timeZone = calendar.timeZone
        }
        next.isAllDay = allDay
        let offered = allDay ? Self.allDayAlerts : Self.timedAlerts
        next.alerts = draft.alerts.filter { alert in
            guard case .relative(let offset) = alert else { return true }
            return offered.contains(offset)
        }
        draft = next
    }

    // MARK: Alerts

    var alertOffsets: [TimeInterval] { draft.isAllDay ? Self.allDayAlerts : Self.timedAlerts }

    func addAlert() {
        let taken = Set(draft.alerts)
        let preferred = draft.isAllDay ? Self.allDayAlerts : [-900] + Self.timedAlerts
        guard let offset = preferred.first(where: { !taken.contains(.relative($0)) }) else { return }
        draft.alerts.append(.relative(offset))
    }

    func setAlert(_ offset: TimeInterval, at index: Int) {
        guard draft.alerts.indices.contains(index) else { return }
        draft.alerts[index] = .relative(offset)
    }

    func removeAlert(at index: Int) {
        guard draft.alerts.indices.contains(index) else { return }
        draft.alerts.remove(at: index)
    }

    static func alertTitle(_ offset: TimeInterval) -> String {
        switch offset {
        case 0: return "At time of event"
        case -54_000: return "1 day before at 9 AM"
        case -140_400: return "2 days before at 9 AM"
        case -572_400: return "1 week before at 9 AM"
        default: break
        }
        let seconds = Int(abs(offset))
        let (count, unit) =
            seconds % 604_800 == 0
            ? (seconds / 604_800, "week")
            : seconds % 86_400 == 0
                ? (seconds / 86_400, "day")
                : seconds % 3600 == 0 ? (seconds / 3600, "hour") : (seconds / 60, "minute")
        return "\(count) \(unit)\(count == 1 ? "" : "s") \(offset < 0 ? "before" : "after")"
    }

    // MARK: Show as

    /// Busy and Free, plus what the calendar supports; empty when it supports none, which hides the row.
    var availabilities: [CalendarAvailability] {
        let supported = selectedCalendar?.supportedAvailabilities ?? []
        return [.busy, .free, .tentative, .unavailable].filter { supported.contains($0) }
    }

    // MARK: Repeat

    var repeatChoice: CalendarRepeatChoice { CalendarRepeatChoice(draft.recurrence) }
    var repeatEnd: CalendarRepeatEnd { CalendarRepeatEnd(of: draft.recurrence) }

    /// The menu lists Custom only for an event that already has such a rule.
    var repeatChoices: [CalendarRepeatChoice] {
        CalendarRepeatChoice.offered + (CalendarRepeatChoice(base.recurrence) == .custom ? [.custom] : [])
    }

    func setRepeat(_ choice: CalendarRepeatChoice) {
        setRecurrence(choice, end: repeatEnd)
    }

    func setRepeatEnd(_ end: CalendarRepeatEnd) {
        if case .onDate(let day) = end {
            setRecurrence(repeatChoice, end: .onDate(CalendarWriteTimes.lastMoment(of: day, in: calendar)))
        } else {
            setRecurrence(repeatChoice, end: end)
        }
    }

    private func setRecurrence(_ choice: CalendarRepeatChoice, end: CalendarRepeatEnd) {
        // The event's own rule is kept exactly when nothing about it was picked anew.
        if choice == CalendarRepeatChoice(base.recurrence), end == CalendarRepeatEnd(of: base.recurrence) {
            draft.recurrence = base.recurrence
        } else if choice != .custom {
            draft.recurrence = choice.recurrence(end: end)
        }
    }

    // MARK: Typed times

    /// What the title of a new event says about its time (D19). Nothing changes until the person accepts it.
    var suggestion: QuickEvent? {
        guard isNew else { return nil }
        return QuickEventParser.parse(draft.title, now: now(), resolver: DateResolver(calendar: calendar))
    }

    func acceptSuggestion() {
        guard let suggestion else { return }
        var next = draft
        next.title = suggestion.title
        next.isAllDay = suggestion.isAllDay
        next.start = suggestion.start
        next.end = suggestion.end
        next.timeZone = suggestion.isAllDay ? nil : calendar.timeZone
        if suggestion.isAllDay != draft.isAllDay { next.alerts = [] }
        draft = next
    }

    func suggestionText(_ event: QuickEvent) -> String {
        let style = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone)
        let day = event.start.formatted(style.weekday(.abbreviated).month(.abbreviated).day())
        guard !event.isAllDay else { return "\(day), all day" }
        let time = style.hour().minute()
        return "\(day), \(event.start.formatted(time)) to \(event.end.formatted(time))"
    }

    // MARK: Links

    private enum Link: Equatable {
        case empty, invalid
        case valid(URL)
    }

    private static func url(from text: String) -> Link {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        guard !trimmed.contains(where: \.isWhitespace), let url = URL(string: trimmed), url.scheme != nil else {
            return .invalid
        }
        return .valid(url)
    }
}
