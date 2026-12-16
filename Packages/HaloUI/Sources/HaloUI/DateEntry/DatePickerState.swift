import Foundation
import HaloCore

/// Everything the date picker popover shows and every change a key, click, drag or typed edit makes
/// (add-date-picker D1, D7, D9, D10). A pure value: the views and the presenter call its mutating functions, and
/// each one says whether the change closes the popover. Days are counted in the Gregorian calendar of D18, in the
/// value's own time zone; the Mac's calendar is kept to tell whether that zone differs.
public struct DatePickerState: Equatable, Sendable {
    public enum Mode: Equatable, Sendable {
        case date, dateAndTime, range
    }

    /// Whether a change closes the popover with the value applied.
    public enum Outcome: Equatable, Sendable {
        case stay, apply
    }

    /// The line under the typed line.
    public enum Preview: Equatable, Sendable {
        case none
        /// Typing has not resolved yet: the last readable preview stays, dimmed.
        case pending(lastResolved: String?)
        case resolved(String)
        case unreadable(String)
    }

    /// What Apply sets. `.date(nil)` is Remove Date.
    public enum Value: Equatable, Sendable {
        case date(Date?)
        case range(DateInterval)
    }

    public enum Chip: Hashable, Sendable {
        case day(DatePreset)
        case range(DateRangePreset)

        public var title: String {
            switch self {
            case .day(let preset): preset.title
            case .range(let preset): preset.title
            }
        }
    }

    // MARK: Copy (D9, D10, D14)

    public static let datePlaceholder = "Type a date, like next Fri 3pm"
    public static let rangePlaceholder = "Type a range, like last 2 weeks"
    public static let unreadableDate = "Halo can't read that as a date. Try “tomorrow 3pm” or “Dec 9”."
    public static let unreadableRange = "Halo can't read that as a range. Try “last 2 weeks” or “Dec 1 to 7”."
    public static let previousMonthLabel = "Previous Month"
    public static let nextMonthLabel = "Next Month"
    public static let previousMonthHelp = "Previous Month (Page Up)"
    public static let nextMonthHelp = "Next Month (Page Down)"
    public static let laterLabel = "Later by 5 minutes"
    public static let earlierLabel = "Earlier by 5 minutes"
    public static let laterHelp = "Later by 5 minutes (Up Arrow)"
    public static let earlierHelp = "Earlier by 5 minutes (Down Arrow)"
    public static let stepHint = "Hold Shift for an hour."
    public static let removeDateTitle = "Remove Date"
    /// Typing pauses this long before an unreadable message shows or anything is announced.
    public static let settleDelay: Duration = .milliseconds(500)

    // MARK: Stored values

    public let mode: Mode
    /// The pending single value (`.date`: the start of a day; `.dateAndTime`: a day and a time).
    public private(set) var value: Date?
    /// The pending range (`.range`): exclusive end. New selections are day-aligned; opening bounds are kept.
    public private(set) var range: DateInterval?
    /// What the field held when the popover opened.
    public let initialValue: Date?
    public let initialRange: DateInterval?
    /// The user picked a day or chip in this popover.
    public private(set) var dayChosen = false
    /// Remove Date was chosen.
    public private(set) var isRemoved = false
    public private(set) var displayedMonth: CalendarGrid
    public var focusedDay: Date
    #if DEBUG
        /// Draw the fixture's grid focus ring without taking native focus from the typed line.
        @_spi(DatePickerSnapshots) public var showsFixtureGridFocus = false
        /// Preserve the seeded hover state while capturing a snapshot.
        @_spi(DatePickerSnapshots) public var locksFixtureHover = false
    #endif
    public private(set) var typedText = ""
    private enum TypedInput {
        case blank, phrase, oversized

