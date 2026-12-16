import AppKit
import SwiftUI

/// The month grid (add-date-picker D8, D14): the month header with its arrows, the weekday initials and six rows of
/// days, drawn from a `MonthGridModel` and reporting clicks, drags, paging and hover through closures.
/// It knows nothing about Apply, so the calendar's mini month uses it without a picker state. Keyboard focus and
/// its keys belong to the owner, which passes `focusedDay` only while the grid has focus.
public struct DatePickerMonthGrid: View {
    public enum DragPhase: Sendable {
        case began, changed, ended
    }

    private let model: MonthGridModel
    private let compact: Bool
    private let select: @MainActor (Date, EventModifiers) -> Void
    private let drag: (@MainActor (DragPhase, Date) -> Void)?
    private let page: @MainActor (Int) -> Void
    private let hover: @MainActor (Date?) -> Void
    private let focus: FocusState<Bool>.Binding?
    private let onKey: ((KeyPress) -> KeyPress.Result)?

    /// The press day and the last day highlighted once the pointer has started a range drag.
    struct Press {
        let day: Date
        private var lastDragDay: Date?
        var moved: Bool { lastDragDay != nil }

        init(day: Date) { self.day = day }

        mutating func move(to day: Date) -> Bool {
            guard day != self.day || moved else { return false }
            lastDragDay = day
            return true
        }

        func release(over day: Date?) -> Date? {
            if let lastDragDay { return day ?? lastDragDay }
            return day == self.day ? self.day : nil
        }
    }

    @State private var press: Press?
    /// The month shown before the current one, for the direction of the month change.
    @State private var shownMonth: Date?

    /// `drag` nil turns dragging off (a press and release on a day is a click either way). With `focus` and `onKey`
    /// the days take keyboard focus (in the Tab loop like a text field, D7) and send their keys to the owner.
    public init(
        model: MonthGridModel, compact: Bool = false, select: @escaping @MainActor (Date, EventModifiers) -> Void,
        drag: (@MainActor (DragPhase, Date) -> Void)? = nil, page: @escaping @MainActor (Int) -> Void,
        hover: @escaping @MainActor (Date?) -> Void = { _ in }, focus: FocusState<Bool>.Binding? = nil,
        onKey: ((KeyPress) -> KeyPress.Result)? = nil
    ) {
        self.model = model
        self.compact = compact
        self.select = select
        self.drag = drag
        self.page = page
        self.hover = hover
        self.focus = focus
        self.onKey = onKey
    }

    private var colors: PickerColors { PickerColors(highContrast: model.increaseContrast) }
    private var month: Date { model.grid.interval.start }
    private var cellSize: CGSize {
        compact
            ? CGSize(width: 26, height: 25)
            : CGSize(width: DatePickerLayout.cellWidth, height: DatePickerLayout.cellHeight)
    }
    private var gridWidth: CGFloat { cellSize.width * CGFloat(DatePickerLayout.columns) }
    fileprivate static let focusRingBleed: CGFloat = 1

