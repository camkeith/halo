import SwiftUI

/// Calendar (design.md D7): the Lens range as a week of seven columns or a month of six rows of seven days, from
/// the calendar's first weekday, inside one vertical scroll view. The header (period, Week and Month, Today and the
/// chevrons) is a pinned row of that scroll view. The chevrons and Today have no key equivalents: Command-Left and
/// Command-Right belong to add-time-views, and the palette offers the period commands.
struct CalendarView: View {
    @Binding var state: LibraryWindowState
    @FocusState private var focusedDay: Date?

    var body: some View {
        let grid = state.calendarGrid
        ScrollView {
            // In a plain stack, a row of labels at the top of the scroll view (the weekday names, a week of day
            // numbers) makes macOS 26 draw a hard titlebar pocket in the window color: a band behind the toolbar
            // that no scroll edge modifier removes. Inside a lazy stack the system keeps the soft edge, as for every
            // other column (add-library-views task 11.2, fix-main-window-chrome D2).
            LazyVStack(spacing: 0) {
                Group {
                    switch grid.period {
                    case .month: month(grid)
                    case .week: week(grid)
                    }
                }
                .padding(.horizontal, HaloTokens.Layout.contentInset)
                .padding(.bottom, HaloTokens.Layout.contentInset)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        // Keyboard focus starts on today when the period shows it, else on the period's first day, rather than on
        // whichever cell AppKit's key view loop reaches first.
        .onAppear { focusedDay = (grid.days.first(where: isToday) ?? grid.days.first(where: \.isInPeriod))?.date }
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
        .safeAreaInset(edge: .top, spacing: 0) { header(grid) }
    }

    // MARK: Header

    private func header(_ grid: CalendarGrid) -> some View {
        HStack(spacing: HaloTokens.Spacing.md) {
            Text(periodTitle(grid))
                .haloTextStyle(HaloTokens.Typography.titlePane)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: HaloTokens.Spacing.md)
            Picker("Period", selection: Binding(get: { state.calendarPeriod }, set: { state.setCalendarPeriod($0) })) {
                Text("Week").tag(CalendarGrid.Period.week)
                Text("Month").tag(CalendarGrid.Period.month)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Button("Today") { state.calendarToday() }
                .buttonStyle(HaloButtonStyle(.secondary, size: .small))
            HStack(spacing: HaloTokens.Spacing.xs) {
                Button {
                    state.stepCalendar(by: -1)
                } label: {
                    Image(systemName: "chevron.left")
                }
                .accessibilityLabel(grid.period == .week ? "Previous week" : "Previous month")
                .help(grid.period == .week ? "Previous week" : "Previous month")
                Button {
                    state.stepCalendar(by: 1)
                } label: {
                    Image(systemName: "chevron.right")
                }
                .accessibilityLabel(grid.period == .week ? "Next week" : "Next month")
                .help(grid.period == .week ? "Next week" : "Next month")
            }
            .buttonStyle(HaloButtonStyle(.plain, size: .small))
        }
        .padding(.horizontal, HaloTokens.Layout.contentInset)
        .padding(.vertical, HaloTokens.Spacing.md)
        .background(HaloTokens.Color.ground.color)
    }

    /// "December 2026", or the week's days ("30 November to 6 December 2026").
    private func periodTitle(_ grid: CalendarGrid) -> String {
        switch grid.period {
        case .month:
            return LibraryFormat.english(grid.interval.start, "MMMM yyyy", calendar: state.calendar)
        case .week:
            let phrase = LibraryFormat.rangePhrase(grid.interval, calendar: state.calendar, now: state.now)
            return String(phrase.drop { $0 != " " }.dropFirst())
        }
    }

    // MARK: Month

    private func month(_ grid: CalendarGrid) -> some View {
        VStack(spacing: 0) {
            weekdayHeader(grid)
            ForEach(0..<6, id: \.self) { week in
                HStack(spacing: 0) {
                    ForEach(grid.days[(week * 7)..<(week * 7 + 7)]) { day in
                        MonthCell(
                            day: day, calendar: state.calendar, isToday: isToday(day),
                            focusedDay: $focusedDay
                        ) {
                            state.openDay(day.date)
                        } move: { move in
                            self.move(move, from: day.date, grid: grid)
                        }
                        .overlay(alignment: .leading) {
                            if day.id != grid.days[week * 7].id { VerticalRule() }
                        }
                    }
                }
                .overlay(alignment: .top) { HorizontalRule() }
            }
        }
    }

    private func weekdayHeader(_ grid: CalendarGrid) -> some View {
        HStack(spacing: 0) {
            ForEach(grid.days.prefix(7)) { day in
                Text(LibraryFormat.english(day.date, "EEE", calendar: state.calendar))
                    .haloTextStyle(HaloTokens.Typography.caption)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, HaloTokens.Spacing.sm)
                    .padding(.bottom, HaloTokens.Spacing.xs)
                    .accessibilityHidden(true)
            }
        }
    }

    // MARK: Week

    private func week(_ grid: CalendarGrid) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(grid.days) { day in
                WeekColumn(
                    day: day, calendar: state.calendar, isToday: isToday(day), focusedDay: $focusedDay
                ) {
                    state.openDay(day.date)
                } move: { move in
                    self.move(move, from: day.date, grid: grid)
                }
                .overlay(alignment: .leading) {
                    if day.id != grid.days.first?.id { VerticalRule() }
                }
            }
        }
        .overlay(alignment: .top) { HorizontalRule() }
    }

    // MARK: Keys

    private func isToday(_ day: CalendarDay) -> Bool {
        state.calendar.isDate(day.date, inSameDayAs: state.now)
    }

    /// An arrow key moves the focused day; leaving the period moves the Lens range with it (D7).
    private func move(_ move: CalendarGrid.Move, from day: Date, grid: CalendarGrid) {
        let result = grid.move(move, from: day)
        if result.interval != grid.interval { state.lens.range = result.interval }
        focusedDay = result.focus
    }
}