        init(_ text: String) {
            guard DateResolver.isWithinPhraseByteLimit(text) else {
                self = .oversized
                return
            }
            self = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .blank : .phrase
        }
    }
    private var typedInput: TypedInput = .blank
    private var typedPreview = Preview.none
    private var lastReadablePreview: String?
    public var preview: Preview {
        guard mode == .dateAndTime, case .resolved = typedPreview else { return typedPreview }
        // The time row can change the candidate without changing whether the date phrase is readable.
        return pendingTimeValue.map { .resolved(datePreviewText($0)) } ?? .none
    }
    /// When the typed line last changed.
    public private(set) var lastEdit: ContinuousClock.Instant?
    /// The edit whose settled preview or message was last announced.
    public private(set) var announcedEdit: ContinuousClock.Instant?
    /// The time field's text; the view binds to it and `commitTimeText()` reads it.
    public var timeText = "" {
        didSet {
            if timeText != oldValue {
                diagnosedTimeText = nil
                timeErrorUnannounced = false
            }
        }
    }
    // Compare edits against the text put in the editor, not against a date that may just have changed.
    private var formattedTimeText = ""
    public private(set) var timeError: String?
    /// The range's anchor (the first click, the press of a drag, the start of a keyboard extension).
    public private(set) var anchor: Date?
    /// A click set the anchor; the next click ends the range.
    public private(set) var awaitingEnd = false
    public private(set) var dragging = false
    public var preference: DateResolver.Preference
    public let isOptional: Bool
    public private(set) var marks: Set<Date> = []
    public private(set) var now: Date
    /// The Mac's calendar, Gregorian (D18).
    public private(set) var calendar: Calendar
    /// The value's time zone, or the current Mac zone when none was specified.
    public var timeZone: TimeZone { valueTimeZone ?? calendar.timeZone }
    private let valueTimeZone: TimeZone?
    public var increaseContrast = false
    public var reduceMotion = false
    /// Pointer state, settable so fixtures can show it.
    public var hoveredDay: Date?
    public var hoveredChip: Chip?

    mutating func hover(day: Date?) {
        #if DEBUG
            guard !locksFixtureHover else { return }
        #endif
        hoveredDay = day
    }

    mutating func hover(chip: Chip, inside: Bool) {
        #if DEBUG
            guard !locksFixtureHover else { return }
        #endif
        if inside {
            hoveredChip = chip
        } else if hoveredChip == chip {
            hoveredChip = nil
        }
    }

    /// The value or range the typed line resolved from (the value before typing began).
    private var timeErrorUnannounced = false
    private var diagnosedTimeText: String?
    private var submittedUnreadableEdit = false
    private var typingBase: Date?
    private var typingBaseRange: DateInterval?
    private var typingBaseFocus: Date?

    // MARK: Opening

    /// A `.date` or `.dateAndTime` picker on `value` (nil for an empty optional field, which starts on today, and
    /// in `.dateAndTime` at `now` rounded down to 5 minutes).
    public init(
        mode: Mode, value: Date?, timeZone: TimeZone? = nil, isOptional: Bool = false,
        preference: DateResolver.Preference = .upcoming, now: Date, calendar: Calendar
    ) {
        precondition(mode != .range, "a range picker opens with init(range:)")
        let mac = Calendar.gregorian(matching: calendar)
        var local = mac
        local.timeZone = timeZone ?? mac.timeZone
        let start: Date
        if let value {
            start = mode == .date ? local.startOfDay(for: value) : value
        } else {
            start = mode == .date ? local.startOfDay(for: now) : DateDefaults.roundedDown(now, calendar: local)
        }
        self.mode = mode
        self.value = start
        self.range = nil
        self.initialValue = value
        self.initialRange = nil
        self.isOptional = isOptional
        self.preference = preference
        self.now = now
        self.calendar = mac
        self.valueTimeZone = timeZone
        self.displayedMonth = CalendarGrid.month(containing: start, calendar: local)
        self.focusedDay = local.startOfDay(for: start)
        self.timeText = DateEntryFormat.timeText(start, timeZone: local.timeZone, calendar: mac)
        self.formattedTimeText = self.timeText
    }

    /// A `.range` picker on `range`, or on the opening default (the last 7 days, `DateDefaults.rangeOpening`).
    public init(
        range: DateInterval?, preference: DateResolver.Preference = .recent, now: Date, calendar: Calendar
    ) {
        let mac = Calendar.gregorian(matching: calendar)
        let opening = DateDefaults.rangeOpening(current: range, now: now, calendar: mac)
        let lastDay = opening.map { mac.lastCivilDay(of: $0) } ?? mac.startOfDay(for: now)
        self.mode = .range
        self.value = nil
        self.range = opening
        self.initialValue = nil
        self.initialRange = range
        self.isOptional = false
        self.preference = preference
        self.now = now
        self.calendar = mac
        self.valueTimeZone = nil
        self.displayedMonth = CalendarGrid.month(containing: lastDay, calendar: mac)
        self.focusedDay = lastDay
    }

