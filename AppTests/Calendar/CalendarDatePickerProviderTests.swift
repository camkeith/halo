import AppKit
import Foundation
import Testing

@testable import Halo

/// Shows nothing: records the content and lets the test close it as the system would.
@MainActor final class FakeGoToDatePresenter: CalendarGoToDatePresenting {
    private(set) var content: NSViewController?
    private(set) var shows = 0
    private var onSystemClose: ((NSEvent?) -> Void)?

    var isShown: Bool { content != nil }

    func show(_ content: NSViewController, below anchor: NSView, onSystemClose: @escaping (NSEvent?) -> Void) {
        _ = content.view
        self.content = content
        self.onSystemClose = onSystemClose
        shows += 1
    }

    func close(immediately: Bool) {
        content = nil
        onSystemClose = nil
    }

    /// The system closed the popover for `event` (a click outside, or its own Esc).
    func systemClose(_ event: NSEvent?) {
        let handler = onSystemClose
        close(immediately: true)
        handler?(event)
    }
}

/// The interim date entry (add-calendar-views D3, D17, review H2, P13): Go to Date in a graphical system picker with
/// Today, Cancel and Go, closing by add-date-picker D6's rules, and the range-mode mini month.
@MainActor @Suite struct CalendarDatePickerProviderTests {
    let calendar: Calendar
    let presenter = FakeGoToDatePresenter()
    let provider: SystemCalendarDatePickerProvider
    let anchor = NSView(frame: NSRect(x: 0, y: 0, width: 160, height: 28))
    let now: Date
    let period: Date

