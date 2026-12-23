import AppKit
import HaloCore
import HaloUI
import SwiftUI

extension Calendar {
    nonisolated func dateText(_ date: Date, _ style: Date.FormatStyle) -> String {
        var style = style
        style.calendar = self
        style.timeZone = timeZone
        style.locale = locale ?? .current
        return date.formatted(style)
    }
}

/// The header's words (add-calendar-views D3): the period title, the toolbar subtitle, the hidden button's label and
/// the week number. Pure, so tests read them without drawing.
nonisolated enum CalendarHeaderText {
    /// The title's words, from the most to the fewest: as they are, with the month and the weekday abbreviated, and
    /// then without the year of a day or a week.
    enum TitleForm: CaseIterable { case whole, abbreviated, yearless }

    /// The title for `days` (Day and Week: the days at least half visible) or the period (Month, Year).
    static func title(
        view: CalendarViewKind, days: [Date], period: DateInterval, calendar: Calendar, form: TitleForm = .whole
    ) -> String {
        let format = calendar.dateText
        let month = Date.FormatStyle.dateTime.month(form == .whole ? .wide : .abbreviated)
        let yearless = form == .yearless
        switch view {
        case .day:
            let day = month.day().weekday(form == .whole ? .wide : .abbreviated)
            return format(days.first ?? period.start, yearless ? day : day.year())
        case .week:
            let first = days.first ?? period.start
            let last = days.last ?? first
            let sameYear = calendar.isDate(first, equalTo: last, toGranularity: .year)
            if calendar.isDate(first, equalTo: last, toGranularity: .month) {
                return "\(format(first, month.day())) to \(format(last, .dateTime.day()))"
                    + (yearless ? "" : ", \(format(last, .dateTime.year()))")
            }
            let start = format(first, sameYear || yearless ? month.day() : month.day().year())
            return "\(start) to \(format(last, yearless ? month.day() : month.day().year()))"
        case .month:
            return format(period.start, month.year())
        case .year:
            return format(period.start, .dateTime.year())
        }
    }

    /// "14 events this week", "1 event this day", "No events this month".
    static func subtitle(count: Int, view: CalendarViewKind) -> String {
        let span =
            switch view {
            case .day: "this day"
            case .week: "this week"
            case .month: "this month"
            case .year: "this year"
            }
        switch count {
        case 0: return "No events \(span)"
        case 1: return "1 event \(span)"
        default: return "\(count.formatted()) events \(span)"
        }
    }

    /// The hidden button's label, or nil when nothing is hidden (review I9): "2 calendars hidden", "Dictations
    /// hidden", "2 calendars and Dictations hidden".
    static func hidden(calendars: Int, kinds: [CalendarHaloKind]) -> String? {
        HiddenSummary.text(calendars: calendars, kinds: kinds.sorted { $0.rawValue < $1.rawValue }.map(\.pluralTitle))
    }

    /// The hidden button's label where the header has no room for the whole one: "1 hidden", counting calendars and
    /// kinds alike.
    static func hiddenShort(calendars: Int, kinds: [CalendarHaloKind]) -> String {
        "\((calendars + kinds.count).formatted()) hidden"
    }

    /// "Week 50": the week of `day` by the calendar's own week rule (review N3).
    static func week(of day: Date, calendar: Calendar) -> String {
        "Week \(calendar.component(.weekOfYear, from: day))"
    }

    /// The columns at least half visible from `offset`, `count` of them.
    static func visibleColumns(offset: CGFloat, columnWidth: CGFloat, count: Int) -> ClosedRange<Int> {
        let first = Int((offset / max(1, columnWidth)).rounded(.toNearestOrAwayFromZero))
        return first...(first + max(1, count) - 1)
    }
}

extension CalendarHaloKind {
    /// The kind's name as the sidebar's Halo group and the hidden button say it.
    nonisolated var pluralTitle: String {
        switch self {
        case .meeting: "Meetings"
        case .recording: "Recordings"
        case .dictation: "Dictations"
        }
    }
}

