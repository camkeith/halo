import AppKit
import HaloCore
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

    @ObservationIgnored let router: any CalendarLinkRouter
    @ObservationIgnored let datePicker: any CalendarDatePickerProvider
    @ObservationIgnored private let clock: any CalendarClock
    @ObservationIgnored private let settingsStore: CalendarSettingsStore
    @ObservationIgnored private let baseCalendar: Calendar
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private var visible = false

    init(
        model: CalendarModel, settingsStore: CalendarSettingsStore, clock: any CalendarClock,
        router: any CalendarLinkRouter, datePicker: any CalendarDatePickerProvider, calendar: Calendar = .current
    ) {
        self.model = model
        self.settingsStore = settingsStore
        self.clock = clock
        self.router = router
        self.datePicker = datePicker
        baseCalendar = calendar
        settings = settingsStore.load()
        now = clock.now
        let ticks = clock.ticks()
        tickTask = Task { [weak self] in
            for await date in ticks { self?.now = date }
        }
    }

    isolated deinit {
        tickTask?.cancel()
    }

    /// The display calendar: the Mac's, with Settings › Calendar's first weekday.
    var calendar: Calendar { settings.calendar(base: baseCalendar) }

    /// The section shows in a visible window, or no longer does: the service observes and fetches, and the clock
    /// ticks, only while it does (D29, review E11).
    func setVisible(_ shown: Bool) {
        guard shown != visible else { return }
        visible = shown
        model.service.updateVisibility(sectionShown: shown, windowVisible: shown)
        (clock as? LocalMinuteClock)?.setSurfaceVisible(shown)
    }

    func update(_ change: (inout CalendarSettings) -> Void) {
        var next = settings
        change(&next)
        guard next != settings else { return }
        settings = next
        settingsStore.save(next)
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
        model.show(Self.period(view, containing: date, settings: settings, calendar: calendar))
    }

    /// A Month day number, "+N more" or a Year day: Day on that date.
    func openDay(_ date: Date) {
        show(.day, containing: date)
    }

    /// A Year month title's double-click: Month on that month.
    func openMonth(_ date: Date) {
        show(.month, containing: date)
    }

    func goToToday() {
        show(model.period.view, containing: now)
    }

    /// The palette's and the menus' period commands (D20).
    func perform(_ command: PaletteCommand) {
        switch command {
        case .previousPeriod: model.show(stepped(-1))
        case .nextPeriod: model.show(stepped(1))
        case .today: goToToday()
        default: break
        }
    }
}

/// The Calendar section root (D2): Day and Week on the day strip, Month and Year.
struct CalendarSectionView: View {
    @Bindable var section: CalendarSection

    var body: some View {
        content
            .onAppear { section.setVisible(true) }
            .onDisappear { section.setVisible(false) }
    }

    @ViewBuilder private var content: some View {
        let model = section.model
        switch model.period.view {
        case .day, .week:
            CalendarDayWeekView(
                model: model, settings: section.settings, calendar: section.calendar, now: section.now,
                isFocused: section.isGridFocused
            )
            .id(section.settings.weekdaysOnly)
        case .month:
            CalendarMonthView(section: section)
        case .year:
            CalendarYearView(section: section)
        }
    }
}