    init() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        calendar.locale = Locale(identifier: "en_US")
        self.calendar = calendar
        now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 18)))
        period = try #require(calendar.date(from: DateComponents(year: 2027, month: 2, day: 14)))
        let now = now
        provider = SystemCalendarDatePickerProvider(calendar: calendar, now: { now }, presenter: presenter)
    }

    private func day(_ month: Int, _ day: Int, year: Int = 2027) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    /// Opens Go to Date and returns its content and the results it reports.
    private func open(trigger: NSEvent? = nil) -> (GoToDateViewController, Results) {
        let results = Results()
        provider.toggleGoToDate(below: anchor, day: period, trigger: trigger) { results.list.append($0) }
        return (provider.goToDateContent!, results)
    }

    @MainActor final class Results { var list: [CalendarGoToDateResult] = [] }

    private func mouse(_ type: NSEvent.EventType, number: Int) -> NSEvent {
        NSEvent.mouseEvent(
            with: type, location: .zero, modifierFlags: [], timestamp: 1, windowNumber: 0, context: nil,
            eventNumber: number, clickCount: 1, pressure: 1)!
    }

    private func key(_ characters: String, code: UInt16) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }

    @Test func goAppliesTheChosenDay() {
        let (content, results) = open()
        #expect(provider.isGoToDateShown)
        #expect(content.chosenDay == day(2, 14))
        content.picker.dateValue = day(3, 2).addingTimeInterval(3_600 * 9)
        content.goButton.performClick(nil)
        #expect(results.list == [.go(day(3, 2))])
        #expect(!provider.isGoToDateShown)
    }

    @Test func returnIsGoAndTIsToday() {
        let (content, results) = open()
        content.view.keyDown(with: key("t", code: 17))
        #expect(content.chosenDay == calendar.startOfDay(for: now))
        #expect(results.list.isEmpty)
        content.view.keyDown(with: key("\r", code: 36))
        #expect(results.list == [.go(calendar.startOfDay(for: now))])
    }

    @Test func todaySelectsTodayWithoutApplying() {
        let (content, results) = open()
        content.todayButton.performClick(nil)
        #expect(content.chosenDay == day(12, 8, year: 2026))
        #expect(results.list.isEmpty)
        #expect(provider.isGoToDateShown)
    }

    @Test func cancelEscAndAClickOutsideLeaveThePeriod() {
        var (content, results) = open()
        content.cancelButton.performClick(nil)
        #expect(results.list == [.cancel])
        #expect(!provider.isGoToDateShown)

        (content, results) = open()
        content.view.cancelOperation(nil)
        #expect(results.list == [.cancel])
        #expect(!provider.isGoToDateShown)

        (content, results) = open()
        presenter.systemClose(key("\u{1b}", code: 53))
        #expect(results.list == [.cancel])

        (_, results) = open()
        presenter.systemClose(mouse(.leftMouseDown, number: 7))
        #expect(results.list == [.outside])
        #expect(!provider.isGoToDateShown)
    }

    @Test func aClickOnThePeriodTitleWhileOpenClosesItWithoutReopening() {
        let (_, results) = open()
        // The mouse-down on the title closes the transient popover from outside, then the title's action runs on
        // the mouse-up of the same click (it shares the mouse-down's event number).
        presenter.systemClose(mouse(.leftMouseDown, number: 41))
        provider.toggleGoToDate(below: anchor, day: period, trigger: mouse(.leftMouseUp, number: 41)) { _ in }
        #expect(!provider.isGoToDateShown)
        #expect(presenter.shows == 1)
        #expect(results.list == [.outside])
        // The next click opens it again.
        provider.toggleGoToDate(below: anchor, day: period, trigger: mouse(.leftMouseUp, number: 42)) { _ in }
        #expect(provider.isGoToDateShown)
        #expect(presenter.shows == 2)
    }

    @Test func shortcutWhileOpenClosesAsCancel() {
        let (_, results) = open()
        provider.toggleGoToDate(below: anchor, day: period, trigger: key("T", code: 17)) { _ in }
        #expect(results.list == [.cancel])
        #expect(!provider.isGoToDateShown)
        // Another calendar popover opening closes it as a cancel, once.
        let (_, second) = open()
        provider.closeGoToDate()
        provider.closeGoToDate()
        #expect(second.list == [.cancel])
    }

    @Test func sizeNeverChangesAcrossMonths() {
        let (content, _) = open()
        let size = content.preferredContentSize
        #expect(size.width > 0 && size.height > 0)
        var fitting: Set<String> = []
        for month in [day(2, 1), day(3, 1), day(5, 1), day(8, 1), day(11, 1)] {
            content.picker.dateValue = month
            content.view.layoutSubtreeIfNeeded()
            fitting.insert("\(content.view.fittingSize)")
            #expect(content.preferredContentSize == size)
        }
        #expect(fitting.count == 1)
    }

    @Test func miniMonthShowsTheVisiblePeriodAndReportsOneGoTo() throws {
        var reports: [Date] = []
        let mini = try #require(provider.makeMiniMonth(calendar: calendar) { reports.append($0) } as? SystemMiniMonth)
        #expect(mini.view === mini.picker)
        #expect(mini.picker.datePickerMode == .range)
        #expect(mini.picker.datePickerElements == .yearMonthDay)
        // The strip settles on December 14 to 20.
        let week = DateInterval(start: day(12, 14, year: 2026), end: day(12, 21, year: 2026))
        mini.show(period: week)
        #expect(mini.picker.dateValue == week.start)
        let last = mini.picker.dateValue.addingTimeInterval(mini.picker.timeInterval)
        #expect(calendar.isDate(last, inSameDayAs: day(12, 20, year: 2026)))
        #expect(reports.isEmpty)
        // A click on December 21: the action may arrive on mouse-down and mouse-up; it reports once.
        mini.picker.dateValue = day(12, 21, year: 2026)
        mini.picker.timeInterval = 0
        mini.picker.sendAction(mini.picker.action, to: mini.picker.target)
        mini.picker.sendAction(mini.picker.action, to: mini.picker.target)
        #expect(reports == [day(12, 21, year: 2026)])
    }
}
