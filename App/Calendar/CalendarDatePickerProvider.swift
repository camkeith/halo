import AppKit
import HaloUI
import Observation
import SwiftUI

/// How Go to Date closed (add-date-picker D6's reasons, which the interim keeps so nothing changes at the swap).
enum CalendarGoToDateResult: Equatable {
    /// Go or Return: the chosen day, at its start in the provider's calendar.
    case go(Date)
    /// Cancel, Esc, a second ⇧⌘T, or another calendar popover opening.
    case cancel
    /// A click outside the popover, which counts as Cancel; focus stays where the click put it.
    case outside
    /// The grid or its title is no longer active; don't return focus to it.
    case surfaceChanged
}

/// The sidebar's mini month: it shows the visible period and reports a click on a day.
protocol CalendarMiniMonth: AnyObject {
    var view: NSView { get }
    /// The visible period after the strip settles (D3, D27).
    func show(period: DateInterval)
}

/// The date entry controlled by the Calendar coordinator (add-calendar-views D3, D17, D29).
protocol CalendarDatePickerProvider: AnyObject {
    var isGoToDateShown: Bool { get }
    /// Opens Go to Date below `anchor` on `day`; when it is open, closes it as a cancel. A click on the anchor that
    /// itself closed the popover as an outside click (`trigger` is that click) leaves it closed.
    func toggleGoToDate(
        below anchor: NSView, day: Date, trigger: NSEvent?, onClose: @escaping (CalendarGoToDateResult) -> Void)
    func closeGoToDate(restoreFocus: Bool)
    func makeMiniMonth(calendar: Calendar, onGoTo: @escaping (Date) -> Void) -> any CalendarMiniMonth
}

extension CalendarDatePickerProvider {
    /// Closes Go to Date as a cancel when another calendar popover opens (D12's coordinator).
    func closeGoToDate() { closeGoToDate(restoreFocus: true) }
}

/// State for the shared picker mounted on the Calendar title. Calendar's coordinator still owns handoffs.
@MainActor @Observable final class SharedCalendarDatePickerProvider: CalendarDatePickerProvider {
    let control = DatePickerPopoverControl()
    var isGoToDateShown = false
    var state: DatePickerState
    @ObservationIgnored private var calendar: Calendar
    @ObservationIgnored private var now: Date
    @ObservationIgnored private var onClose: ((CalendarGoToDateResult) -> Void)?

    init(calendar: Calendar, now: Date) {
        self.calendar = calendar
        self.now = now
        state = DatePickerState(mode: .date, value: nil, now: now, calendar: calendar)
    }

    func configure(calendar: Calendar, now: Date) {
        self.calendar = calendar
        self.now = now
    }

    func toggleGoToDate(
        below anchor: NSView, day: Date, trigger: NSEvent?, onClose: @escaping (CalendarGoToDateResult) -> Void
    ) {
        if isGoToDateShown {
            closeGoToDate(restoreFocus: true)
        } else if !control.consumesAnchorClosingClick() {
            state = DatePickerState(mode: .date, value: day, now: now, calendar: calendar)
            self.onClose = onClose
            isGoToDateShown = true
        }
    }

    func apply(_ date: Date?) {
        let onClose = onClose
        self.onClose = nil
        if let date { onClose?(.go(date)) }
    }

    func closeGoToDate(restoreFocus: Bool) {
        control.dismiss(restoreFocus: restoreFocus)
        isGoToDateShown = false
        onClose = nil
    }

    func makeMiniMonth(calendar: Calendar, onGoTo: @escaping (Date) -> Void) -> any CalendarMiniMonth {
        SystemMiniMonth(calendar: calendar, onGoTo: onGoTo)
    }
}

/// Shows Go to Date's content; the production presenter is a transient `NSPopover`, tests pass a fake.
protocol CalendarGoToDatePresenting: AnyObject {
    var isShown: Bool { get }
    /// `onSystemClose` runs when the system closes the popover (a click outside it, or its own Esc handling), with
    /// the event that closed it.
    func show(_ content: NSViewController, below anchor: NSView, onSystemClose: @escaping (NSEvent?) -> Void)
    /// Closes without calling `onSystemClose`.
    func close(immediately: Bool)
}