    // MARK: Derived

    /// The calendar days are counted in: the Mac's, in the value's time zone.
    public var localCalendar: Calendar {
        var local = calendar
        local.timeZone = timeZone
        return local
    }

    public var today: Date { localCalendar.startOfDay(for: now) }

    /// What Apply would set, or nil while Apply is off: unreadable non-empty typed text (settled or not), an
    /// unreadable time, or no range yet. Uses the selection shown in the preview and grid.
    public var applyValue: Value? {
        if isRemoved { return .date(nil) }
        if hasUnresolvedText { return nil }
        switch mode {
        case .range: return range.map(Value.range)
        case .date: return value.map { Value.date($0) }
        case .dateAndTime: return pendingTimeValue.map { Value.date($0) }
        }
    }

    /// Apply's drawn state: off only once an unreadable message shows, a time is unreadable, or there is no
    /// range. While typing is pending it keeps the look it had.
    public var isApplyEnabled: Bool {
        if case .unreadable = preview { return false }
        if timeError != nil && pendingTimeValue == nil { return false }
        return mode != .range || range != nil
    }

    /// Remove Date shows for an optional field that had a value.
    public var showsRemoveDate: Bool { isOptional && initialValue != nil && mode != .range }

    public var showsTimeRow: Bool { mode == .dateAndTime }

    /// The typed line holds more than spaces or exceeds the phrase byte limit.
    public var hasTypedText: Bool { typedInput != .blank }

    private var hasUnresolvedText: Bool {
        if case .resolved = typedPreview { return false }
        return hasTypedText
    }

    var typedAccessibilityLabel: String { mode == .range ? "Type a range" : "Type a date" }

    public var typedPlaceholder: String { mode == .range ? Self.rangePlaceholder : Self.datePlaceholder }

    public var unreadableMessage: String { mode == .range ? Self.unreadableRange : Self.unreadableDate }

    var rangeSelectionCue: String? {
        guard mode == .range, anchor == nil else { return nil }
        return "Click the start date, then the end date."
    }

    /// The range's line above the grid: "Dec 1 to 7 · 7 days".
    public var rangeLine: String? {
        guard mode == .range, let range else { return nil }
        return DateEntryFormat.rangeText(range, calendar: calendar, now: now)
    }

    public var chips: [Chip] {
        mode == .range ? DateRangePreset.allCases.map(Chip.range) : DatePreset.allCases.map(Chip.day)
    }

    /// A chip draws as selected when the pending day (or range) equals it.
    public func isSelected(_ chip: Chip) -> Bool {
        switch chip {
        case .day(let preset):
            guard let value else { return false }
            return localCalendar.startOfDay(for: value) == preset.day(now: now, calendar: localCalendar)
        case .range(let preset):
            guard let range else { return false }
            return range == preset.interval(now: now, calendar: calendar)
        }
    }

    /// The month grid's model (D1): this state's month, selection, marks, focus, hover and flags.
    public var gridModel: MonthGridModel {
        let selection: DateInterval? =
            switch mode {
            case .range: range
            case .date, .dateAndTime: value.flatMap { Self.dayRange($0, $0, localCalendar) }
            }
        return MonthGridModel(
            grid: displayedMonth, today: today, selection: selection, selectionEnds: true, marks: marks,
            focusedDay: focusedDay, hoveredDay: hoveredDay, increaseContrast: increaseContrast,
            reduceMotion: reduceMotion)
    }

    /// The shown grid's 42 days, for the caller's marks provider.
    public var marksInterval: DateInterval { gridModel.interval }

    // MARK: Accessibility (D14)

    /// Apply's VoiceOver label names what it applies: "Apply Fri, Dec 11, 3:00 PM".
    public var applyAccessibilityLabel: String {
        switch applyValue {
        case .date(let date?)?:
            "Apply "
                + DateEntryFormat.text(
                    date, hasTime: mode == .dateAndTime, timeZone: timeZone, calendar: calendar, now: now)
        case .range(let range)?:
            "Apply " + DateEntryFormat.rangeWords(range, calendar: calendar, now: now)
        case .date(nil)?, nil:
            "Apply"
        }
    }