/// The items of the header in visual order (improve-timeline D12's order, D3): the period group, the title, then
/// trailing the hidden button, the time zone menu and the view segments. The view draws from this list, so the
/// VoiceOver order is the visual order.
nonisolated enum CalendarHeaderItem: Hashable, Sendable {
    case previous, today, next, title, hidden, timeZone, views

    static func items(hiddenShown: Bool, timeZoneShown: Bool) -> [CalendarHeaderItem] {
        var items: [CalendarHeaderItem] = [.previous, .today, .next, .title]
        if hiddenShown { items.append(.hidden) }
        if timeZoneShown { items.append(.timeZone) }
        items.append(.views)
        return items
    }
}

extension CalendarViewKind {
    /// The segment's title and its tooltip naming both chords (D3, D20).
    var segmentTitle: String {
        switch self {
        case .day: "Day"
        case .week: "Week"
        case .month: "Month"
        case .year: "Year"
        }
    }

    var chordHelp: String {
        switch self {
        case .day: "Day, \u{2303}\u{2318}1 or D"
        case .week: "Week, \u{2303}\u{2318}2 or W"
        case .month: "Month, \u{2303}\u{2318}3 or M"
        case .year: "Year, \u{2303}\u{2318}4 or Y"
        }
    }
}

/// The Calendar header (D3): previous, Today and next as a fixed-width group; the period title in Archivo with a
/// small chevron, opening Go to Date; trailing, the hidden button when anything is hidden, the time zone menu when
/// Time zone support is on, and the Day, Week, Month, Year segments. Nothing leaves the column in a small window: the
/// hidden button and the title give up words first, then the segments turn into a menu (the layout priorities).
struct CalendarSectionHeader: View {
    /// The room the segments ask for, theirs and a week's title: with less, the views are a menu.
    static let segmentsRoom: CGFloat = 414

    @Bindable var section: CalendarSection
    @State private var titleAnchor = CalendarAnchor()
    @State private var hiddenAnchor = CalendarAnchor()
    @FocusState private var titleFocused: Bool
    @FocusState private var hiddenFocused: Bool
    @State private var mount = UUID()