/// A `.transient` `NSPopover` below the anchor with the system arrow (add-date-picker D6): AppKit flips and shifts it
/// at screen edges; its own window is never clipped by Halo's.
final class TransientPopoverPresenter: NSObject, CalendarGoToDatePresenting, NSPopoverDelegate {
    private var popover: NSPopover?
    private var onSystemClose: ((NSEvent?) -> Void)?
    private var closingByCode = false

    var isShown: Bool { popover?.isShown ?? false }

    func show(_ content: NSViewController, below anchor: NSView, onSystemClose: @escaping (NSEvent?) -> Void) {
        close(immediately: true)
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.contentViewController = content
        popover.contentSize = content.preferredContentSize
        popover.delegate = self
        self.popover = popover
        self.onSystemClose = onSystemClose
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: anchor.isFlipped ? .maxY : .minY)
    }

    func close(immediately: Bool) {
        guard let popover else { return }
        if immediately { popover.animates = false }
        closingByCode = true
        popover.close()
        closingByCode = false
        finish()
    }

    func popoverDidClose(_ notification: Notification) {
        guard !closingByCode, popover != nil else { return }
        let handler = onSystemClose
        finish()
        handler?(NSApp.currentEvent)
    }

    private func finish() {
        popover?.delegate = nil
        popover = nil
        onSystemClose = nil
    }
}

/// The interim provider: a graphical system date picker in its own transient popover with Today, Cancel and Go at a
/// fixed size, and a graphical system date picker in range mode for the mini month (no event dots, R12).
final class SystemCalendarDatePickerProvider: CalendarDatePickerProvider {
    private let calendar: Calendar
    private let now: () -> Date
    private let presenter: any CalendarGoToDatePresenting
    private var content: GoToDateViewController?
    private var onClose: ((CalendarGoToDateResult) -> Void)?
    /// The mouse-down that last closed the popover from outside (`NSEvent.eventNumber`, which a mouse-up shares).
    private var outsideClick: Int?

    init(
        calendar: Calendar = .autoupdatingCurrent, now: @escaping () -> Date = { Date() },
        presenter: any CalendarGoToDatePresenting = TransientPopoverPresenter()
    ) {
        self.calendar = calendar
        self.now = now
        self.presenter = presenter
    }

    var isGoToDateShown: Bool { presenter.isShown }

    /// The open content, for tests and the coordinator.
    var goToDateContent: GoToDateViewController? { content }

    func toggleGoToDate(
        below anchor: NSView, day: Date, trigger: NSEvent?, onClose: @escaping (CalendarGoToDateResult) -> Void
    ) {
        if presenter.isShown {
            finish(.cancel)
            return
        }
        if let trigger, Self.isMouse(trigger), trigger.eventNumber == outsideClick {
            outsideClick = nil
            return
        }
        outsideClick = nil
        let content = GoToDateViewController(
            calendar: calendar, day: day,
            today: { [calendar, now] in
                calendar.startOfDay(for: now())
            })
        content.onGo = { [weak self] day in self?.finish(.go(day)) }
        content.onCancel = { [weak self] in self?.finish(.cancel) }
        self.content = content
        self.onClose = onClose
        presenter.show(content, below: anchor) { [weak self] event in
            guard let self else { return }
            // A click outside counts as Cancel but leaves focus where it went; a key (Esc) is Cancel.
            guard let event, Self.isMouse(event) else {
                report(.cancel)
                return
            }
            outsideClick = event.eventNumber
            report(.outside)
        }
    }

    func closeGoToDate(restoreFocus: Bool) {
        guard presenter.isShown else { return }
        finish(restoreFocus ? .cancel : .surfaceChanged, immediately: true)
    }

    func makeMiniMonth(calendar: Calendar, onGoTo: @escaping (Date) -> Void) -> any CalendarMiniMonth {
        SystemMiniMonth(calendar: calendar, onGoTo: onGoTo)
    }

    private func finish(_ result: CalendarGoToDateResult, immediately: Bool = false) {
        presenter.close(immediately: immediately)
        report(result)
    }

    private func report(_ result: CalendarGoToDateResult) {
        let handler = onClose
        onClose = nil
        content = nil
        handler?(result)
    }

    private static func isMouse(_ event: NSEvent) -> Bool {
        [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp]
            .contains(event.type)
    }
}

/// Go to Date's interim content (D17): the graphical month, then Today, Cancel and Go (the default button). Its size is
/// measured once and never changes: the system grid always draws six rows. Keyboard navigation on, Tab goes grid,
/// Today, Cancel, Go; off, the grid keeps focus and Return is Go, Esc Cancel and T Today.
final class GoToDateViewController: NSViewController {
    static let inset: CGFloat = 16