    /// The text to announce: a new time error at once (it comes from Return, Tab or leaving the field, never per
    /// keystroke); otherwise, once typing has paused for 500 ms, the resolved preview or the unreadable message,
    /// once per edit. nil while typing continues, for an empty line, or when that edit was already announced.
    public func announcement(at time: ContinuousClock.Instant) -> String? {
        if timeErrorUnannounced, let timeError { return timeError }
        guard let lastEdit, lastEdit != announcedEdit, hasTypedText,
            submittedUnreadableEdit || Self.announcementDue(lastEdit: lastEdit, announced: announcedEdit, at: time)
        else { return nil }
        switch preview {
        case .resolved(let text): return text
        case .pending, .unreadable: return unreadableMessage
        case .none: return nil
        }
    }

    /// `announcement(at:)`, recorded so the same edit is not announced twice.
    public mutating func takeAnnouncement(at time: ContinuousClock.Instant) -> String? {
        guard let text = announcement(at: time) else { return nil }
        if timeErrorUnannounced, timeError != nil {
            timeErrorUnannounced = false
        } else {
            announcedEdit = lastEdit
        }
        return text
    }

    /// The debounce as a function of edit times: due once `settleDelay` has passed since the last edit and that
    /// edit has not been announced.
    public static func announcementDue(
        lastEdit: ContinuousClock.Instant?, announced: ContinuousClock.Instant?, at time: ContinuousClock.Instant
    ) -> Bool {
        guard let lastEdit, lastEdit != announced else { return false }
        return lastEdit.duration(to: time) >= settleDelay
    }

    // MARK: Typed line (D10)

    /// An edit of the typed line at `time`. A readable result previews at once and the grid follows it; text that
    /// does not resolve yet keeps the last preview, dimmed, until `settle(at:)`.
    public mutating func type(_ text: String, at time: ContinuousClock.Instant = .now) {
        if typedText.isEmpty {
            typingBase = value
            typingBaseRange = range
            typingBaseFocus = focusedDay
        }
        typedText = text
        typedInput = TypedInput(text)
        lastEdit = time
        submittedUnreadableEdit = false
        resolveTyped()
    }

    /// After a 500 ms pause, unreadable non-empty text shows its message and Apply turns off.
    public mutating func settle(at time: ContinuousClock.Instant) {
        guard case .pending = typedPreview, let lastEdit, lastEdit.duration(to: time) >= Self.settleDelay else {
            return
        }
        typedPreview = .unreadable(unreadableMessage)
    }

    #if DEBUG
        /// Keep a seeded preview pending until the next edit, independent of snapshot capture time.
        @_spi(DatePickerSnapshots) public mutating func holdFixturePreview() {
            lastEdit = nil
        }
    #endif

    /// Return or Apply: tries to commit an edited time, then applies when there is a value. An unreadable line
    /// shows its message at once and stays open.
    public mutating func pressReturn() -> Outcome {
        commitTimeText()
        if applyValue != nil { return .apply }
        if hasUnresolvedText {
            typedPreview = .unreadable(unreadableMessage)
            submittedUnreadableEdit = true
        }
        return .stay
    }

    // MARK: Grid (D7, D8)

    /// A click or Space on a day. `.date`: applies it. `.dateAndTime`: sets the day and keeps the time. `.range`:
    /// the first click sets the anchor and a one-day range; a second click, or an extending (Shift) click, ends it.
    @discardableResult
    public mutating func select(day: Date, extending: Bool = false) -> Outcome {
        let day = localCalendar.startOfDay(for: day)
        switch mode {
        case .date, .dateAndTime:
            clearTyped()
            focusedDay = day
            setDate(keepingTime(on: day), preservingTimeDraft: true, commitDraft: true)
            dayChosen = true
            show(day)
            return mode == .date ? .apply : .stay
        case .range:
            let start = extending || awaitingEnd ? anchor : nil
            guard let interval = Self.dayRange(start ?? day, day, localCalendar) else { return .stay }
            clearTyped()
            focusedDay = day
            range = interval
            anchor = start ?? day
            awaitingEnd = start == nil
            show(day)
            return .stay
        }
    }

    /// Arrows: a day left or right, a week up or down; the shown month follows the focused day.
    public mutating func move(_ move: CalendarGrid.Move) {
        focusedDay = displayedMonth.move(move, from: focusedDay).focus
        show(focusedDay)
    }

