import AppKit
import HaloCore
import HaloUI
import SwiftUI

/// Month's layout for the section's occurrences (D4): six rows always, pills with two-line titles and "+N more".
nonisolated enum CalendarMonthGrid {
    static func layout(
        month: Date, occurrences: [CalendarOccurrence], settings: CalendarSettings, calendar: Calendar, today: Date,
        cellSize: CGSize, measure: some EventBlockTextMeasuring = EventBlockFontMeasure(titleIsSemibold: false)
    ) -> MonthLayout<OccurrenceKey> {
        let items =
            occurrences
            .filter { settings.showDeclined || $0.ownStatus != .declined }
            .map { CalendarWeekGrid.project($0, to: calendar.timeZone) }
            .sorted { ($0.isAllDay ? 0 : 1, $0.start, $0.title) < ($1.isAllDay ? 0 : 1, $1.start, $1.title) }
            .map {
                MonthItem(
                    key: $0.key, start: $0.start, end: $0.end, isAllDay: $0.isAllDay,
                    title: $0.title.isEmpty ? "New Event" : $0.title,
                    time: CalendarTimeText.time($0.start, calendar: calendar))
            }
        return MonthLayout(
            month: month, items: items, calendar: calendar, rules: CalendarGridRules.rules, today: today,
            cellSize: cellSize, measure: measure)
    }
}

/// Month (D4): the weekday row, then six weeks of cells. A day number opens Day on that date; a pill selects its
/// event and opens its details; "+N more" opens the day's list without leaving Month.
struct CalendarMonthView: View {
    static let weekColumnWidth: CGFloat = 24

    @Bindable var section: CalendarSection

    var body: some View {
        let model = section.model
        let calendar = section.calendar
        GeometryReader { proxy in
            let headerHeight: CGFloat = 24
            let weekColumn: CGFloat = section.settings.showWeekNumbers ? CalendarMonthView.weekColumnWidth : 0
            let cell = CGSize(
                width: ((proxy.size.width - weekColumn) / 7).rounded(.down),
                height: max(60, ((proxy.size.height - headerHeight) / 6).rounded(.down)))
            let layout = CalendarMonthGrid.layout(
                month: model.period.interval.start, occurrences: Array(model.occurrences.values),
                settings: section.settings, calendar: calendar, today: section.now, cellSize: cell)
            // The column's own scroll view, so ground runs under the toolbar (fix-main-window-chrome D3) and a short
            // window scrolls its weeks rather than cutting them.
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        Color.clear.frame(width: weekColumn, height: headerHeight)
                        ForEach(Array(layout.rows[0].enumerated()), id: \.offset) { _, day in
                            Text(calendar.dateText(day.date, .dateTime.weekday(.abbreviated)))
                                .haloTextStyle(HaloTokens.Typography.caption)
                                .foregroundStyle(HaloTokens.Color.ink3.color)
                                .padding(.trailing, HaloTokens.Spacing.sm)
                                .frame(width: cell.width, height: headerHeight, alignment: .trailing)
                        }
                    }
                    ForEach(Array(layout.rows.enumerated()), id: \.offset) { _, row in
                        HStack(spacing: 0) {
                            if section.settings.showWeekNumbers, let first = row.first {
                                // Each row's week number in a 24 pt leading column (review N3).
                                Text("\(calendar.component(.weekOfYear, from: first.date))")
                                    .haloTextStyle(HaloTokens.Typography.monoMeta)
                                    .foregroundStyle(HaloTokens.Color.ink3.color)
                                    .padding(.top, HaloTokens.Spacing.sm)
                                    .frame(width: weekColumn, height: cell.height, alignment: .top)
                                    .accessibilityLabel(CalendarHeaderText.week(of: first.date, calendar: calendar))
                            }
                            ForEach(Array(row.enumerated()), id: \.offset) { _, day in
                                dayCell(day, size: cell)
                            }
                        }
                    }
                }
            }
        }
        .background(HaloTokens.Color.ground.color)
        .onChange(of: model.period) { _, _ in section.popovers.dismissOverflow() }
        .onChange(of: model.service.access) { _, _ in section.popovers.dismissOverflow() }
        .onDisappear { section.popovers.dismissOverflow() }
    }

    private func dayCell(_ day: MonthDayCell<OccurrenceKey>, size: CGSize) -> some View {
        let model = section.model
        let width = size.width - 2 * MonthLayout<OccurrenceKey>.horizontalPadding
        return VStack(alignment: .leading, spacing: MonthLayout<OccurrenceKey>.pillSpacing) {
            HStack {
                Spacer(minLength: 0)
                CalendarDayNumberButton(day: day.dayNumber, isToday: day.isToday, isInMonth: day.isInMonth) {
                    section.openDay(day.date)
                }
                .accessibilityLabel(section.calendar.dateText(day.date, .dateTime.weekday(.wide).month(.wide).day()))
            }
            .frame(height: MonthLayout<OccurrenceKey>.dayHeaderHeight, alignment: .bottom)
            ForEach(day.pills, id: \.key) { pill in
                if let occurrence = model.occurrences[pill.key] {
                    CalendarMonthPill(day: day.date, pill: pill, occurrence: occurrence, width: width, section: section)
                }
            }
            if let more = day.moreLabel {
                CalendarMonthMoreButton(label: more, day: day.date, keys: day.orderedKeys, section: section)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, MonthLayout<OccurrenceKey>.horizontalPadding)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .background {
            (day.isInMonth ? HaloTokens.Color.ground : HaloTokens.Color.sunken).color
                .onTapGesture { model.selection = nil }
                .simultaneousGesture(
                    TapGesture(count: 2).onEnded { section.newEvent(onDay: day.date) },
                    including: section.canAddEvents ? .all : .subviews)
        }
        .overlay(alignment: .topLeading) {
            Rectangle().fill(HaloTokens.Color.rule.color).frame(height: 1)
        }
        .overlay(alignment: .leading) {
            Rectangle().fill(HaloTokens.Color.rule.color).frame(width: 1)
        }
    }
}

