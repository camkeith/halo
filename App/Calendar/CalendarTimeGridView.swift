import AppKit
import HaloCore
import HaloUI
import SwiftUI

// Explicit keys: Xcode 27 rejects a closure stored through `@Entry` (closures are not comparable).
private enum CalendarBlockTransactionKey: EnvironmentKey {
    static var defaultValue: ((OccurrenceKey, Transaction, Bool) -> Void)? { nil }
}

private enum CalendarBlockLayoutKey: EnvironmentKey {
    static var defaultValue: ((OccurrenceKey, CGRect) -> Void)? { nil }
}

extension EnvironmentValues {
    var calendarBlockTransaction: ((OccurrenceKey, Transaction, Bool) -> Void)? {
        get { self[CalendarBlockTransactionKey.self] }
        set { self[CalendarBlockTransactionKey.self] = newValue }
    }
    var calendarBlockLayout: ((OccurrenceKey, CGRect) -> Void)? {
        get { self[CalendarBlockLayoutKey.self] }
        set { self[CalendarBlockLayoutKey.self] = newValue }
    }
}

/// The day strip's horizontal state (D27), shared by the hours, the day header and the all-day strip, so the three
/// move as one: the strip's window, its offset from column 0 and the column width.
@MainActor @Observable final class CalendarStripState {
    var window: DayStripWindow
    var offset: CGFloat = 0
    var columnWidth: CGFloat = 120
    /// The width the columns share, between the gutter and a scroll bar that is always shown.
    var viewport: CGFloat = 840
    /// What a scroll bar that is always shown takes beside the hours; 0 while bars show only when scrolling.
    var scrollBarWidth =
        NSScroller.preferredScrollerStyle == .legacy
        ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
    /// True while the strip moves sideways: hover pauses and popovers close.
    var isMoving = false
    /// Counts Reduce Motion fades; the columns fade once per change.
    var fades = 0

    init(window: DayStripWindow) {
        self.window = window
    }

    var realized: ClosedRange<Int> {
        window.realized(offset: offset, viewport: viewport, columnWidth: max(1, columnWidth))
    }

    var realizedDays: [Date] { realized.map { window.date(atColumn: $0) } }

    var visibleDays: [Date] {
        realized.compactMap { column in
            let leading = x(ofColumn: column)
            guard leading < viewport, leading + columnWidth > 0 else { return nil }
            return window.date(atColumn: column)
        }
    }

    /// The x of a realized column's leading edge, in the column area.
    func x(ofColumn column: Int) -> CGFloat { CGFloat(column) * columnWidth - offset }
}

/// Everything a grid view needs from the section, read once per body.
struct CalendarGridContext {
    var grid: CalendarWeekGrid
    var model: CalendarModel
    var selection: CalendarObjectKey?
    var isFocused: Bool
    var now: Date
    var isLive = false
    var increaseContrast: Bool
    var select: (CalendarObjectKey?) -> Void
    var openDay: (Date) -> Void
    var popovers: CalendarPopoverCoordinator
    var beforeOpenEvent: () -> Void
    // Capture motion with the layout, including across the NSHostingView document boundary.
    var blockMotion: [OccurrenceKey: CalendarBlockMotion] = [:]
    var motionGeneration = 0
    var reduceMotion = false
    var goToToday: (() -> Void)? = nil
    var openPeriodPicker: (() -> Void)? = nil
}

/// The fixed gutter and moving columns share one now-line projection in document coordinates (D6).
struct CalendarHoursDocument: View {
    let context: CalendarGridContext
    let strip: CalendarStripState

    var body: some View {
        let grid = context.grid
        let x = strip.x(ofColumn: strip.window.column(of: context.now))
        let line =
            x < strip.viewport && x + strip.columnWidth > 0
            ? NowLine(
                now: context.now, days: grid.days, calendar: grid.calendar, rules: CalendarGridRules.rules,
                hourHeight: grid.layout.hourHeight, isLive: context.isLive)
            : nil
        HStack(spacing: 0) {
            ZStack(alignment: .topTrailing) {
                TimeGutterView(
                    hourHeight: grid.layout.hourHeight, calendar: grid.calendar,
                    hiddenHours: line?.hiddenHours ?? [])
                if let line {
                    Text(line.pillText)
                        .haloTextStyle(HaloTokens.Typography.monoMeta)
                        .foregroundStyle(line.ink.color)
                        .fixedSize()
                        .padding(.horizontal, HaloTokens.Spacing.xs)
                        .frame(height: NowLine.pillHeight)
                        .background(line.knockout.color, in: Capsule())
                        .padding(.trailing, HaloTokens.Spacing.xs)
                        .offset(y: max(0, line.y - NowLine.pillHeight / 2))
                        .accessibilityLabel(line.accessibilityLabel)
                        .allowsHitTesting(false)
                }
            }
            CalendarHoursView(context: context, strip: strip, nowLine: line)
        }
    }
}

/// The hours of the realized days (D4): each column's grounds and rules, its blocks and "+N more" blocks, placed by
/// the strip's offset. Lives in the vertical scroll view's document, to the right of the fixed gutter.
struct CalendarHoursView: View {
    let context: CalendarGridContext
    let strip: CalendarStripState
    let nowLine: NowLine?