    let picker = NSDatePicker()
    let todayButton = NSButton(title: "Today", target: nil, action: nil)
    let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    let goButton = NSButton(title: "Go", target: nil, action: nil)
    var onGo: ((Date) -> Void)?
    var onCancel: (() -> Void)?

    private let calendar: Calendar
    private let initialDay: Date
    private let today: () -> Date

    init(calendar: Calendar, day: Date, today: @escaping () -> Date) {
        self.calendar = calendar
        initialDay = calendar.startOfDay(for: day)
        self.today = today
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The day the grid shows as chosen.
    var chosenDay: Date { calendar.startOfDay(for: picker.dateValue) }

    override func loadView() {
        picker.datePickerStyle = .clockAndCalendar
        picker.datePickerElements = .yearMonthDay
        picker.datePickerMode = .single
        picker.calendar = calendar
        picker.timeZone = calendar.timeZone
        picker.locale = calendar.locale
        picker.dateValue = initialDay
        picker.setAccessibilityLabel("Date")

        for (button, action) in [
            (todayButton, #selector(chooseToday)), (cancelButton, #selector(cancel)), (goButton, #selector(go)),
        ] {
            button.bezelStyle = .push
            button.target = self
            button.action = action
        }
        cancelButton.keyEquivalent = "\u{1b}"
        goButton.keyEquivalent = "\r"
        todayButton.toolTip = "Today (T)"

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [todayButton, spacer, cancelButton, goButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        let stack = NSStackView(views: [picker, buttons])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: Self.inset, left: Self.inset, bottom: Self.inset, right: Self.inset)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let root = GoToDateView()
        root.onToday = { [weak self] in self?.chooseToday() }
        root.onReturn = { [weak self] in self?.go() }
        root.onCancel = { [weak self] in self?.cancel() }
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -2 * Self.inset),
        ])
        view = root
        let size = stack.fittingSize
        preferredContentSize = NSSize(width: ceil(size.width), height: ceil(size.height))
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.initialFirstResponder = picker
        view.window?.makeFirstResponder(picker)
    }

    @objc func chooseToday() {
        picker.dateValue = today()
    }

    @objc func go() {
        onGo?(chosenDay)
    }

    @objc func cancel() {
        onCancel?()
    }
}