/// One month cell: the day number (opens the day), up to three items and "+N more". One focusable accessibility
/// element labeled "Friday 4 December, 3 dictations" (D21); "+N more" is also offered as a named action.
private struct MonthCell: View {
    let day: CalendarDay
    let calendar: Calendar
    let isToday: Bool
    var focusedDay: FocusState<Date?>.Binding
    let open: @MainActor () -> Void
    let move: @MainActor (CalendarGrid.Move) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
            DayNumber(number: day.dayNumber, isInPeriod: day.isInPeriod, isToday: isToday, open: open)
            ForEach(day.items) { item in
                CellItemLine(item: item)
            }
            if let more = day.overflowText {
                Button(more, action: open)
                    .buttonStyle(.plain)
                    .haloTextStyle(HaloTokens.Typography.caption)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
            }
            Spacer(minLength: 0)
        }
        .padding(HaloTokens.Spacing.sm)
        .frame(maxWidth: .infinity, minHeight: 104, alignment: .topLeading)
        .contentShape(Rectangle())
        .dayCellBehavior(day: day, calendar: calendar, focusedDay: focusedDay, open: open, move: move)
    }
}

/// One week column: the day number and every item of the day.
private struct WeekColumn: View {
    let day: CalendarDay
    let calendar: Calendar
    let isToday: Bool
    var focusedDay: FocusState<Date?>.Binding
    let open: @MainActor () -> Void
    let move: @MainActor (CalendarGrid.Move) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
            HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.xs) {
                Text(LibraryFormat.english(day.date, "EEE", calendar: calendar))
                    .haloTextStyle(HaloTokens.Typography.caption)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                DayNumber(number: day.dayNumber, isInPeriod: true, isToday: isToday, open: open)
            }
            .padding(.bottom, HaloTokens.Spacing.xs)
            ForEach(day.items) { item in
                VStack(alignment: .leading, spacing: 0) {
                    Text(item.time)
                        .haloTextStyle(HaloTokens.Typography.monoMeta)
                        .monospacedDigit()
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                    Text(item.title)
                        .haloTextStyle(HaloTokens.Typography.callout)
                        .foregroundStyle(HaloTokens.Color.ink.color)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(HaloTokens.Spacing.sm)
        .frame(maxWidth: .infinity, minHeight: 320, alignment: .topLeading)
        .contentShape(Rectangle())
        .dayCellBehavior(day: day, calendar: calendar, focusedDay: focusedDay, open: open, move: move)
    }
}

extension View {
    /// Focus, arrow keys, Return and the cell's single accessibility element (D7, D21).
    fileprivate func dayCellBehavior(
        day: CalendarDay, calendar: Calendar, focusedDay: FocusState<Date?>.Binding,
        open: @escaping @MainActor () -> Void, move: @escaping @MainActor (CalendarGrid.Move) -> Void
    ) -> some View {
        focusable()
            .focused(focusedDay, equals: day.date)
            .onKeyPress(.leftArrow) {
                move(.left)
                return .handled
            }
            .onKeyPress(.rightArrow) {
                move(.right)
                return .handled
            }
            .onKeyPress(.upArrow) {
                move(.up)
                return .handled
            }
            .onKeyPress(.downArrow) {
                move(.down)
                return .handled
            }
            .onKeyPress(.return) {
                open()
                return .handled
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(day.accessibilityLabel(calendar: calendar))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { open() }
            .accessibilityActions {
                if let label = day.overflowLabel(calendar: calendar) {
                    Button(label, action: open)
                }
            }
    }
}

/// The day number: ink in the period, ink-3 outside it, and today on a graphite tab (never gold). Opens the day.
private struct DayNumber: View {
    let number: Int
    let isInPeriod: Bool
    let isToday: Bool
    let open: @MainActor () -> Void

    var body: some View {
        Button(action: open) {
            Text(number.formatted())
                .haloTextStyle(HaloTokens.Typography.monoMeta)
                .monospacedDigit()
                .foregroundStyle(foreground)
                .padding(.horizontal, HaloTokens.Spacing.xs)
                .padding(.vertical, HaloTokens.Spacing.xxs)
                .background {
                    if isToday {
                        RoundedRectangle(cornerRadius: HaloTokens.Radius.sm, style: .continuous)
                            .fill(HaloTokens.Color.graphite.color)
                    }
                }
        }
        .buttonStyle(.plain)
    }

    private var foreground: Color {
        if isToday { return HaloTokens.Color.onGraphite.color }
        return isInPeriod ? HaloTokens.Color.ink.color : HaloTokens.Color.ink3.color
    }
}

/// One item line in a month cell: the time in Martian Mono 11 and the title or preview in SF Pro 12, one line.
private struct CellItemLine: View {
    let item: CalendarCellItem

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.xs) {
            // The time keeps its one line; the title gives up width first.
            Text(item.time)
                .haloTextStyle(HaloTokens.Typography.monoMeta)
                .monospacedDigit()
                .foregroundStyle(HaloTokens.Color.ink2.color)
                .lineLimit(1)
                .fixedSize()
            Text(item.title)
                .haloTextStyle(HaloTokens.Typography.callout)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}

private struct HorizontalRule: View {
    var body: some View {
        HaloTokens.Color.rule.color.frame(height: 1).accessibilityHidden(true)
    }
}

private struct VerticalRule: View {
    var body: some View {
        HaloTokens.Color.rule.color.frame(width: 1).accessibilityHidden(true)
    }
}