    /// Shift-arrows in range mode: move the focus and stretch the range from the anchor to it.
    public mutating func extend(_ move: CalendarGrid.Move) {
        guard mode == .range else { return self.move(move) }
        let from = anchor ?? range.map { localCalendar.startOfDay(for: $0.start) } ?? focusedDay
        let target = displayedMonth.move(move, from: focusedDay).focus
        guard let interval = Self.dayRange(from, target, localCalendar) else { return }
        clearTyped()
        anchor = from
        focusedDay = target
        show(target)
        range = interval
        awaitingEnd = false
    }

    /// Page Up and Page Down (and the month buttons): the next or previous month, the focused day keeping its
    /// number, clamped to the month. The range's anchor is kept.
    public mutating func page(by months: Int) {
        let local = localCalendar
        let target = displayedMonth.shifted(by: months)
        let day = local.component(.day, from: focusedDay)
        let length = local.range(of: .day, in: .month, for: target.interval.start)?.count ?? 28
        let shifted = local.date(byAdding: .day, value: min(day, length) - 1, to: target.interval.start)
        focusedDay = shifted.map { local.startOfDay(for: $0) } ?? target.interval.start
        displayedMonth = target
    }

    /// T: today, focused and selected.
    @discardableResult
    public mutating func goToToday() -> Outcome {
        awaitingEnd = false
        return select(day: today)
    }

    // MARK: Chips (D10)

    /// The exact range chip chosen at Apply, even if two presets currently have equal intervals.
    var appliedRangePreset: DateRangePreset?

    /// Capture the interval and the chip that chose it together, before AppKit closes the popover.
    var applySelection: ApplySelection? {
        applyValue.map { ApplySelection(value: $0, rangePreset: appliedRangePreset) }
    }

    struct ApplySelection {
        let value: Value
        let rangePreset: DateRangePreset?
    }

    /// `.date` and `.range`: apply at once. `.dateAndTime`: set the day, keep the time, show its month.
    @discardableResult
    public mutating func chooseChip(_ chip: Chip) -> Outcome {
        switch chip {
        case .day(let preset):
            guard mode != .range, let day = preset.day(now: now, calendar: localCalendar) else { return .stay }
            return select(day: day)
        case .range(let preset):
            guard mode == .range, let interval = preset.interval(now: now, calendar: calendar) else { return .stay }
            clearTyped()
            appliedRangePreset = preset
            range = interval
            anchor = interval.start
            awaitingEnd = false
            return .apply
        }
    }

    // MARK: Drag (range)

    public mutating func beginDrag(at day: Date) {
        guard mode == .range else { return }
        let day = localCalendar.startOfDay(for: day)
        guard let interval = Self.dayRange(day, day, localCalendar) else { return }
        clearTyped()
        anchor = day
        focusedDay = day
        range = interval
        dragging = true
    }

    public mutating func drag(to day: Date) {
        guard dragging, let anchor, let interval = Self.dayRange(anchor, day, localCalendar) else { return }
        focusedDay = localCalendar.startOfDay(for: day)
        range = interval
    }

    public mutating func endDrag() {
        // Keep the grid under the pointer until the range gesture finishes.
        if dragging { show(focusedDay) }
        dragging = false
        awaitingEnd = false
    }

    // MARK: Time (D9)

    /// Read the editor without mutating the selection. An untouched time keeps its exact instant, even in a
    /// repeated hour. Apply's label, submit, blur and stepping all use this same candidate.
    private var pendingTimeValue: Date? {
        guard let value else { return nil }
        if !hasTimeDraft { return value }
        return DateResolver(calendar: calendar).resolveTime(timeText).map { time($0, on: value) }
    }

    private var hasTimeDraft: Bool {
        mode == .dateAndTime && timeText != formattedTimeText
    }

    /// Up and Down: plus or minus 5 minutes, snapping to the 5-minute grid first (2:32 PM Up is 2:35 PM); a whole
    /// number of hours (Shift) moves by that many hours exactly. The day stays; the time wraps around midnight.
    public mutating func stepTime(by minutes: Int) {
        guard mode == .dateAndTime, !hasUnresolvedText, let day = value else { return }
        guard let current = pendingTimeValue else {
            markUnreadableTime()
            return
        }
        let parts = localCalendar.dateComponents([.hour, .minute], from: current)
        let total = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        var next: Int
        if minutes % 60 == 0 {
            next = total + minutes
        } else if minutes > 0 {
            next = (total / 5 + 1) * 5 + (minutes - 5)
        } else {
            next = (total % 5 == 0 ? total - 5 : total - total % 5) + (minutes + 5)
        }
        next = ((next % 1440) + 1440) % 1440
        setTime(time(TimeOfDay(hour: next / 60, minute: next % 60), on: day))
    }