/// Go to Date's root view: T, Return and Esc reach it when the grid does not take them.
final class GoToDateView: NSView {
    var onToday: (() -> Void)?
    var onReturn: (() -> Void)?
    var onCancel: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
        if modifiers == [.command, .shift],
            event.charactersIgnoringModifiers?.lowercased() == LibraryShortcuts.goToDate.key
        {
            onCancel?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([
            .capsLock, .numericPad,
        ])
        switch (event.charactersIgnoringModifiers?.lowercased(), modifiers.isEmpty) {
        case ("t", true): onToday?()
        case ("\r", true), ("\u{3}", true): onReturn?()
        default: super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

/// The interim mini month (D3, R12): a graphical system date picker in range mode whose selected range is the visible
/// period, date only, with no event dots and no Halo-drawn grid. A click on a day reports it once.
final class SystemMiniMonth: NSObject, CalendarMiniMonth {
    let picker = NSDatePicker()
    private let calendar: Calendar
    private let onGoTo: (Date) -> Void
    /// The day last reported since the period was last shown, so one click reports one go-to.
    private var reported: Date?

    init(calendar: Calendar, onGoTo: @escaping (Date) -> Void) {
        self.calendar = calendar
        self.onGoTo = onGoTo
        super.init()
        picker.datePickerStyle = .clockAndCalendar
        picker.datePickerElements = .yearMonthDay
        picker.datePickerMode = .range
        picker.calendar = calendar
        picker.timeZone = calendar.timeZone
        picker.locale = calendar.locale
        picker.isBordered = false
        picker.drawsBackground = false
        picker.setAccessibilityLabel("Mini month")
        picker.target = self
        picker.action = #selector(picked)
    }

    var view: NSView { picker }

    func show(period: DateInterval) {
        reported = nil
        picker.dateValue = period.start
        picker.timeInterval = max(0, period.duration - 1)
    }

    @objc private func picked() {
        let day = calendar.startOfDay(for: picker.dateValue)
        guard day != reported else { return }
        reported = day
        onGoTo(day)
    }
}

/// The sidebar's mini month follows the visible columns throughout a strip move.
struct CalendarMiniMonthView: View {
    let section: CalendarSection
    @State private var browsedDay: Date?
    @State private var hoveredDay: Date?
    @FocusState private var focused: Bool

    var body: some View {
        let calendar = section.calendar
        Group {
            if section.datePicker is SharedCalendarDatePickerProvider {
                sharedGrid
            } else {
                MiniMonthControl(section: section, calendar: calendar, period: visiblePeriod)
            }
        }
        .id(calendar)
        .fixedSize()
        .frame(maxWidth: .infinity)
        .padding(.vertical, HaloTokens.Spacing.sm)
        .onChange(of: calendar) { resetBrowsing() }
        .onChange(of: visiblePeriod) { resetBrowsing() }
        .onChange(of: section.yearDateFocus) { resetBrowsing() }
    }

    private var visiblePeriod: DateInterval {
        let days = section.visibleDays
        return days.isEmpty
            ? section.model.period.interval : CalendarWeekGrid.interval(of: days, calendar: section.calendar)
    }

    private var anchorDay: Date {
        if let date = section.yearDateFocus { return date }
        if section.model.period.view == .year && visiblePeriod.contains(section.now) { return section.now }
        return visiblePeriod.start
    }

    func monthModel(containing day: Date) -> MonthGridModel {
        let grid = CalendarGrid.month(containing: day, calendar: section.calendar)
        let days = section.visibleDays
        var model = MonthGridModel(
            grid: grid, today: section.now, selection: visiblePeriod, selectedDays: days.isEmpty ? nil : Set(days),
            selectionEnds: false,
            increaseContrast: section.model.increaseContrast, reduceMotion: section.model.reduceMotion)
        model.marks = CalendarSection.datePickerMarks(
            in: model.interval, events: section.datePickerEvents, calendar: grid.calendar)
        return model
    }

    private var sharedGrid: some View {
        let day = browsedDay ?? anchorDay
        var model = monthModel(containing: day)
        model.focusedDay = focused ? model.calendar.startOfDay(for: day) : nil
        model.hoveredDay = hoveredDay
        let grid = model.grid
        return DatePickerMonthGrid(
            model: model, compact: true, select: { day, _ in choose(day) },
            page: { page($0, in: grid) }, hover: { hoveredDay = $0 },
            focus: $focused, onKey: { gridKey($0, from: day, in: grid) })
    }

    private func resetBrowsing() {
        browsedDay = nil
        hoveredDay = nil
    }

    private func choose(_ day: Date) {
        resetBrowsing()
        section.goToDate(day)
    }

    private func page(_ months: Int, in grid: CalendarGrid) {
        hoveredDay = nil
        browsedDay = grid.shifted(by: months).interval.start
    }

    private func gridKey(_ press: KeyPress, from day: Date, in grid: CalendarGrid) -> KeyPress.Result {
        guard press.modifiers.isEmpty else { return .ignored }
        let move: CalendarGrid.Move
        switch press.key {
        case .leftArrow: move = .left
        case .rightArrow: move = .right
        case .upArrow: move = .up
        case .downArrow: move = .down
        case .return, .space:
            choose(day)
            return .handled
        case .pageUp, .pageDown:
            page(press.key == .pageUp ? -1 : 1, in: grid)
            return .handled
        default: return .ignored
        }
        browsedDay = grid.move(move, from: day).focus
        return .handled
    }
}

private struct MiniMonthControl: NSViewRepresentable {
    let section: CalendarSection
    let calendar: Calendar
    let period: DateInterval

    func makeCoordinator() -> Coordinator {
        Coordinator(
            picker: section.datePicker.makeMiniMonth(calendar: calendar) { [weak section] day in
                section?.goToDate(day)
            })
    }

    func makeNSView(context: Context) -> NSView { context.coordinator.picker.view }

    func updateNSView(_ view: NSView, context: Context) {
        // An unrelated redraw must not reset the month the user browsed to with the picker's arrows.
        let coordinator = context.coordinator
        guard coordinator.shownPeriod != period else { return }
        coordinator.picker.show(period: period)
        coordinator.shownPeriod = period
    }

    final class Coordinator {
        let picker: any CalendarMiniMonth
        var shownPeriod: DateInterval?

        init(picker: any CalendarMiniMonth) {
            self.picker = picker
        }
    }
}