private struct CalendarMonthPill: View {
    let day: Date
    let pill: MonthPill<OccurrenceKey>
    let occurrence: CalendarOccurrence
    let width: CGFloat
    let section: CalendarSection
    @State private var hovered = false
    @State private var anchor = CalendarAnchor()
    @FocusState private var focused: Bool

    var body: some View {
        let target = CalendarObjectKey.event(pill.key)
        let model = section.model
        MonthPillView(
            pill: pill, swatch: CalendarBlockContent.swatch(occurrence.color), width: width,
            isSelected: model.selection == target, isFocused: focused || model.openPopover == target,
            isPast: occurrence.end <= section.now, pointerHover: hovered
        )
        .overlay {
            CalendarEventPointerView(anchor: anchor, key: pill.key, hover: { hovered = $0 }) { count in
                if count == 1 { open(fromPointer: true) }
                if count == 2, section.canAddEvents, occurrence.readOnlyReason == nil { section.editEvent(pill.key) }
            }
        }
        .focusable(interactions: .edit)
        .focused($focused)
        .onKeyPress(keys: [.return, .space]) { press in
            guard press.modifiers.isEmpty else { return .ignored }
            open(fromPointer: false)
            return .handled
        }
        .onKeyPress(keys: [.delete, .deleteForward, KeyEquivalent("\u{7F}")]) { press in
            guard press.modifiers.isEmpty, section.canAddEvents, occurrence.readOnlyReason == nil else {
                return .ignored
            }
            section.deleteEvent(pill.key)
            return .handled
        }
        .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow]) { press in
            guard press.modifiers.isDisjoint(with: [.command, .control, .option, .shift]),
                let direction = CalendarGridDirection(press.key),
                let next = section.monthNeighbor(of: pill.key, direction)
            else { return .ignored }
            section.focusMonthPill(next)
            return .handled
        }
        .onAppear {
            section.monthPills[pill.key, default: [:]][day] = CalendarMonthPillAction(
                anchor: anchor, open: { open(fromPointer: false) }, focus: { focused = true })
        }
        .help(words)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(words)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { open(fromPointer: false) }
        .accessibilityAction(named: Text("Show Event Details")) { open(fromPointer: false) }
        .modifier(CalendarChangeActions(event: occurrence, model: model, popovers: section.popovers))
        .onDisappear {
            if section.monthPills[pill.key]?[day]?.anchor === anchor {
                section.monthPills[pill.key]?[day] = nil
                if section.monthPills[pill.key]?.isEmpty == true { section.monthPills[pill.key] = nil }
            }
            // A sync can remove the pill before resolving the event. Its window anchor survives the read.
            if model.openPopover == target,
                model.occurrences[pill.key] == nil || model.service.access != .fullAccess
            {
                return
            }
            section.popovers.dismissEvent(at: anchor.view)
        }
    }

    /// The whole title and the time, also when the pill has no room for the time.
    private var words: String {
        let start = CalendarWeekGrid.project(occurrence, to: section.displayZone).start
        let time = pill.isBar ? nil : CalendarTimeText.time(start, calendar: section.calendar)
        return [occurrence.title, time].compactMap { $0 }.joined(separator: ", ")
    }

    private func open(fromPointer: Bool) {
        let target = CalendarObjectKey.event(pill.key)
        guard section.model.period.view == .month, section.model.service.access == .fullAccess,
            let occurrence = section.model.occurrences[pill.key], let view = anchor.view,
            !fromPointer || !section.popovers.dismissedByClick(on: target)
        else { return }
        section.model.selection = target
        section.lastMonthPill = anchor
        section.popovers.openMonthEvent(occurrence, in: section.model, calendar: section.calendar, at: view) {
            focused = true
        }
    }
}