    var body: some View {
        let layout = context.grid.layout
        let titleSize = EventBlockFontMeasure.titleSize(forHourHeight: layout.hourHeight)
        ZStack(alignment: .topLeading) {
            ForEach(Array(context.grid.days.enumerated()), id: \.element) { index, day in
                let column = strip.window.column(of: day)
                CalendarDayColumnView(
                    context: context, strip: strip, dayIndex: index, titleSize: titleSize, width: strip.columnWidth,
                    height: layout.dayHeight, nowLine: nowLine
                )
                .offset(x: strip.x(ofColumn: column))
            }
        }
        // The least width is 0 here and in the header: columns and bars wider than the grid are cut, never widen it.
        .frame(
            minWidth: 0, maxWidth: .infinity, minHeight: layout.dayHeight, maxHeight: layout.dayHeight,
            alignment: .topLeading
        )
        .clipped()
    }
}

/// One day column on the hours grid.
struct CalendarDayColumnView: View {
    @Environment(\.calendarBlockTransaction) private var observeBlockTransaction
    @Environment(\.calendarBlockLayout) private var observeBlockLayout
    let context: CalendarGridContext
    var strip: CalendarStripState? = nil
    let dayIndex: Int
    let titleSize: CGFloat
    let width: CGFloat
    let height: CGFloat
    var nowLine: NowLine? = nil
    @State private var previousDay: TimedDay?
    @State private var departures: [Departure] = []
    /// The timed block or list row under the pointer. Cleared while the strip moves (issue #218).
    @State private var hoveredKey: OccurrenceKey?

    private struct TimedBlock: Equatable {
        let event: CalendarOccurrence
        let frame: CGRect
    }

    private struct TimedDay: Equatable {
        let generation: Int
        let blocks: [TimedBlock]
    }

    private struct Departure: Identifiable {
        let block: TimedBlock
        let generation: Int
        let animation: Animation
        var id: OccurrenceKey { block.event.key }
    }