    /// Return, Tab or leaving the time field: reads the typed time exactly ("3:07pm", "15:30", "noon", a bare hour
    /// by the hour-cycle rule), or shows "Type a time like 2:30 PM." and turns Apply off.
    public mutating func commitTimeText() {
        // Committing a time clears the typed date. A blur or submit must not erase an unreadable phrase.
        guard mode == .dateAndTime, value != nil, !hasUnresolvedText else { return }
        guard let next = pendingTimeValue else {
            markUnreadableTime()
            return
        }
        if timeError != nil || hasTimeDraft {
            setTime(next)
        }
    }

    private mutating func markUnreadableTime() {
        timeError = "Type a time like \(DateEntryFormat.timeExample(calendar: calendar))."
        if diagnosedTimeText != timeText {
            diagnosedTimeText = timeText
            timeErrorUnannounced = true
        }
    }

    // MARK: Remove Date

    /// Clears an optional field's value and closes like Apply.
    public mutating func removeDate() -> Outcome {
        guard showsRemoveDate else { return .stay }
        clearTyped()
        value = nil
        isRemoved = true
        return .apply
    }

    // MARK: Live updates (D6)

    /// A new `now`, calendar (time zone, first weekday, hour cycle) while open: today, the chips and the preview
    /// follow; the pending value and the shown month stay.
    public mutating func refresh(now: Date, calendar: Calendar) {
        let mac = Calendar.gregorian(matching: calendar)
        let previous = localCalendar
        let month = previous.dateComponents([.year, .month], from: displayedMonth.interval.start)
        // Reformat the committed time in a new locale, but leave an in-progress edit for Return or blur.
        if let value, timeError == nil, mac != self.calendar, !hasTimeDraft {
            timeText = DateEntryFormat.timeText(value, timeZone: valueTimeZone ?? mac.timeZone, calendar: mac)
            formattedTimeText = timeText
        }
        self.now = now
        self.calendar = mac
        let local = localCalendar
        if local.timeZone != previous.timeZone {
            // These are grid coordinates, not pending selection bounds. Keep their civil day in the new grid.
            func rebase(_ day: Date) -> Date {
                let components = previous.dateComponents([.year, .month, .day], from: day)
                return local.startOfDay(for: local.date(from: components) ?? day)
            }
            focusedDay = rebase(focusedDay)
            typingBaseFocus = typingBaseFocus.map(rebase)
            anchor = anchor.map(rebase)
            hoveredDay = nil
        }
        if let first = local.date(from: month) {
            displayedMonth = CalendarGrid.month(containing: first, calendar: local)
        }
        // Reword the selection against the new clock, but do not reinterpret a phrase until it is edited.
        if case .resolved = typedPreview, let text = selectionPreviewText() { typedPreview = .resolved(text) }
    }

    /// The days with items in the shown grid, from the caller's marks provider.
    public mutating func setMarks(_ marks: Set<Date>) {
        let local = localCalendar
        self.marks = Set(marks.map { local.startOfDay(for: $0) })
    }

    // MARK: Private

    private mutating func resolveTyped() {
        if !hasTypedText {
            // Erasing the line puts back the value and grid focus typing started from.
            typedPreview = .none
            lastReadablePreview = nil
            if mode == .range {
                range = typingBaseRange
            } else if let typingBase {
                setDate(typingBase, preservingTimeDraft: true)
            }
            if let typingBaseFocus {
                focusedDay = typingBaseFocus
                show(focusedDay)
            }
            return
        }
        if typedInput == .phrase, mode == .range, let typed = typedRange() {
            range = typed
            focusedDay = localCalendar.startOfDay(for: typed.start)
            show(focusedDay)
            typedPreview = .resolved(DateEntryFormat.rangeText(typed, calendar: calendar, now: now))
            return
        }
        if typedInput == .phrase, mode != .range, let (typed, hasTime) = typedValue() {
            setDate(typed, preservingTimeDraft: !hasTime)
            focusedDay = localCalendar.startOfDay(for: typed)
            show(focusedDay)
            typedPreview = .resolved(datePreviewText(typed))
            return
        }
        switch preview {
        case .resolved(let text): lastReadablePreview = text
        case .none: lastReadablePreview = nil
        case .pending, .unreadable: break
        }
        typedPreview = .pending(lastResolved: lastReadablePreview)
    }