    var body: some View {
        let items = CalendarHeaderItem.items(
            hiddenShown: section.hiddenLabel != nil || section.hiddenListRows != nil,
            timeZoneShown: section.settings.timeZoneSupport)
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
            HStack(spacing: HaloTokens.Spacing.sm) {
                ForEach(items, id: \.self) { item in
                    view(for: item)
                    if item == .title { Spacer(minLength: HaloTokens.Spacing.sm) }
                }
            }
            if let line = section.nowNext {
                CalendarNowNextLine(line: line) { section.jump(to: $0) }
            }
        }
        .padding(.horizontal, HaloTokens.Spacing.lg)
        .padding(.vertical, HaloTokens.Spacing.sm)
        .background(HaloTokens.Color.ground.color)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Calendar")
        .onAppear { [weak section] in
            // Weak here too: Xcode 27 rejects a weak capture below a closure that holds the section strongly.
            guard let section else { return }
            section.mountedHeader = mount
            section.activatePeriodTitle = { [weak section, titleAnchor, focus = $titleFocused] in
                section?.toggleGoToDate(below: titleAnchor.view) { focus.wrappedValue = true }
            }
            section.activateHiddenList = {
                [weak section, hiddenAnchor, title = $titleFocused, hidden = $hiddenFocused] in
                guard let section, let anchor = hiddenAnchor.view else { return }
                section.popovers.toggleHiddenList(below: anchor, in: section) { [weak section, weak anchor] in
                    if section?.hiddenLabel != nil && anchor?.window != nil {
                        hidden.wrappedValue = true
                    } else {
                        title.wrappedValue = true
                    }
                }
            }
        }
        .onDisappear {
            section.headerDisappeared(mount)
        }
        .onChange(of: section.model.period) { _, _ in section.dismissHiddenList() }
    }

    private func zoneMenu<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        Menu {
            ForEach(section.timeZoneChoices, id: \.identifier) { zone in
                Button(zone.localizedName(for: .generic, locale: .current) ?? zone.identifier) {
                    section.setDisplayZone(zone)
                }
            }
        } label: {
            label()
        }
        .controlSize(.small)
        .fixedSize()
    }

    @ViewBuilder private func view(for item: CalendarHeaderItem) -> some View {
        switch item {
        case .previous:
            Button {
                section.perform(.previousPeriod)
            } label: {
                Image(systemName: "chevron.left")
            }
            .buttonStyle(.borderless)
            .help("Previous \(section.model.period.view.segmentTitle)")
            .accessibilityLabel("Previous \(section.model.period.view.segmentTitle)")
        case .today:
            Button("Today") { section.today() }
                .controlSize(.small)
                .fixedSize()
                .help("Go to today")
        case .next:
            Button {
                section.perform(.nextPeriod)
            } label: {
                Image(systemName: "chevron.right")
            }
            .buttonStyle(.borderless)
            .help("Next \(section.model.period.view.segmentTitle)")
            .accessibilityLabel("Next \(section.model.period.view.segmentTitle)")
        case .title:
            Group {
                if let provider = section.datePicker as? SharedCalendarDatePickerProvider {
                    sharedPeriodTitle(provider)
                } else {
                    periodTitle
                }
            }
            .layoutPriority(2)
        case .hidden:
            let label = section.hiddenLabel
            Button {
                section.showHiddenList()
            } label: {
                // The short form where the title, the time zone and the segments leave too little room for the whole one.
                // It keeps its width, so the title gives way before this button is cut.
                ViewThatFits(in: .horizontal) {
                    Text(label ?? "Nothing hidden")
                    Text(section.hiddenShortLabel).fixedSize()
                }
            }
            .controlSize(.small)
            .focused($hiddenFocused)
            .background(CalendarAnchorView(anchor: hiddenAnchor))
            .help(label.map { "\($0). Choose which calendars show" } ?? "Choose which calendars show")
            .accessibilityLabel(label ?? "Nothing hidden")
            .layoutPriority(1)
        case .timeZone:
            let name =
                section.displayZone.localizedName(for: .shortGeneric, locale: .current)
                ?? section.displayZone.identifier
            ViewThatFits(in: .horizontal) {
                zoneMenu { Text(name) }
                zoneMenu { Image(systemName: "globe") }
            }
            .help("Time zone: \(name)")
            .accessibilityLabel("Time zone")
            .accessibilityValue(name)
        case .views:
            ViewThatFits(in: .horizontal) {
                viewPicker.pickerStyle(.segmented).frame(idealWidth: Self.segmentsRoom)
                viewPicker.pickerStyle(.menu)
            }
            .layoutPriority(3)
        }
    }

    private var viewPicker: some View {
        Picker("View", selection: Binding(get: { section.model.period.view }, set: { section.showView($0) })) {
            ForEach(CalendarViewKind.allCases, id: \.self) { kind in
                Text(kind.segmentTitle).tag(kind).help(kind.chordHelp)
            }
        }
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
    }

    private var periodTitle: some View {
        CalendarPeriodTitleButton(titles: section.titles, focus: $titleFocused) {
            section.activatePeriodTitle?()
        }
        .onKeyPress(.space, phases: .down) { _ in
            guard let activate = section.activatePeriodTitle else { return .ignored }
            activate()
            return .handled
        }
        .background(CalendarAnchorView(anchor: titleAnchor))
        .help("\(section.title). Go to Date")
        .accessibilityLabel(section.title)
        .accessibilityHint("Go to Date")
    }

    private func sharedPeriodTitle(_ provider: SharedCalendarDatePickerProvider) -> some View {
        @Bindable var provider = provider
        let events = section.datePickerEvents
        let calendar = section.calendar
        let now = section.now
        var context = DatePickerContext.system
        context.calendar = { calendar }
        context.now = { now }
        return periodTitle.datePickerPopover(
            isPresented: $provider.isGoToDateShown, state: $provider.state, context: context,
            marks: { CalendarSection.datePickerMarks(in: $0, events: events, calendar: calendar) },
            focus: $titleFocused, control: provider.control, restoreFocusAfterApply: section.model.period.view != .year,
            onApply: provider.apply)
    }
}

/// The period title (D3): Archivo with a small chevron, opening Go to Date. Keyboard focus draws the calendar's own
/// focus mark, a 2 pt `graphite` ring with rounded corners inside the title (as on blocks and "+N more"), never the
/// system's square ring (issue #201); the pointer steps the fill as the other header controls do (HOVER STATES).
/// It draws the first of `titles` that fits; the last one shrinks a little before it is cut.
struct CalendarPeriodTitleButton: View {
    static let ringWidth: CGFloat = 2