    var body: some View {
        let grid = context.grid
        let day = grid.layout.days[dayIndex]
        let calendar = grid.calendar
        let stripMoving = strip?.isMoving ?? false
        let canDrawEvents = context.model.service.access == .fullAccess
        let hiddenCalendars = context.model.service.hiddenCalendarIDs
        let blocks =
            canDrawEvents
            ? day.blocks.compactMap { block in
                grid.occurrences[block.key].map { TimedBlock(event: $0, frame: block.frame) }
            } : []
        let timedDay = TimedDay(generation: context.motionGeneration, blocks: blocks)
        ZStack(alignment: .topLeading) {
            DayColumnGroundView(
                isToday: calendar.isDate(day.date, inSameDayAs: context.now), dayStart: grid.settings.dayStart,
                dayEnd: grid.settings.dayEnd, hourHeight: grid.layout.hourHeight
            )
            .overlay {
                CalendarEmptySlotTarget(
                    placeSlot: { y in
                        placeSlot(at: y, on: day.date, hourHeight: grid.layout.hourHeight, calendar: calendar)
                    }, goToToday: context.goToToday, openPeriodPicker: context.openPeriodPicker)
            }
            if context.model.selection == nil, context.model.focusedMore == nil, let slot = context.model.slotCursor,
                calendar.isDate(slot, inSameDayAs: day.date)
            {
                let y = CGFloat(CalendarTimeRules.wallClockMinute(of: slot, in: calendar)) / 60 * grid.layout.hourHeight
                Rectangle().fill(HaloTokens.Color.graphite.color)
                    .frame(width: max(0, width - 8), height: 2)
                    .offset(x: 4, y: y)
                    .accessibilityLabel("Selected time: \(CalendarTimeText.time(slot, calendar: calendar))")
                    .allowsHitTesting(false)
            }
            if context.model.service.skeletonDue, day.blocks.isEmpty, day.more.isEmpty {
                loadingBlocks(hourHeight: grid.layout.hourHeight)
            }
            if canDrawEvents {
                ForEach(departures.filter { !hiddenCalendars.contains($0.block.event.calendarID) }) { departure in
                    departingBlock(departure, calendar: calendar)
                }
            }
            ForEach(blocks, id: \.event.key) { block in
                timedBlock(block.event, frame: block.frame, calendar: calendar, stripMoving: stripMoving)
            }
            ForEach(day.more, id: \.hidden) { more in
                CalendarClusterListBlock(
                    more: more, day: day.date, context: context, canDrawEvents: canDrawEvents,
                    stripMoving: stripMoving, hoveredKey: hoveredKey,
                    nowMark: nowLine.flatMap { line in
                        line.column != dayIndex
                            ? nil
                            : (line.mark.lowerBound - more.frame.minY)...(line.mark.upperBound - more.frame.minY)
                    },
                    hover: { key, inside in setHover(key, inside: inside) }
                )
                .offset(x: more.frame.minX, y: more.frame.minY)
            }
            if grid.settings.haloKinds.contains(.dictation) {
                dictationLane(on: day.date, in: calendar)
            }
            if let nowLine { nowMarker(nowLine) }
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(calendar.dateText(day.date, .dateTime.weekday(.wide).month(.wide).day()))
        .onChange(of: timedDay, initial: true) {
            updateDepartures(for: timedDay, canDrawEvents: canDrawEvents, hiddenCalendars: hiddenCalendars)
        }
        .onChange(of: stripMoving) { _, moving in
            if moving { hoveredKey = nil }
        }
    }

    /// Soft hover fill while the pointer is inside and the strip is still. Movement clears it (issue #218).
    private func setHover(_ key: OccurrenceKey, inside: Bool) {
        let show = inside && strip?.isMoving != true
        guard show || hoveredKey == key else { return }
        let duration = show ? 0.12 : 0.16
        withAnimation(context.reduceMotion ? nil : .easeOut(duration: duration)) {
            hoveredKey = show ? key : nil
        }
    }

    private func placeSlot(at y: CGFloat, on day: Date, hourHeight: CGFloat, calendar: Calendar) {
        let minute = min(CalendarTimeRules.minutesPerDay - 1, max(0, Int(y / hourHeight * 60)))
        guard let slot = CalendarTimeRules.resolve(hour: minute / 60, minute: minute % 60, onDay: day, in: calendar)
        else { return }
        context.beforeOpenEvent()
        context.popovers.dismissGridPopovers()
        context.select(nil)
        context.model.slotCursor = slot
    }

    private func updateDepartures(for day: TimedDay, canDrawEvents: Bool, hiddenCalendars: Set<String>) {
        defer { previousDay = day }
        guard canDrawEvents else {
            departures = []
            return
        }
        let currentKeys = Set(day.blocks.map(\.event.key))
        departures.removeAll { currentKeys.contains($0.id) || hiddenCalendars.contains($0.block.event.calendarID) }
        guard let previousDay, previousDay.generation != day.generation else { return }
        // The live view and its anchor are removed immediately. Only the old face at its old frame fades out.
        for block in previousDay.blocks where !currentKeys.contains(block.event.key) {
            guard !hiddenCalendars.contains(block.event.calendarID),
                let motion = context.blockMotion[block.event.key], motion.change == .leave
            else { continue }
            departures.append(Departure(block: block, generation: day.generation, animation: motion.animation))
        }
    }

    private func departingBlock(_ departure: Departure, calendar: Calendar) -> some View {
        let block = departure.block
        return blockFace(block.event, size: block.frame.size, calendar: calendar)
            .offset(x: block.frame.minX, y: block.frame.minY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .modifier(
                CalendarTimedPresenceFade(
                    arriving: false, animation: departure.animation,
                    observe: { observeBlockTransaction?(departure.id, $0, true) },
                    completion: {
                        departures.removeAll { $0.id == departure.id && $0.generation == departure.generation }
                    }))
    }

    private func timedBlock(_ event: CalendarOccurrence, frame: CGRect, calendar: Calendar, stripMoving: Bool)
        -> some View
    {
        let motion = context.blockMotion[event.key]
        let move = motion?.change == .move ? motion : nil
        let fade = move?.fadesOnly == true ? move?.animation : nil
        let slide = move?.fadesOnly == false ? move?.animation : nil
        let arrives = previousDay.map { $0.generation != context.motionGeneration } == true && motion?.change == .arrive
        return blockFace(
            event, size: frame.size, calendar: calendar, hovered: !stripMoving && hoveredKey == event.key
        )
        .contentShape(Rectangle())
        .modifier(
            CalendarTimedEventInteraction(
                model: context.model, event: event, calendar: calendar, select: context.select,
                popovers: context.popovers, beforeOpen: context.beforeOpenEvent, stripMoving: stripMoving,
                hover: { inside in setHover(event.key, inside: inside) })
        )
        .offset(x: frame.minX, y: frame.minY)
        .modifier(
            CalendarTimedPresenceFade(
                arriving: true, animation: arrives ? motion?.animation : nil,
                observe: { observeBlockTransaction?(event.key, $0, true) })
        )
        .modifier(
            CalendarTimedMoveFade(
                generation: context.motionGeneration, animation: fade,
                observe: { observeBlockTransaction?(event.key, $0, true) })
        )
        .transaction(value: context.motionGeneration) { transaction in
            if let slide { transaction.animation = slide }
            observeBlockTransaction?(event.key, transaction, false)
        }
        .onChange(of: frame, initial: true) { observeBlockLayout?(event.key, frame) }
    }

    private func blockFace(_ event: CalendarOccurrence, size: CGSize, calendar: Calendar, hovered: Bool = false)
        -> some View
    {
        let showingDetail = context.model.openPopover == .event(event.key)
        return EventBlockView(
            content: CalendarBlockContent.content(event, calendar: calendar),
            state: CalendarBlockContent.state(
                event, now: context.now, selected: context.selection == .event(event.key) || showingDetail,
                focused: context.isFocused || showingDetail, hovered: hovered),
            swatch: CalendarBlockContent.swatch(event.color), size: size,
            titleSize: titleSize, increaseContrast: context.increaseContrast)
    }

    private func nowMarker(_ line: NowLine) -> some View {
        let isToday = line.column == dayIndex
        let ink = isToday ? line.ink.color : line.otherDays.color
        let y = line.y.rounded()
        let day = context.grid.layout.days[dayIndex]
        let crossed = (day.blocks.map(\.frame) + day.more.map(\.frame)).filter { $0.minY <= y + 1 && $0.maxY >= y - 1 }
        return Canvas { canvas, size in
            if isToday {
                for frame in crossed {
                    let knockout = CGRect(x: frame.minX, y: y - 1, width: frame.width, height: 3)
                    canvas.fill(Path(knockout), with: .color(line.knockout.color))
                }
            } else {
                // Another day's events are not happening now, so the faint rule never strikes through their words.
                var events = Path()
                for frame in crossed { events.addRect(frame) }
                canvas.clip(to: events, options: .inverse)
            }
            canvas.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(ink))
            if isToday {
                let dot = NowLine.dotSize
                canvas.fill(
                    Path(ellipseIn: CGRect(x: 0, y: y + (1 - dot) / 2, width: dot, height: dot)),
                    with: .color(ink))
            }
        }
        // The time is the gutter's pill only (D6, issue #201): a second label on the grid covered event text.
        .frame(width: width, height: height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func loadingBlocks(hourHeight: CGFloat) -> some View {
        ForEach([10, 14], id: \.self) { hour in
            RoundedRectangle(cornerRadius: HaloTokens.Radius.sm)
                .fill(HaloTokens.Color.sunken.color)
                .frame(width: max(0, width - 2 * HaloTokens.Spacing.sm), height: hourHeight * 0.75)
                .offset(x: HaloTokens.Spacing.xs, y: CGFloat(hour) * hourHeight + HaloTokens.Spacing.xs)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        }
    }

    private func dictationLane(on day: Date, in calendar: Calendar) -> some View {
        let dictations = context.model.haloItems.filter {
            $0.kind == .dictation && calendar.isDate($0.start, inSameDayAs: day)
        }
        let clusters = DictationCalendarSource.clusters(dictations, calendar: calendar)
        return ForEach(clusters, id: \.first?.id) { cluster in
            if let first = cluster.first, let last = cluster.last {
                let y =
                    CalendarTimeRules.wallClockMinute(of: first.start, in: calendar)
                    * context.grid.layout.hourHeight / 60
                let tooltip =
                    cluster.count == 1
                    ? first.title
                    : "\(cluster.count) dictations, \(CalendarTimeText.range(first.start, last.start, calendar: calendar))"
                let target = CalendarObjectKey.halo(.dictation, first.id)
                let isSelected = context.selection == target || context.model.openPopover == target
                let mark = Capsule()
                    .fill((isSelected ? HaloTokens.Color.graphite : HaloTokens.Color.ink3).color)
                    .frame(width: cluster.count == 1 ? 2 : 4, height: 8)
                    .frame(width: 6)
                    .help(tooltip)
                    .accessibilityLabel(tooltip)
                CalendarDictationTick(item: first, isCluster: cluster.count > 1, context: context) { mark }
                    .offset(x: width - 6, y: min(max(0, y - 4), height - 8))
            }
        }
    }
}

struct CalendarEmptySlotTarget: NSViewRepresentable {
    let placeSlot: (CGFloat) -> Void
    let goToToday: (() -> Void)?
    let openPeriodPicker: (() -> Void)?

    func makeNSView(context: Context) -> SlotView { SlotView() }

    func updateNSView(_ view: SlotView, context: Context) {
        view.placeSlot = placeSlot
        view.goToToday = goToToday
        view.openPeriodPicker = openPeriodPicker
    }

    final class SlotView: NSView {
        var placeSlot: ((CGFloat) -> Void)?
        var goToToday: (() -> Void)?
        var openPeriodPicker: (() -> Void)?
        override var isFlipped: Bool { true }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.modifierFlags.contains(.control) {
                if let menu = menu(for: event) { NSMenu.popUpContextMenu(menu, with: event, for: self) }
            } else {
                selectSlot(for: event)
            }
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            let menu = NSMenu()
            for command in CalendarEventActions.GridCommand.allCases where handler(for: command) != nil {
                let item = NSMenuItem(title: command.title, action: #selector(navigate(_:)), keyEquivalent: "")
                item.tag = command.rawValue
                item.target = self
                menu.addItem(item)
            }
            guard !menu.items.isEmpty, selectSlot(for: event) else { return nil }
            return menu
        }

        @discardableResult private func selectSlot(for event: NSEvent) -> Bool {
            let point = convert(event.locationInWindow, from: nil)
            guard bounds.contains(point), let placeSlot else { return false }
            placeSlot(point.y)
            return true
        }

        private func handler(for command: CalendarEventActions.GridCommand) -> (() -> Void)? {
            switch command {
            case .today: goToToday
            case .date: openPeriodPicker
            }
        }

        @objc private func navigate(_ sender: NSMenuItem) {
            guard let command = CalendarEventActions.GridCommand(rawValue: sender.tag) else { return }
            handler(for: command)?()
        }
    }
}

/// Fade the face in place. The removal completion releases the paint-only copy.
private struct CalendarTimedPresenceFade: ViewModifier {
    let arriving: Bool
    let animation: Animation?
    let observe: (Transaction) -> Void
    var completion: () -> Void = {}
    @State private var started = false

    func body(content: Content) -> some View {
        content.opacity(animation == nil && !started || started == arriving ? 1 : 0)
            .onAppear {
                guard !started, let animation else { return }
                withAnimation(animation, completionCriteria: .removed) {
                    started = true
                } completion: {
                    completion()
                }
                observe(Transaction(animation: animation))
            }
    }
}

/// Under Reduce Motion the block jumps to its new place and fades in, without replacing its hit target or anchor.
private struct CalendarTimedMoveFade: ViewModifier {
    let generation: Int
    let animation: Animation?
    let observe: (Transaction) -> Void
    @State private var step = 0.0

    func body(content: Content) -> some View {
        content.modifier(FadeStep(step: step)).onChange(of: generation) {
            guard let animation else { return }
            let transaction = Transaction(animation: animation)
            withTransaction(transaction) { step += 1 }
            observe(transaction)
        }
    }

    private struct FadeStep: ViewModifier, Animatable {
        var step: Double
        var animatableData: Double {
            get { step }
            set { step = newValue }
        }

        func body(content: Content) -> some View {
            let fraction = step - step.rounded(.down)
            return content.opacity(fraction == 0 ? 1 : fraction)
        }
    }
}

private struct CalendarDictationTick<Label: View>: View {
    let item: CalendarHaloItem
    let isCluster: Bool
    let context: CalendarGridContext
    @ViewBuilder let label: () -> Label
    @State private var anchor = CalendarAnchor()

    var body: some View {
        let target = CalendarObjectKey.halo(.dictation, item.id)
        Button {
            activate(target)
        } label: {
            label().contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay {
            if !isCluster, context.popovers.routesDictationActions {
                CalendarContextMenuAnchor(
                    anchor: anchor, identifier: "calendar-dictation-context-\(item.id)", getInfo: { activate(target) },
                    prepareMenu: {
                        context.beforeOpenEvent()
                        context.popovers.dismissEventImmediately()
                        context.select(target)
                        return context.popovers.dictationActions(for: item.id, in: context.model)
                    }, perform: { context.popovers.performDictationAction($0, id: item.id, in: context.model) })
            } else {
                CalendarAnchorView(anchor: anchor).opacity(0).allowsHitTesting(false)
            }
        }
        .onAppear { context.popovers.registerDictationAnchor(anchor, for: item.id) }
        .onChange(of: context.model.openPopover == target, initial: true) { _, shown in
            if shown { followMove() } else { context.popovers.dismissDictation(at: anchor.view) }
        }
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .global)
        } action: { _ in
            followMove()
        }
        .onChange(of: isCluster) { context.popovers.dismissDictation(at: anchor.view) }
        .onDisappear { context.popovers.unregisterDictationAnchor(anchor, for: item.id, in: context.model) }
    }

    private func followMove() {
        guard !isCluster, context.model.openPopover == .halo(.dictation, item.id) else { return }
        Task { @MainActor in
            guard let view = anchor.view else { return }
            context.popovers.followDictation(item.id, in: context.model, at: view)
        }
    }

    private func activate(_ target: CalendarObjectKey) {
        guard let view = anchor.view else { return }
        context.beforeOpenEvent()
        context.select(target)
        context.popovers.openDictation(item, in: context.model, calendar: context.grid.calendar, at: view)
    }
}

/// A dense cluster's list block (D28, issue #201): the events without a column as rows, each opening its event like
/// a block does (click, double click, context menu, Tab and Return, VoiceOver), then "+N more" for the rest only,
/// which opens the cluster's whole list.
private struct CalendarClusterListBlock: View {
    let more: TimeGridMore<OccurrenceKey>
    let day: Date
    let context: CalendarGridContext
    let canDrawEvents: Bool
    var stripMoving = false
    var hoveredKey: OccurrenceKey? = nil
    let nowMark: ClosedRange<CGFloat>?
    var hover: (OccurrenceKey, Bool) -> Void = { _, _ in }

    var body: some View {
        let calendar = context.grid.calendar
        ZStack(alignment: .topLeading) {
            CalendarListBlockGround(size: more.frame.size)
            if canDrawEvents {
                ForEach(Array(more.rows.enumerated()), id: \.element) { index, key in
                    if let event = context.grid.occurrences[key] {
                        let rowFrame = more.rowFrame(index)
                        let frame = rowFrame.insetBy(dx: min(2, rowFrame.width / 2), dy: 0)
                        row(event, size: frame.size, calendar: calendar)
                            .offset(x: frame.minX, y: frame.minY)
                    }
                }
            }
            if let label = more.label {
                let frame = more.labelFrame(nowMark: nowMark)
                CalendarClusterMoreButton(
                    more: more, label: label, size: frame.size, day: day, context: context,
                    nowMark: nowMark.map { ($0.lowerBound - frame.minY)...($0.upperBound - frame.minY) }
                )
                .offset(x: frame.minX, y: frame.minY)
            }
        }
        .frame(width: more.frame.width, height: more.frame.height, alignment: .topLeading)
    }

    private func row(_ event: CalendarOccurrence, size: CGSize, calendar: Calendar) -> some View {
        let content = CalendarBlockContent.content(event, calendar: calendar)
        let showingDetail = context.model.openPopover == .event(event.key)
        return CalendarListRowView(
            title: content.title, time: content.startTime, swatch: CalendarBlockContent.swatch(event.color),
            size: size, isSelected: context.selection == .event(event.key) || showingDetail,
            isFocused: context.isFocused || showingDetail, increaseContrast: context.increaseContrast,
            pointerHover: !stripMoving && hoveredKey == event.key
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(content.title), \(content.timeRange)")
        .accessibilityAddTraits(.isButton)
        .modifier(
            CalendarTimedEventInteraction(
                model: context.model, event: event, calendar: calendar, select: context.select,
                popovers: context.popovers, beforeOpen: context.beforeOpenEvent, stripMoving: stripMoving,
                hover: { inside in hover(event.key, inside) }))
    }
}

/// The "+N more" of a list block: opens the cluster overflow popover with every event of the cluster (D16).
private struct CalendarClusterMoreButton: View {
    let more: TimeGridMore<OccurrenceKey>
    let label: String
    let size: CGSize
    let day: Date
    let context: CalendarGridContext
    let nowMark: ClosedRange<CGFloat>?
    @State private var anchor = CalendarAnchor()
    @FocusState private var focused: Bool

    var body: some View {
        let calendar = context.grid.calendar
        let cluster = more.cluster.compactMap { context.grid.occurrences[$0] }
        if let bounds = calendar.dateInterval(of: .day, for: day),
            let start = cluster.map(\.start).min(), let end = cluster.map(\.end).max()
        {
            let span = CalendarTimeText.range(max(start, bounds.start), min(end, bounds.end), calendar: calendar)
            Button {
                open(span: span)
            } label: {
                CalendarMoreBlockView(
                    label: label, size: size,
                    isFocused: focused || context.model.focusedMore == more.overflow.first, nowMark: nowMark
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused($focused)
            .onKeyPress(.return) {
                open(span: span)
                return .handled
            }
            .accessibilityLabel("\(more.overflow.count) more events, \(span)")
            .background { CalendarAnchorView(anchor: anchor).allowsHitTesting(false) }
            .onChange(of: more.overflow, initial: true) {
                context.popovers.registerOverflow(hiding: more.overflow) { open(span: span) }
            }
        }
    }

    private func open(span: String) {
        guard let view = anchor.view else { return }
        context.beforeOpenEvent()
        context.popovers.openClusterOverflow(
            day: day, keys: more.cluster, span: span, model: context.model, calendar: context.grid.calendar,
            at: view, openDay: { [openDay = context.openDay, day] in openDay(day) })
    }
}

/// The pinned day header and all-day strip (D4), moving with the strip: each day's weekday and number (today's
/// number on a graphite disc), and the all-day bars with "+N more" per column and the open and close control.
struct CalendarDayHeaderView: View {
    static let dayRowHeight: CGFloat = 36
    static let allDayRowHeight: CGFloat = 22

    let context: CalendarGridContext
    let strip: CalendarStripState
    @Binding var allDayOpen: Bool
    @State private var hoveredAllDay: OccurrenceKey?

    /// The strip's rows as drawn: each as tall as its longest title needs to wrap, up to three lines (issue #201). A
    /// title wraps in the columns of its bar that are in view (`visible`; nil is all of them).
    static func allDayRows(grid: CalendarWeekGrid, columnWidth: CGFloat, visible: Range<Int>? = nil) -> AllDayRowHeights
    {
        AllDayRowHeights(
            grid.layout.allDay,
            barWidth: { bar in
                let columns = bar.firstColumn..<(bar.firstColumn + bar.columnCount)
                return CGFloat(max(1, columns.clamped(to: visible ?? columns).count)) * columnWidth - 2
            },
            title: { key in
                grid.occurrences[key].map { CalendarBlockContent.content($0, calendar: grid.calendar).title }
            },
            baseHeight: allDayRowHeight, measure: EventBlockFontMeasure(titleSize: HaloTokens.Typography.callout.size))
    }

    /// The part of a bar `width` wide at `barX` that is in view, for its title: a bar that began before the first
    /// visible day shows its name at the edge. Never less than one day, so a bar leaving the strip takes its name along.
    static func textSpan(barX: CGFloat, width: CGFloat, columnWidth: CGFloat, viewport: CGFloat) -> ClosedRange<CGFloat>
    {
        let day = max(1, columnWidth - 2)
        let start = min(max(0, -barX), max(0, width - day))
        return start...max(start + day, min(width, viewport - barX))
    }

    var body: some View {
        let grid = context.grid
        let allDay = grid.layout.allDay
        let calendar = grid.calendar
        // The days at least half in view, as the header's title counts them.
        let first = grid.days.firstIndex { strip.x(ofColumn: strip.window.column(of: $0)) >= -strip.columnWidth / 2 }
        let visible = first.map { $0..<($0 + max(1, Int((strip.viewport / max(1, strip.columnWidth)).rounded()))) }
        let rows = Self.allDayRows(grid: grid, columnWidth: strip.columnWidth, visible: visible)
        // The rule crosses the whole header; the days and their bars end where the hours do, before a scroll bar.
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topLeading) {
                ForEach(grid.days, id: \.self) { day in
                    dayTitle(day, calendar: calendar)
                        .frame(width: strip.columnWidth, height: Self.dayRowHeight)
                        .offset(x: strip.x(ofColumn: strip.window.column(of: day)))
                }
            }
            .frame(
                minWidth: 0, maxWidth: strip.viewport, minHeight: Self.dayRowHeight, maxHeight: Self.dayRowHeight,
                alignment: .leading
            )
            .clipped()
            if allDay.rowCount > 0 {
                ZStack(alignment: .topLeading) {
                    ForEach(allDay.segments, id: \.self) { segment in
                        allDayBar(segment, rows: rows)
                    }
                    ForEach(Array(grid.days.enumerated()), id: \.offset) { index, day in
                        if let label = allDay.moreLabel(column: index) {
                            Button(label) { allDayOpen = true }
                                .buttonStyle(.plain)
                                .haloTextStyle(HaloTokens.Typography.caption)
                                .foregroundStyle(HaloTokens.Color.ink2.color)
                                .frame(
                                    width: max(0, strip.columnWidth - 4),
                                    height: rows.height(ofRow: allDay.visibleRowCount - 1), alignment: .leading
                                )
                                .padding(.leading, HaloTokens.Spacing.xs)
                                .offset(
                                    x: strip.x(ofColumn: strip.window.column(of: day)),
                                    y: rows.offset(ofRow: allDay.visibleRowCount - 1))
                        }
                    }
                }
                .frame(
                    minWidth: 0, maxWidth: strip.viewport, minHeight: rows.total, maxHeight: rows.total,
                    alignment: .topLeading
                )
                .clipped()
                .overlay(alignment: .bottomTrailing) {
                    if allDay.canOpen && allDay.isOpen {
                        Button("Show Less") { allDayOpen = false }
                            .buttonStyle(.plain)
                            .haloTextStyle(HaloTokens.Typography.caption)
                            .foregroundStyle(HaloTokens.Color.ink2.color)
                            .padding(.trailing, HaloTokens.Spacing.sm)
                    }
                }
            }
            Rectangle().fill(HaloTokens.Color.rule.color).frame(height: 1)
        }
        .onChange(of: strip.isMoving) { _, moving in
            if moving { hoveredAllDay = nil }
        }
    }

    private func dayTitle(_ day: Date, calendar: Calendar) -> some View {
        let isToday = calendar.isDate(day, inSameDayAs: context.now)
        let number = calendar.component(.day, from: day)
        return HStack(spacing: HaloTokens.Spacing.xs) {
            Text(calendar.dateText(day, .dateTime.weekday(.abbreviated)))
                .haloTextStyle(HaloTokens.Typography.callout)
                .foregroundStyle(HaloTokens.Color.ink2.color)
            Text("\(number)")
                .haloTextStyle(HaloTokens.Typography.headline)
                .foregroundStyle(isToday ? HaloTokens.Color.onGraphite.color : HaloTokens.Color.ink.color)
                .frame(minWidth: 22, minHeight: 22)
                .background(isToday ? HaloTokens.Color.graphite.color : .clear, in: Circle())
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(calendar.dateText(day, .dateTime.weekday(.wide).month(.wide).day()))
    }

    @ViewBuilder private func allDayBar(
        _ segment: TimeGridAllDaySegment<OccurrenceKey>, rows: AllDayRowHeights
    ) -> some View {
        if let occurrence = context.grid.occurrences[segment.key], segment.firstColumn < context.grid.days.count {
            let day = context.grid.days[segment.firstColumn]
            let width = max(0, CGFloat(segment.columnCount) * strip.columnWidth - 2)
            let barX = strip.x(ofColumn: strip.window.column(of: day)) + 1
            let barHeight = rows.barHeight(ofRow: segment.row)
            let showingDetail = context.model.openPopover == .event(segment.key)
            let state = CalendarBlockContent.state(
                occurrence, now: context.now,
                selected: context.selection == .event(segment.key) || showingDetail,
                focused: context.isFocused || showingDetail,
                hovered: !strip.isMoving && hoveredAllDay == segment.key)
            EventBlockView(
                content: CalendarBlockContent.content(occurrence, calendar: context.grid.calendar),
                state: state,
                swatch: CalendarBlockContent.swatch(occurrence.color),
                size: CGSize(width: width, height: barHeight),
                titleSize: HaloTokens.Typography.callout.size, increaseContrast: context.increaseContrast,
                textSpan: Self.textSpan(
                    barX: barX, width: width, columnWidth: strip.columnWidth, viewport: strip.viewport)
            )
            .overlay(alignment: .topLeading) {
                let lastColumn = segment.firstColumn + segment.columnCount - 1
                ZStack(alignment: .topLeading) {
                    ForEach(segment.firstColumn...lastColumn, id: \.self) { index in
                        let segmentDay = context.grid.days[index]
                        let x = strip.x(ofColumn: strip.window.column(of: segmentDay))
                        let leading = max(0, x + (index == segment.firstColumn ? 1 : 0))
                        let trailing = min(strip.viewport, x + strip.columnWidth - (index == lastColumn ? 1 : 0))
                        if trailing > leading {
                            CalendarAllDayHitArea(event: occurrence, day: segmentDay, context: context, strip: strip) {
                                inside in
                                if inside && !strip.isMoving {
                                    hoveredAllDay = segment.key
                                } else if hoveredAllDay == segment.key {
                                    hoveredAllDay = nil
                                }
                            }
                            .id(segmentDay)
                            .frame(width: trailing - leading, height: barHeight)
                            .offset(x: leading - barX)
                        }
                    }
                }
                .frame(width: width, height: barHeight, alignment: .topLeading)
            }
            .offset(x: barX, y: rows.offset(ofRow: segment.row) + 1)
        }
    }
}

/// One interaction rect per visible day, over a single continuous bar face.
private struct CalendarAllDayHitArea: View {
    let event: CalendarOccurrence
    let day: Date
    let context: CalendarGridContext
    let strip: CalendarStripState
    let hover: (Bool) -> Void
    @State private var anchor = CalendarAnchor()

    var body: some View {
        CalendarEventPointerView(
            anchor: anchor, key: event.key, isMoving: strip.isMoving, hover: hover, activate: activate
        )
        .onAppear {
            if context.model.period.view == .week {
                context.popovers.registerWeekAllDayAnchor(anchor, for: event.key, on: day)
            }
        }
        .onDisappear {
            context.popovers.unregisterWeekAllDayAnchor(anchor, for: event.key, on: day)
            if context.model.service.access == .fullAccess, context.model.occurrences[event.key] != nil {
                context.popovers.dismissEvent(at: anchor.view)
            }
        }
        .onChange(of: context.model.openPopover == .event(event.key)) { _, shown in
            if !shown { context.popovers.dismissEvent(at: anchor.view) }
        }
    }

    private func activate(count: Int) {
        let model = context.model
        let target = CalendarObjectKey.event(event.key)
        let popovers = context.popovers
        guard !strip.isMoving, model.service.access == .fullAccess, let event = model.occurrences[event.key] else {
            return
        }
        context.select(target)
        if model.period.view == .day {
            if count == 2 { popovers.focusDayLedger(in: model) } else { popovers.returnFocusToDayGrid() }
            return
        }
        guard model.period.view == .week, let view = anchor.view else { return }
        if let grid = popovers.weekGrid { view.window?.makeFirstResponder(grid) }
        guard count == 1, model.openPopover != target, !popovers.dismissedByClick(on: target) else { return }
        context.beforeOpenEvent()
        popovers.openWeekEvent(event, in: model, calendar: context.grid.calendar, at: view)
    }
}

struct CalendarEventPointerView: NSViewRepresentable {
    let anchor: CalendarAnchor
    let key: OccurrenceKey
    var isMoving = false
    /// Clicks pass through to the SwiftUI control. The view still tracks the pointer for the hover fill.
    var passthrough = false
    /// When false, the context-menu anchor keeps the popover's positioning view.
    var claimsAnchor = true
    let hover: (Bool) -> Void
    let activate: (Int) -> Void

    func makeNSView(context: Context) -> HitView { HitView() }

    func updateNSView(_ view: HitView, context: Context) {
        if claimsAnchor { anchor.view = view }
        if view.key != key || isMoving { view.pressed = false }
        view.key = key
        view.isMoving = isMoving
        view.passthrough = passthrough
        view.hover = hover
        view.activate = activate
        if passthrough { view.setAccessibilityElement(false) }
    }

    final class HitView: NSView {
        var key: OccurrenceKey?
        var pressed = false
        var isMoving = false
        var passthrough = false
        var hover: ((Bool) -> Void)?
        var activate: ((Int) -> Void)?
        private var tracking: NSTrackingArea?

        override func hitTest(_ point: NSPoint) -> NSView? {
            passthrough ? nil : super.hitTest(point)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self, userInfo: nil)
            addTrackingArea(area)
            tracking = area
        }

        override func mouseEntered(with event: NSEvent) { hover?(!isMoving) }
        override func mouseExited(with event: NSEvent) { hover?(false) }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            pressed = !isMoving && !event.modifierFlags.contains(.control)
            if !pressed { super.mouseDown(with: event) }
        }

        override func mouseDragged(with event: NSEvent) {
            pressed = false
            super.mouseDragged(with: event)
        }

        override func scrollWheel(with event: NSEvent) {
            pressed = false
            super.scrollWheel(with: event)
        }

        override func mouseUp(with event: NSEvent) {
            defer { pressed = false }
            guard pressed, !isMoving, !event.modifierFlags.contains(.control),
                visibleRect.contains(convert(event.locationInWindow, from: nil))
            else { return }
            activate?(event.clickCount)
        }
    }
}
