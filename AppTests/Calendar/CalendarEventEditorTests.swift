import AppKit
import HaloCore
import SwiftUI
import Testing

@testable import Halo

@MainActor struct CalendarEventEditorTests {
    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }

    private static func date(_ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2027, month: 3, day: day, hour: hour, minute: minute)) ?? .distantPast
    }

    private static func info(
        _ id: String, account: String = "iCloud", type: CalendarInfo.AccountType = .iCloud,
        availabilities: [CalendarAvailability] = []
    ) -> CalendarInfo {
        let color = CalendarRGBA(red: 0, green: 0, blue: 0)
        return CalendarInfo(
            id: id, title: id, sourceID: account, accountTitle: account, accountType: type,
            color: CalendarColor(light: color, dark: color), isWritable: true, kind: .standard,
            supportedAvailabilities: availabilities)
    }

    private func editor(
        _ draft: CalendarEventDraft? = nil, target: CalendarEditorTarget = .new,
        calendars: [CalendarInfo] = [CalendarEventEditorTests.info("Work")]
    ) -> CalendarEventEditorModel {
        let moment = Self.date(8, 8)
        return CalendarEventEditorModel(
            target: target,
            draft: draft
                ?? CalendarEventDraft(
                    calendarID: "Work", start: Self.date(9, 9), end: Self.date(9, 10),
                    timeZone: Self.calendar.timeZone),
            calendars: calendars, calendar: Self.calendar, now: { moment })
    }

    @Test func movingTheStartKeepsTheLength() {
        let model = editor()
        model.setStart(Self.date(10, 14, 30))
        #expect(model.draft.start == Self.date(10, 14, 30))
        #expect(model.draft.end == Self.date(10, 15, 30))
    }

    @Test func allDayKeepsTheDaysAcrossTheClockChangeAndDropsTimedAlerts() {
        // US clocks move on 14 March 2027.
        let model = editor(
            CalendarEventDraft(
                calendarID: "Work", start: Self.date(13, 23), end: Self.date(14, 1), timeZone: Self.calendar.timeZone,
                alerts: [.relative(-900), .unsupported]))
        model.setAllDay(true)
        #expect(model.draft.start == Self.date(13))
        #expect(model.draft.end == Self.date(15))
        #expect(model.lastDay == Self.date(14))
        #expect(model.draft.timeZone == nil)
        #expect(model.draft.alerts == [.unsupported])
        model.setAllDay(false)
        #expect(model.draft.start == Self.date(13, 9))
        #expect(model.draft.end == Self.date(13, 10))
        #expect(model.draft.timeZone == Self.calendar.timeZone)
    }

    @Test func theLastDayFieldStoresTheMidnightAfterIt() {
        let model = editor()
        model.setAllDay(true)
        model.lastDay = Self.date(11)
        #expect(model.draft.end == Self.date(12))
        model.setStart(Self.date(20))
        #expect(model.draft.end == Self.date(23))
    }

    @Test(arguments: [8, 7]) func anAllDayEndBeforeTheStartShowsWhatWasPickedAndStopsSave(day: Int) {
        let model = editor()
        model.setAllDay(true)
        model.lastDay = Self.date(day)
        #expect(model.lastDay == Self.date(day))
        #expect(model.problemText == "The event ends before it starts.")
        #expect(!model.canSave)
        model.lastDay = Self.date(9)
        #expect(model.problemText == nil)
        #expect(model.canSave)
    }

    /// EventKit takes the end as the moment after which nothing repeats, so it is the end of the picked day.
    @Test(arguments: [0, 9]) func aRepeatThatEndsOnADayHasItsEventOnThatDay(hour: Int) throws {
        let model = editor()
        model.setRepeat(.daily)
        // The date field hands over midnight; End Repeat's first choice keeps the time of day.
        model.setRepeatEnd(.onDate(Self.date(12, hour)))
        func end() throws -> Date {
            guard case .rule(let rule)? = model.result.recurrence, case .date(let end)? = rule.end else {
                throw CocoaError(.coderValueNotFound)
            }
            return end
        }
        #expect(try end() == Self.date(12, 23, 59).addingTimeInterval(59))
        // Another kind of repeat keeps the end.
        model.setRepeat(.weekly)
        #expect(try end() == Self.date(12, 23, 59).addingTimeInterval(59))
    }

    @Test func aRepeatCannotEndBeforeTheEventStarts() {
        let model = editor()
        model.setRepeat(.daily)
        model.setRepeatEnd(.onDate(Self.date(8)))
        #expect(model.problemText == "The repeat ends before the event starts.")
        #expect(!model.canSave)
        model.setRepeatEnd(.onDate(Self.date(9)))
        #expect(model.canSave)
    }

    @Test func theFooterNamesWhereTheEventGoes() {
        #expect(editor().footer == "Saves to iCloud · Work")
        #expect(
            editor(calendars: [Self.info("Work", account: "Google", type: .calDAV)]).footer
                == "Saves to Google · Work")
        #expect(
            editor(calendars: [Self.info("Work", account: "Local", type: .local)]).footer
                == "Saves on this Mac · Work")
    }

    @Test func aBadLinkKeepsTheTextAndStopsSave() {
        let model = editor()
        model.urlText = "https://example.com/a"
        #expect(model.draft.url == URL(string: "https://example.com/a"))
        #expect(model.canSave)
        model.urlText = "not a link"
        #expect(model.problemText == "That link doesn't look right.")
        #expect(model.draft.url == URL(string: "https://example.com/a"))
        #expect(!model.canSave)
        model.urlText = ""
        #expect(model.draft.url == nil)
        #expect(model.canSave)
    }

    @Test func saveWaitsForDatesDetailAndConflicts() {
        let model = editor()
        model.setEnd(Self.date(9, 8))
        #expect(!model.canSave)
        #expect(model.problemText == "The event ends before it starts.")
        model.setEnd(Self.date(9, 10))
        model.isLoadingDetail = true
        #expect(!model.canSave)
        model.isLoadingDetail = false
        model.isSaving = true
        #expect(!model.canSave)
        model.isSaving = false
        model.conflicted(with: model.draft)
        #expect(!model.canSave)
    }

    @Test func detailThatArrivesLateDoesNotOverwriteWhatWasTyped() {
        let model = editor()
        model.isLoadingDetail = true
        model.draft.notes = "mine"
        model.loaded(notes: "theirs", alerts: [.relative(-300)])
        #expect(model.draft.notes == "mine")
        #expect(model.draft.alerts == [.relative(-300)])
        #expect(!model.isLoadingDetail)
        // Only the notes differ from what the calendar holds.
        #expect(CalendarEventChange(from: model.base, to: model.result).changedFields == [.notes])
    }

    @Test func anEmptiedFieldIsNotAChange() {
        let model = editor()
        model.draft.location = ""
        model.draft.notes = ""
        #expect(!model.isDirty)
    }

    @Test func keepingMineLaysOnlyTheEditedFieldsOverTheNewerEvent() {
        let model = editor()
        model.draft.title = "Mine"
        var newer = model.base
        newer.title = "Theirs"
        newer.location = "Room 2"
        model.conflicted(with: newer)
        model.keepMine(over: newer, occurrence: Self.occurrence())
        #expect(model.draft.title == "Mine")
        #expect(model.draft.location == "Room 2")
        #expect(model.base == newer)
        #expect(model.conflict == nil)
    }

    @Test func usingTheNewerVersionReloadsTheFields() {
        let model = editor()
        model.draft.title = "Mine"
        var newer = model.base
        newer.title = "Theirs"
        newer.url = URL(string: "https://example.com")
        model.conflicted(with: newer)
        model.useNewer(newer, occurrence: Self.occurrence())
        #expect(model.draft.title == "Theirs")
        #expect(model.urlText == "https://example.com")
        #expect(!model.isDirty)
    }

    @Test func anAddedAlertStartsAtFifteenMinutesAndAllDayOnesAtNine() {
        let model = editor()
        model.addAlert()
        #expect(model.draft.alerts == [.relative(-900)])
        model.addAlert()
        #expect(model.draft.alerts == [.relative(-900), .relative(0)])
        model.removeAlert(at: 0)
        #expect(model.draft.alerts == [.relative(0)])
        model.setAllDay(true)
        model.addAlert()
        #expect(model.draft.alerts.last == .relative(-54_000))
        #expect(CalendarEventEditorModel.alertTitle(-54_000) == "1 day before at 9 AM")
        #expect(CalendarEventEditorModel.alertTitle(-3600) == "1 hour before")
        #expect(CalendarEventEditorModel.alertTitle(-172_800) == "2 days before")
        #expect(CalendarEventEditorModel.alertTitle(-300) == "5 minutes before")
    }

    @Test func showAsListsOnlyWhatTheCalendarSupports() {
        #expect(editor().availabilities.isEmpty)
        let model = editor(calendars: [Self.info("Work", availabilities: [.free, .busy])])
        #expect(model.availabilities == [.busy, .free])
    }

    @Test func aCustomRepeatIsKeptExactlyUntilAnotherIsPicked() {
        let rule = CalendarRecurrence.rule(RecurrenceRuleValue(.monthly, daysOfMonth: [15]))
        let model = editor(
            CalendarEventDraft(
                calendarID: "Work", start: Self.date(9, 9), end: Self.date(9, 10), recurrence: rule))
        #expect(model.repeatChoice == .custom)
        #expect(model.repeatChoices.contains(.custom))
        model.setRepeat(.daily)
        #expect(model.repeatChoice == .daily)
        model.setRepeat(.custom)
        #expect(model.draft.recurrence == rule)
        model.setRepeat(.never)
        #expect(model.draft.recurrence == nil)
        #expect(!editor().repeatChoices.contains(.custom))
    }

    @Test func aTypedTimeChangesNothingUntilItIsAccepted() throws {
        let model = editor()
        model.draft.title = "Lunch with Jon tomorrow at 12pm"
        let suggestion = try #require(model.suggestion)
        #expect(model.draft.start == Self.date(9, 9))
        #expect(model.draft.title == "Lunch with Jon tomorrow at 12pm")
        #expect(suggestion.start == Self.date(9, 12))
        model.acceptSuggestion()
        #expect(model.draft.title == "Lunch with Jon")
        #expect(model.draft.start == Self.date(9, 12))
        #expect(model.draft.end == Self.date(9, 13))
        #expect(model.suggestion == nil)
    }

    // MARK: Keys

    /// The editor in a window, with what its buttons and keys called.
    @MainActor private final class Mounted {
        let window: NSWindow
        var calls: [String] = []

        init(_ model: CalendarEventEditorModel) {
            window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 380, height: 720), styleMask: [.titled], backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(
                rootView: CalendarEventEditorView(
                    model: model, save: { [weak self] in self?.calls.append("save") },
                    cancel: { [weak self] in self?.calls.append("cancel") }, delete: nil, useNewer: {}, keepMine: {}))
            window.makeKeyAndOrderFront(nil)
            window.contentView?.layoutSubtreeIfNeeded()
        }

        /// The field whose placeholder is `placeholder`, first in the window.
        func field(_ placeholder: String) -> NSTextField? {
            func find(_ view: NSView) -> NSTextField? {
                if let field = view as? NSTextField, field.placeholderString == placeholder { return field }
                return view.subviews.lazy.compactMap(find).first
            }
            return window.contentView.flatMap(find)
        }

        func press(_ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags = []) throws {
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
            if !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
        }
    }

    @Test func returnInTheTitleAndCommandReturnSaveAndEscapeCancels() async throws {
        let mounted = Mounted(editor())
        defer { mounted.window.close() }
        try #require(await eventually { mounted.field("New Event") != nil })
        try #require(mounted.window.makeFirstResponder(mounted.field("New Event")))
        try mounted.press(36, "\r")
        try #require(await eventually { mounted.calls == ["save"] })
        try mounted.press(36, "\r", .command)
        try #require(await eventually { mounted.calls == ["save", "save"] })
        try mounted.press(53, "\u{1b}")
        #expect(await eventually { mounted.calls == ["save", "save", "cancel"] })
    }

    @Test func noKeySavesAnEventThatEndsBeforeItStarts() async throws {
        let model = editor()
        model.setEnd(Self.date(9, 8))
        let mounted = Mounted(model)
        defer { mounted.window.close() }
        try #require(await eventually { mounted.field("New Event") != nil })
        try #require(mounted.window.makeFirstResponder(mounted.field("New Event")))
        try mounted.press(36, "\r")
        try mounted.press(36, "\r", .command)
        try mounted.press(53, "\u{1b}")
        try #require(await eventually { !mounted.calls.isEmpty })
        #expect(mounted.calls == ["cancel"])
    }

    /// Return and Tab take the typed time. The next one saves or moves on.
    @Test(arguments: [(36, "\r"), (48, "\t")] as [(UInt16, String)])
    func aKeyAcceptsATypedTimeFirst(code: UInt16, text: String) async throws {
        let model = editor()
        model.draft.title = "Lunch with Jon tomorrow at noon"
        let mounted = Mounted(model)
        defer { mounted.window.close() }
        try #require(await eventually { mounted.field("New Event") != nil })
        let title = try #require(mounted.field("New Event"))
        try #require(mounted.window.makeFirstResponder(title))
        try mounted.press(code, text)
        try #require(await eventually { model.draft.title == "Lunch with Jon" })
        #expect(model.draft.start == Self.date(9, 12))
        #expect(mounted.calls.isEmpty)
        #expect(title.currentEditor() != nil)
        try mounted.press(code, text)
        #expect(await eventually { code == 36 ? mounted.calls == ["save"] : title.currentEditor() == nil })
    }

    @Test func anExistingEventsTitleIsNeverReadForATime() {
        let model = editor(target: .existing(Self.occurrence()))
        model.draft.title = "Lunch tomorrow at 12pm"
        #expect(model.suggestion == nil)
    }

    private static func occurrence() -> CalendarOccurrence {
        let color = CalendarRGBA(red: 0, green: 0, blue: 0)
        return CalendarOccurrence(
            key: OccurrenceKey(itemID: "a", instance: .single), occurrenceDate: date(9, 9), calendarID: "Work",
            color: CalendarColor(light: color, dark: color), title: "", start: date(9, 9), end: date(9, 10))
    }
}