    let titles: [String]
    let focus: FocusState<Bool>.Binding
    let activate: () -> Void

    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HaloTokens.Radius.md, style: .continuous)
        Button(action: activate) {
            HStack(spacing: HaloTokens.Spacing.xs) {
                ViewThatFits(in: .horizontal) {
                    ForEach(titles.indices, id: \.self) { Text(titles[$0]) }
                }
                .font(HaloFonts.font(HaloTokens.Typography.titleEmpty).weight(.semibold))
                .foregroundStyle(HaloTokens.Color.ink.color)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(HaloTokens.Color.ink3.color)
            }
            .padding(.horizontal, HaloTokens.Spacing.sm)
            .padding(.vertical, Self.ringWidth)
            .background(hovered ? HaloTokens.Color.sidebarSelection.color : .clear, in: shape)
            .overlay {
                if focus.wrappedValue {
                    shape.strokeBorder(HaloTokens.Color.graphite.color, lineWidth: Self.ringWidth)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .focusable()
        .focusEffectDisabled()
        .focused(focus)
        .onHover { inside in
            withAnimation(reduceMotion ? nil : .easeOut(duration: inside ? 0.12 : 0.16)) { hovered = inside }
        }
    }
}

struct CalendarHiddenList: View {
    let section: CalendarSection
    @State private var keyboardNavigation = CalendarListKeyboardNavigation()

    /// Opaque, so the header's bold text never reads through the list (issue #201, `PopoverStyle`).
    static func background(_ fill: PopoverStyle.Fill) -> Color {
        if case .token(let token) = fill { token.color } else { .clear }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            Text(section.hiddenLabel ?? "Nothing hidden")
                .haloTextStyle(HaloTokens.Typography.callout)
                .accessibilityAddTraits(.isHeader)
            ScrollView { CalendarListView(section: section, keyboardNavigation: keyboardNavigation) }
            HStack(spacing: HaloTokens.Spacing.sm) {
                CalendarBannerButton(title: "Show All", enabled: section.hiddenLabel != nil) {
                    section.showAllCalendars()
                }
                if section.revealCalendarSidebar != nil {
                    CalendarBannerButton(title: "Show Calendar List") { section.showCalendarList() }
                }
            }
        }
        .padding(HaloTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Self.background(PopoverStyle(increaseContrast: false).hiddenCalendarsBackground))
        .onDisappear { keyboardNavigation.invalidate() }
    }
}

/// Holds the AppKit view a SwiftUI control draws in, so an `NSPopover` can anchor to it (Go to Date, D17).
@MainActor final class CalendarAnchor {
    weak var view: NSView?
}

struct CalendarAnchorView: NSViewRepresentable {
    static let identifier = NSUserInterfaceItemIdentifier("calendar-anchor")

    let anchor: CalendarAnchor

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.identifier = Self.identifier
        anchor.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        anchor.view = view
    }
}

/// The header's second line (U5): callout ink-2, wrapping at word boundaries, each event name a link-styled button
/// that goes to it. At most two lines, with the whole line in its tooltip: unbounded wrapping made the split view's
/// minimum detail height grow when it measured the column at a narrow width, pushing the window content off screen.
struct CalendarNowNextLine: View {
    static let maximumLines = 2

    let line: NowNext<OccurrenceKey>
    let jump: (OccurrenceKey) -> Void

    var body: some View {
        var text = AttributedString()
        var keys: [OccurrenceKey] = []
        for part in line.parts {
            switch part {
            case .text(let words):
                text += AttributedString(words)
            case .event(let key, let title):
                var name = AttributedString(title)
                name.link = URL(string: "halo-calendar-event:\(keys.count)")
                name.foregroundColor = HaloTokens.Color.ink.color
                keys.append(key)
                text += name
            }
        }
        return Text(text)
            .haloTextStyle(HaloTokens.Typography.callout)
            .foregroundStyle(HaloTokens.Color.ink2.color)
            .tint(HaloTokens.Color.ink.color)
            .lineLimit(Self.maximumLines)
            .truncationMode(.tail)
            .fixedSize(horizontal: false, vertical: true)
            .environment(
                \.openURL,
                OpenURLAction { url in
                    guard url.scheme == "halo-calendar-event", let index = Int(url.absoluteString.dropFirst(20)),
                        keys.indices.contains(index)
                    else { return .discarded }
                    jump(keys[index])
                    return .handled
                }
            )
            .help(line.text)
            .accessibilityLabel(line.text)
    }
}