    private func selectionPreviewText() -> String? {
        switch mode {
        case .range:
            range.map { DateEntryFormat.rangeText($0, calendar: calendar, now: now) }
        case .date, .dateAndTime:
            value.map(datePreviewText)
        }
    }

    private func datePreviewText(_ date: Date) -> String {
        DateEntryFormat.previewText(
            date, hasTime: mode == .dateAndTime, timeZone: timeZone, calendar: calendar, now: now)
    }

    /// The typed text read against the value it started from: a time with no day keeps the pending day unless the
    /// field was empty and no day was chosen (D10); a day with no time keeps the pending time.
    private func typedValue() -> (Date, hasTime: Bool)? {
        let local = localCalendar
        let base = typingBase ?? value
        let timeOnlyDay = mode == .dateAndTime && (initialValue != nil || dayChosen) ? base : nil
        let resolver = DateResolver(calendar: local)
        guard let result = resolver.resolve(typedText, now: now, preference: preference, timeOnlyDay: timeOnlyDay)
        else {
            return nil
        }
        if mode == .date { return (local.startOfDay(for: result.date), false) }
        if !result.hasTime { return (keepingTime(on: result.date, from: base), false) }
        return (result.date, true)
    }

    private func typedRange() -> DateInterval? {
        DateResolver(calendar: localCalendar).resolveRange(typedText, now: now, preference: preference)
    }

    private mutating func clearTyped() {
        appliedRangePreset = nil
        typedText = ""
        typedInput = .blank
        lastEdit = nil
        submittedUnreadableEdit = false
        typedPreview = .none
        lastReadablePreview = nil
        typingBase = nil
        typingBaseRange = nil
        typingBaseFocus = nil
    }

    private mutating func setTime(_ next: Date) {
        clearTyped()
        setDate(next, preservingTimeDraft: false)
    }

    /// Revalidate the time on the destination day. Keep raw time input while the typed day can still change;
    /// choosing a day on the grid or by chip settles a readable time and shows any gap adjustment immediately.
    private mutating func setDate(_ next: Date, preservingTimeDraft: Bool, commitDraft: Bool = false) {
        value = next
        guard mode == .dateAndTime else { return }
        if preservingTimeDraft, hasTimeDraft {
            guard let pending = pendingTimeValue else {
                markUnreadableTime()
                return
            }
            if commitDraft {
                value = pending
                formatTime(pending)
            }
        } else {
            formatTime(next)
        }
        timeError = nil
        timeErrorUnannounced = false
    }

    private mutating func formatTime(_ date: Date) {
        timeText = DateEntryFormat.timeText(date, timeZone: timeZone, calendar: calendar)
        formattedTimeText = timeText
    }

    /// `.dateAndTime`: the day at the pending value's wall-clock time (9:00 AM stays 9:00 AM across a daylight
    /// saving change); `.date` and `.range`: the start of the day.
    private func keepingTime(on day: Date, from base: Date? = nil) -> Date {
        let local = localCalendar
        let day = local.startOfDay(for: day)
        guard mode == .dateAndTime else { return day }
        let source = base ?? value ?? DateDefaults.roundedDown(now, calendar: local)
        let parts = local.dateComponents([.hour, .minute], from: source)
        return time(TimeOfDay(hour: parts.hour ?? 0, minute: parts.minute ?? 0), on: day)
    }

    /// A time on a day built from components: a time in the spring gap moves forward by the gap.
    private func time(_ time: TimeOfDay, on day: Date) -> Date {
        localCalendar.date(time, on: day) ?? day
    }

    /// Shows the month that holds `day` when it is not the shown one.
    private mutating func show(_ day: Date) {
        let interval = displayedMonth.interval
        guard !(interval.start <= day && day < interval.end) else { return }
        displayedMonth = CalendarGrid.month(containing: day, calendar: localCalendar)
    }

    /// The day-aligned range between two days in either order, exclusive end.
    private static func dayRange(_ first: Date, _ second: Date, _ calendar: Calendar) -> DateInterval? {
        let a = calendar.startOfDay(for: first)
        let b = calendar.startOfDay(for: second)
        let start = min(a, b)
        let last = max(a, b)
        guard let end = calendar.dateInterval(of: .day, for: last)?.end else { return nil }
        return DateInterval(start: start, end: end)
    }
}