    public var body: some View {
        VStack(spacing: DatePickerLayout.gap) {
            header
            VStack(spacing: 0) {
                weekdays
                days
            }
        }
        .frame(width: gridWidth)
        .onChange(of: month) { _, new in shownMonth = new }
        .onAppear { shownMonth = month }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: HaloTokens.Spacing.xs) {
            Text(model.title)
                .haloTextStyle(HaloTokens.Typography.headline)
                .foregroundStyle(colors(HaloTokens.Color.ink))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, HaloTokens.Spacing.xs)
                .accessibilityAddTraits(.isHeader)
            monthButton(
                "chevron.left", label: DatePickerState.previousMonthLabel,
                help: DatePickerState.previousMonthHelp, by: -1)
            monthButton(
                "chevron.right", label: DatePickerState.nextMonthLabel,
                help: DatePickerState.nextMonthHelp, by: 1)
        }
        .frame(height: DatePickerLayout.headerHeight)
    }

    private func monthButton(_ symbol: String, label: String, help: String, by months: Int) -> some View {
        Button {
            page(months)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 16, height: 16)
        }
        .buttonStyle(
            PickerButtonStyle(
                foreground: HaloTokens.Color.ink2, horizontalPadding: HaloTokens.Spacing.xs + HaloTokens.Spacing.xxs,
                height: DatePickerLayout.headerHeight, highContrast: model.increaseContrast,
                reduceMotion: model.reduceMotion)
        )
        .help(help)
        .accessibilityLabel(label)
        .accessibilityIdentifier(months < 0 ? DatePickerIdentifier.previousMonth : DatePickerIdentifier.nextMonth)
    }

    // MARK: Weekdays

    private var weekdays: some View {
        HStack(spacing: 0) {
            ForEach(Array(model.weekdayInitials.enumerated()), id: \.offset) { _, initial in
                Text(initial)
                    .haloTextStyle(HaloTokens.Typography.caption)
                    .foregroundStyle(colors(HaloTokens.Color.ink))
                    .frame(width: cellSize.width)
            }
        }
        .frame(height: DatePickerLayout.weekdayHeight)
        .accessibilityHidden(true)
    }

    // MARK: Days

    private var days: some View {
        let motion = DatePickerMotion.monthChange(reduceMotion: model.reduceMotion)
        // Toward the direction of travel: a later month comes in from the right.
        let direction: CGFloat = (shownMonth.map { month < $0 } ?? false) ? -1 : 1
        return ZStack {
            VStack(spacing: 0) {
                ForEach(Array(model.rows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 0) {
                        ForEach(row) { day in
                            DayCell(model: model, day: day, size: cellSize, compact: compact, select: select)
                        }
                    }
                }
            }
            .id(month)
            .transition(
                .asymmetric(
                    insertion: .offset(x: motion.slide * direction).combined(with: .opacity), removal: .opacity))
        }
        .frame(width: gridWidth, height: cellSize.height * CGFloat(DatePickerLayout.rows), alignment: .top)
        // Let the outside focus stroke fit inside the month transition's clip without enlarging the hit area.
        .padding(Self.focusRingBleed)
        .clipped()
        .padding(-Self.focusRingBleed)
        .animation(motion.animation, value: month)
        .contentShape(Rectangle())
        .gesture(pressGesture)
        .onContinuousHover { phase in
            switch phase {
            case .active(let point): hover(day(at: point))
            case .ended: hover(nil)
            }
        }
        .gridKeys(focus: focus, onKey: onKey)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(model.title)
        .accessibilityIdentifier(DatePickerIdentifier.grid)
    }

    /// A press and release on one day is a click (with the Shift state); leaving the day turns it into a drag when
    /// `drag` is set.
    private var pressGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard let day = day(at: value.location) else { return }
                guard var current = press else {
                    press = Press(day: day)
                    return
                }
                let wasDragging = current.moved
                guard let drag, current.move(to: day) else { return }
                if !wasDragging { drag(.began, current.day) }
                press = current
                drag(.changed, day)
            }
            .onEnded { value in
                defer { press = nil }
                guard let current = press, let released = current.release(over: day(at: value.location)) else {
                    return
                }
                if current.moved, let drag {
                    drag(.ended, released)
                } else {
                    select(released, Self.modifiers())
                }
            }
    }

    private func day(at point: CGPoint) -> Date? {
        let column = Int((point.x / cellSize.width).rounded(.down))
        let row = Int((point.y / cellSize.height).rounded(.down))
        guard (0..<DatePickerLayout.columns).contains(column), (0..<DatePickerLayout.rows).contains(row) else {
            return nil
        }
        let index = row * DatePickerLayout.columns + column
        return model.grid.days.indices.contains(index) ? model.grid.days[index].date : nil
    }

    private static func modifiers() -> EventModifiers {
        var modifiers: EventModifiers = []
        let flags = NSEvent.modifierFlags
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.option) { modifiers.insert(.option) }
        return modifiers
    }
}

/// One day (D8): the band, the graphite end or selection, the today ring, the hover fill, the keyboard focus ring,
/// the number and the dot. One button element for VoiceOver (D14).
private struct DayCell: View {
    let model: MonthGridModel
    let day: CalendarDay
    let size: CGSize
    let compact: Bool
    let select: @MainActor (Date, EventModifiers) -> Void