private struct CalendarMonthMoreButton: View {
    let label: String
    let day: Date
    let keys: [OccurrenceKey]
    let section: CalendarSection
    @State private var anchor = CalendarAnchor()

    var body: some View {
        Button(label) {
            guard let view = anchor.view else { return }
            section.popovers.openMonthOverflow(day: day, keys: keys, section: section, at: view)
        }
        .buttonStyle(CalendarPlainLinkStyle())
        .background { CalendarAnchorView(anchor: anchor).allowsHitTesting(false) }
        .onChange(of: keys, initial: true) {
            section.popovers.registerOverflow(hiding: keys) { [anchor, day, keys, section] in
                guard let view = anchor.view else { return }
                section.popovers.openMonthOverflow(day: day, keys: keys, section: section, at: view)
            }
        }
    }
}

/// A day number that opens Day (Month) or the day (Year): today's number on a graphite disc, the hover fill step.
struct CalendarDayNumberButton: View {
    let day: Int
    let isToday: Bool
    let isInMonth: Bool
    var style = HaloTokens.Typography.callout
    var diameter: CGFloat = 22
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text("\(day)")
                .haloTextStyle(style)
                .foregroundStyle(
                    (isToday ? HaloTokens.Color.onGraphite : isInMonth ? HaloTokens.Color.ink : HaloTokens.Color.ink3)
                        .color
                )
                .frame(minWidth: diameter, minHeight: diameter)
                .background(
                    (isToday ? HaloTokens.Color.graphite : hovered ? HaloTokens.Color.sunken : nil)?.color ?? .clear,
                    in: Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

/// A text button in ink-2 that steps to ink on hover (D12): "+N more", "Show Less".
struct CalendarPlainLinkStyle: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .haloTextStyle(HaloTokens.Typography.caption)
            .foregroundStyle((hovered || configuration.isPressed ? HaloTokens.Color.ink : HaloTokens.Color.ink2).color)
            .onHover { hovered = $0 }
    }
}