    var body: some View {
        let colors = PickerColors(highContrast: model.increaseContrast)
        let position = model.position(of: day.date)
        let today = model.isToday(day.date)
        let graphite = position == .selected || model.isSelectionEnd(day.date) || (compact && today)
        let hovered = model.isHovered(day.date)
        let shape = RoundedRectangle(cornerRadius: HaloTokens.Radius.md, style: .continuous)
        let numberColor = graphite ? HaloTokens.Color.onGraphite : HaloTokens.Color.ink
        let dotColor = compact ? HaloTokens.Color.ink3 : HaloTokens.Color.ink2
        ZStack {
            band(position: position, colors: colors)
            if graphite {
                shape.fill(colors(HaloTokens.Color.graphite)).padding(2)
            } else if hovered {
                shape.fill(colors(HaloTokens.Color.sunken)).padding(2)
            }
            if compact && graphite && hovered {
                shape.inset(by: 2).strokeBorder(colors(HaloTokens.Color.onGraphite), lineWidth: 1).padding(2)
            } else if model.strokesFills && !graphite && hovered {
                shape.strokeBorder(colors(HaloTokens.Color.border), lineWidth: 1).padding(2)
            }
            if !compact && today {
                // An inset ring stays distinct from the fill and the outside keyboard focus ring.
                let ringColor = graphite ? HaloTokens.Color.onGraphite : HaloTokens.Color.graphite
                shape.inset(by: graphite ? 2 : 0)
                    .strokeBorder(colors(ringColor), lineWidth: model.todayRingWidth)
                    .padding(2)
            }
            if model.isFocused(day.date) {
                shape.strokeBorder(colors(HaloTokens.Color.graphite).opacity(0.5), lineWidth: 3)
                    .padding(-DatePickerMonthGrid.focusRingBleed)
            }
            VStack(spacing: 1) {
                Text("\(day.dayNumber)")
                    .haloTextStyle(compact ? HaloTokens.Typography.caption : HaloTokens.Typography.body)
                    .fontWeight(today ? .semibold : nil)
                    .foregroundStyle(colors(numberColor))
                Circle()
                    .fill(colors(graphite ? HaloTokens.Color.onGraphite : dotColor))
                    .frame(width: 3, height: 3)
                    .opacity(model.isMarked(day.date) ? 1 : 0)
            }
            .padding(.top, 3)
        }
        .frame(width: size.width, height: size.height)
        .quietHoverAnimation(hovered, reduceMotion: model.reduceMotion)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.accessibilityLabel(for: day.date))
        .accessibilityAddTraits(position == nil ? .isButton : [.isButton, .isSelected])
        .accessibilityAction { select(day.date, []) }
    }

    /// The `selection` band between the ends, one continuous shape across a row; with no graphite ends (the mini
    /// month's period) it is the whole selection.
    /// Under Increase Contrast the band's top and bottom edges are drawn in `border`, so the band reads as one
    /// bounded shape (D13).
    @ViewBuilder
    private func band(position: MonthGridModel.SelectionPosition?, colors: PickerColors) -> some View {
        switch position {
        case .inRange?:
            bandPiece(colors)
        case .start?:
            bandPiece(colors).padding(.leading, size.width / 2)
        case .end?:
            bandPiece(colors).padding(.trailing, size.width / 2)
        case .selected?, nil:
            EmptyView()
        }
    }

    private func bandPiece(_ colors: PickerColors) -> some View {
        Rectangle()
            .fill(colors(HaloTokens.Color.selection))
            .overlay {
                if model.strokesFills {
                    VStack(spacing: 0) {
                        Rectangle().fill(colors(HaloTokens.Color.border)).frame(height: 1)
                        Spacer(minLength: 0)
                        Rectangle().fill(colors(HaloTokens.Color.border)).frame(height: 1)
                    }
                }
            }
            .padding(.vertical, 2)
    }
}

extension View {
    /// The owner's keyboard focus and keys on the days; the grid draws its own ring on the focused day (D8).
    @ViewBuilder
    fileprivate func gridKeys(
        focus: FocusState<Bool>.Binding?, onKey: ((KeyPress) -> KeyPress.Result)?
    ) -> some View {
        if let focus, let onKey {
            focusable(interactions: .edit)
                .focused(focus)
                .focusEffectDisabled()
                .onKeyPress(phases: [.down, .repeat], action: onKey)
        } else {
            self
        }
    }
}