/// Year's layout for the section's occurrences: a count per day, shaded in four neutral steps (D4).
nonisolated enum CalendarYearGrid {
    static func layout(
        year: Date, occurrences: [CalendarOccurrence], settings: CalendarSettings, calendar: Calendar, today: Date,
        width: CGFloat
    ) -> YearLayout {
        var counts: [Date: Int] = [:]
        for event in occurrences where settings.showDeclined || event.ownStatus != .declined {
            let occurrence = CalendarWeekGrid.project(event, to: calendar.timeZone)
            var day = calendar.startOfDay(for: occurrence.start)
            let last = occurrence.end > occurrence.start ? occurrence.end.addingTimeInterval(-1) : occurrence.start
            while day <= last {
                counts[day, default: 0] += 1
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
            }
        }
        return YearLayout(year: year, counts: counts, calendar: calendar, today: today, width: width)
    }
}

/// Year (D4): twelve small months, 4 by 3, or 3 by 4 under 900 pt. A day opens Day; a month's
/// title opens Month.
struct CalendarYearView: View {
    @Bindable var section: CalendarSection
    @FocusState private var focusedDay: Date?

    var body: some View {
        let model = section.model
        GeometryReader { proxy in
            let layout = CalendarYearGrid.layout(
                year: model.period.interval.start, occurrences: Array(model.occurrences.values),
                settings: section.settings, calendar: section.calendar, today: section.now, width: proxy.size.width)
            let spacing = HaloTokens.Spacing.xl
            let monthWidth =
                ((proxy.size.width - spacing * CGFloat(layout.columns + 1)) / CGFloat(layout.columns)).rounded(.down)
            ScrollViewReader { scroll in
                ScrollView(.vertical) {
                    LazyVGrid(
                        columns: Array(
                            repeating: GridItem(.fixed(monthWidth), spacing: spacing), count: layout.columns),
                        spacing: spacing
                    ) {
                        ForEach(layout.months, id: \.month) { month in
                            monthView(month, width: monthWidth).id(month.month)
                        }
                    }
                    .padding(spacing)
                }
                .onChange(of: section.yearDateFocus, initial: true) { _, date in
                    if let date, let month = section.calendar.dateInterval(of: .month, for: date)?.start {
                        scroll.scrollTo(month, anchor: .center)
                    }
                }
            }
        }
        .background(HaloTokens.Color.ground.color)
    }

    private func monthView(_ month: YearMonth, width: CGFloat) -> some View {
        let cell = (width / 7).rounded(.down)
        return VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
            Button {
                section.openMonth(month.month)
            } label: {
                Text(month.title).haloTextStyle(HaloTokens.Typography.headline)
            }
            .buttonStyle(CalendarMonthTitleStyle())
            // Focusable with Keyboard navigation off too, as a Month pill is: macOS 27.3 then refuses a plain
            // button focus, even from an accessibility client.
            .focusable(interactions: .edit)
            .onKeyPress(keys: [.return, .space]) { _ in
                section.openMonth(month.month)
                return .handled
            }
            .help("Open \(month.title)")
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(cell), spacing: 0), count: 7), spacing: 2) {
                ForEach(Array(month.days.enumerated()), id: \.offset) { _, day in
                    if day.isInMonth {
                        CalendarDayNumberButton(
                            day: day.dayNumber, isToday: day.isToday, isInMonth: true,
                            style: HaloTokens.Typography.caption, diameter: min(cell, 20)
                        ) { section.openDay(day.date) }
                        .focused($focusedDay, equals: day.date)
                        .onChange(of: section.yearDateFocus == day.date, initial: true) { _, requested in
                            if requested { focusedDay = day.date }
                        }
                        .background(
                            YearLayout.shadeToken(day.shade).color,
                            in: RoundedRectangle(cornerRadius: HaloTokens.Radius.sm)
                        )
                        .accessibilityLabel(section.calendar.dateText(day.date, .dateTime.month(.wide).day()))
                    } else {
                        Color.clear.frame(height: min(cell, 20))
                    }
                }
            }
        }
    }
}

private struct CalendarMonthTitleStyle: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(HaloTokens.Color.ink.color)
            .background(
                hovered || configuration.isPressed ? HaloTokens.Color.sidebarSelection.color : .clear,
                in: RoundedRectangle(cornerRadius: HaloTokens.Radius.sm)
            )
            .onHover { hovered = $0 }
    }
}
