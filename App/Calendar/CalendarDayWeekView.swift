import AppKit
import HaloCore
import HaloUI
import SwiftUI

/// Day and Week on the continuous day strip (D4, D27): the pinned day header and all-day strip over the hours, the
/// fixed 56 pt gutter, and the columns placed by the strip's offset. The strip settles on whole days (or weeks) and
/// the section's period follows it.
struct CalendarDayWeekView: View {
    @Bindable var model: CalendarModel
    let settings: CalendarSettings
    let calendar: Calendar
    let now: Date
    let isFocused: Bool
    let isLive: Bool
    let scrollRequest: CalendarScrollRequest
    let beforeOpenEvent: () -> Void
    let popovers: CalendarPopoverCoordinator
    let openDay: (Date) -> Void
    let goToToday: (() -> Void)?
    let openPeriodPicker: (() -> Void)?
    let viewKey: ((String, Bool) -> Bool)?
    let zoom: ((Int) -> Void)?
    @State private var strip: CalendarStripState
    @State private var fadeOpacity: Double = 1

    init(
        model: CalendarModel, settings: CalendarSettings, calendar: Calendar, now: Date, isFocused: Bool,
        isLive: Bool = false,
        scrollRequest: CalendarScrollRequest = CalendarScrollRequest(minute: 0, id: 0),
        popovers: CalendarPopoverCoordinator = CalendarPopoverCoordinator(),
        openDay: @escaping (Date) -> Void = { _ in },
        goToToday: (() -> Void)? = nil,
        openPeriodPicker: (() -> Void)? = nil,
        viewKey: ((String, Bool) -> Bool)? = nil,
        zoom: ((Int) -> Void)? = nil,
        beforeOpenEvent: @escaping () -> Void = {}
    ) {
        self.model = model
        self.settings = settings
        self.calendar = calendar
        self.now = now
        self.isFocused = isFocused
        self.isLive = isLive
        self.scrollRequest = scrollRequest
        self.popovers = popovers
        self.openDay = openDay
        self.goToToday = goToToday
        self.openPeriodPicker = openPeriodPicker
        self.viewKey = viewKey
        self.zoom = zoom
        self.beforeOpenEvent = beforeOpenEvent
        _strip = State(
            initialValue: CalendarStripState(
                window: DayStripWindow(
                    around: model.period.interval.start,
                    weekdaysOnly: model.period.view == .week && settings.weekdaysOnly, calendar: calendar)))
    }

    private var periodColumns: Int {
        model.period.view == .day ? 1 : (settings.weekdaysOnly ? 5 : 7)
    }

    var body: some View {
        GeometryReader { proxy in
            let area = max(1, proxy.size.width - TimeGutterView.width)
            let columnWidth = area / CGFloat(periodColumns)
            let context = gridContext(columnWidth: columnWidth)
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 0) {
                    weekNumberCell(columnWidth: columnWidth)
                    CalendarDayHeaderView(context: context, strip: strip, allDayOpen: $model.allDayExpanded)
                }
                CalendarStripRepresentable(
                    model: model, strip: strip, context: context, settings: settings, calendar: calendar,
                    columnWidth: columnWidth, periodColumns: periodColumns, viewport: area,
                    scrollRequest: scrollRequest, goToToday: goToToday, viewKey: viewKey, zoom: zoom)
            }
            .opacity(fadeOpacity)
        }
        .onChange(of: strip.fades) {
            // Reduce Motion: the columns never slide; the new days fade in once (D27).
            fadeOpacity = 0
            withAnimation(.easeOut(duration: 0.12)) { fadeOpacity = 1 }
        }
        .onChange(of: model.period) { popovers.dismissOverflow() }
        .onChange(of: model.service.access) { popovers.dismissOverflow() }
        .onChange(of: strip.isMoving) { if strip.isMoving { popovers.dismissOverflow() } }
        .onDisappear { popovers.dismissOverflow() }
        .background(HaloTokens.Color.ground.color)
    }

    /// The cell above the gutter: "Week 50" for the first visible column with Show week numbers on (review N3).
    private func weekNumberCell(columnWidth: CGFloat) -> some View {
        let column = Int((strip.offset / max(1, columnWidth)).rounded())
        let day = strip.window.date(atColumn: column)
        return ZStack {
            if settings.showWeekNumbers {
                Text(CalendarHeaderText.week(of: day, calendar: calendar))
                    .haloTextStyle(HaloTokens.Typography.monoMeta)
                    .foregroundStyle(HaloTokens.Color.ink3.color)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .frame(width: TimeGutterView.width, height: CalendarDayHeaderView.dayRowHeight)
    }

    private func gridContext(columnWidth: CGFloat) -> CalendarGridContext {
        let days = strip.realizedDays
        let grid = CalendarWeekGrid(
            days: days, occurrences: Array(model.occurrences.values), calendar: calendar, settings: settings,
            dayWidth: max(1, columnWidth - 8), allDayOpen: model.allDayExpanded)
        return CalendarGridContext(
            grid: grid, model: model, selection: model.selection, isFocused: isFocused, now: now,
            isLive: isLive, increaseContrast: model.increaseContrast,
            select: { key in
                model.selection = key
                if key == nil { model.openPopover = nil }
            },
            openDay: openDay, popovers: popovers, beforeOpenEvent: beforeOpenEvent,
            blockMotion: model.blockMotion, motionGeneration: model.motionGeneration, reduceMotion: model.reduceMotion,
            goToToday: goToToday, openPeriodPicker: openPeriodPicker)
    }
}

/// Hosts `DayStripScrollView`: the gutter and the hours in its document, its offset written to the shared strip
/// state, and the section's period moved when the strip settles or an outside command moves the period.
struct CalendarStripRepresentable: NSViewRepresentable {
    let model: CalendarModel
    let strip: CalendarStripState
    let context: CalendarGridContext
    let settings: CalendarSettings
    let calendar: Calendar
    let columnWidth: CGFloat
    let periodColumns: Int
    let viewport: CGFloat
    let scrollRequest: CalendarScrollRequest
    var goToToday: (() -> Void)? = nil
    var viewKey: ((String, Bool) -> Bool)? = nil
    var zoom: ((Int) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> DayStripScrollView {
        let view = DayStripScrollView(frame: .zero)
        let host = NSHostingView(rootView: AnyView(EmptyView()))
        host.sizingOptions = []
        view.documentView = host
        let coordinator = context.coordinator
        coordinator.attach(to: model)
        view.onOffset = { [weak strip] offset in
            guard let strip else { return }
            strip.offset = offset
            coordinator.crossed(offset: offset, strip: strip)
        }
        view.onMoving = { [weak strip] moving in
            strip?.isMoving = moving
            if moving, coordinator.view?.isUserMoving == true || coordinator.model?.weekPopoverNavigation == nil {
                coordinator.model?.openPopover = nil
            }
            if !moving, let strip { coordinator.settled(strip: strip) }
        }
        view.onFade = { [weak strip] in strip?.fades += 1 }
        view.loadedOffsets = { [weak strip] in
            guard let strip else { return nil }
            return coordinator.loadedOffsets(strip: strip)
        }
        coordinator.view = view
        view.contentView.postsBoundsChangedNotifications = true
        coordinator.boundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: view.contentView, queue: .main
        ) { [weak coordinator] _ in
            MainActor.assumeIsolated { coordinator?.hoursScrolled() }
        }
        // The pinned all-day strip moves the hours viewport without moving a block in its hosting view.
        view.postsFrameChangedNotifications = true
        coordinator.frameObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: view, queue: .main
        ) { [weak coordinator] _ in
            Task { @MainActor in coordinator?.followWeekViewport() }
        }
        return view
    }

    static func dismantleNSView(_ view: DayStripScrollView, coordinator: Coordinator) {
        coordinator.detach()
    }

    func updateNSView(_ view: DayStripScrollView, context: Context) {
        // SwiftUI can update the outgoing strip before replacing it at the view's .id boundary.
        // Do not map the new destination through the old strip's days.
        guard context.coordinator.model === model,
            strip.window.weekdaysOnly == (model.period.view == .week && settings.weekdaysOnly),
            strip.window.calendar == calendar
        else { return }
        let coordinator = context.coordinator
        model.weekStrip = model.period.view == .week ? strip : nil
        coordinator.popovers = self.context.popovers
        view.goToToday = goToToday
        view.viewKey = viewKey
        view.zoom = zoom
        self.context.popovers.weekGrid = model.period.view == .week ? view : nil
        self.context.popovers.dayGrid = model.period.view == .day ? view : nil
        let beforeOpen = self.context.beforeOpenEvent
        let calendar = self.calendar
        let keys = CalendarGridKeyboard(
            model: model, strip: strip, settings: settings, calendar: calendar, now: self.context.now,
            periodColumns: periodColumns, popovers: self.context.popovers, view: view)
        view.gridKeys = keys
        if model.period.view == .week {
            self.context.popovers.neighbor = keys.neighbor
        }
        self.context.popovers.reveal = keys.reveal
        view.openSelection = { [weak model, weak popovers = self.context.popovers] in
            keys.open {
                guard let model, let popovers else { return false }
                if model.period.view == .day { return popovers.focusDayLedger(in: model) }
                return popovers.openSelectedWeekEvent(in: model, calendar: calendar, beforeOpen: beforeOpen)
            }
        }
        view.deleteSelection = { [weak model, weak popovers = self.context.popovers] in
            guard let model, let popovers, case .event(let key)? = model.selection,
                popovers.blockActions(for: key, in: model).contains(where: { $0.command == .deleteEvent })
            else { return false }
            popovers.performBlockAction(.deleteEvent, for: key, in: model)
            return true
        }
        coordinator.periodColumns = periodColumns
        coordinator.calendar = calendar
        let hourHeight = settings.hourHeight
        view.configuration = DayStripScrollView.Configuration(
            columnWidth: columnWidth,
            unit: DayStripSnap.unit(
                dayView: model.period.view == .day, swipeByWeek: settings.swipeByWeek, window: strip.window,
                firstWeekday: calendar.firstWeekday),
            maxColumns: DayStripSnap.maxColumns(weekdaysOnly: strip.window.weekdaysOnly), periodColumns: periodColumns,
            reduceMotion: model.reduceMotion)
        let layoutChanged = strip.columnWidth != columnWidth || strip.viewport != viewport
        strip.columnWidth = columnWidth
        strip.viewport = viewport
        if let host = view.documentView as? NSHostingView<AnyView> {
            host.rootView = AnyView(CalendarHoursDocument(context: self.context, strip: strip))
            let size = NSSize(width: max(1, view.contentSize.width), height: hourHeight * 24)
            if host.frame.size != size { host.frame = NSRect(origin: .zero, size: size) }
        }
        let todayPeriod = coordinator.pendingTodayPeriod(for: scrollRequest)
        coordinator.follow(
            period: todayPeriod ?? model.period, strip: strip, layoutChanged: layoutChanged,
            retargeting: todayPeriod != nil)
        coordinator.hourHeight = hourHeight
        coordinator.applyScrollAnchor(model.scrollAnchor, request: scrollRequest)
    }

    @MainActor final class Coordinator {
        weak var view: DayStripScrollView?
        private(set) weak var model: CalendarModel?
        weak var popovers: CalendarPopoverCoordinator?
        var periodColumns = 7
        var calendar = Calendar.current
        private var shownPeriod: CalendarPeriod?
        private var lastColumn: Int?
        private var applied: CalendarScrollRequest?
        var hourHeight = TimeGridLayout<String>.defaultHourHeight
        var boundsObserver: (any NSObjectProtocol)?
        var frameObserver: (any NSObjectProtocol)?

        func attach(to model: CalendarModel) {
            model.stripCoordinator?.detach()
            self.model = model
            model.stripCoordinator = self
        }

        func detach() {
            if let model, model.stripCoordinator === self {
                model.stripCoordinator = nil
                model.weekStrip = nil
            }
            model = nil
            if let view {
                view.onOffset = nil
                view.onMoving = nil
                view.onFade = nil
                view.loadedOffsets = nil
                view.openSelection = nil
                view.deleteSelection = nil
                view.gridKeys = nil
                view.goToToday = nil
                view.viewKey = nil
                view.zoom = nil
                view.jump(to: view.offset)
            }
            view = nil
            removeObservers()
        }

        /// The complete viewports in the contiguous loaded interval containing the current day. The one-day
        /// fetch padding on each edge is for floating and all-day projection, not for additional viewports.
        func loadedOffsets(strip: CalendarStripState) -> ClosedRange<CGFloat>? {
            guard let model, model.service.access == .fullAccess, !model.service.fetchFailed else { return nil }
            let width = strip.columnWidth
            let current = Int((strip.offset / width).rounded())
            let day = strip.window.date(atColumn: current)
            let here = CGFloat(current) * width
            let cache = model.service.cache
            let drawn = model.drawnInterval
            guard let start = cache.loadedStart(from: day), let end = cache.loadedEnd(from: day),
                let firstDay = calendar.date(byAdding: .day, value: 1, to: max(start, drawn.start)),
                let edge = calendar.date(byAdding: .day, value: -1, to: min(end, drawn.end))
            else { return here...here }
            var first = max(strip.window.columns.lowerBound, strip.window.column(of: firstDay))
            if strip.window.date(atColumn: first) < firstDay { first += 1 }
            var last = min(strip.window.columns.upperBound, strip.window.column(of: edge))
            while last >= first,
                (calendar.dateInterval(of: .day, for: strip.window.date(atColumn: last))?.end ?? .distantFuture) > edge
            {
                last -= 1
            }
            last -= periodColumns - 1
            guard first <= current, current <= last else { return here...here }
            return (CGFloat(first) * width)...(CGFloat(last) * width)
        }

        isolated deinit { removeObservers() }

        private func removeObservers() {
            if let boundsObserver { NotificationCenter.default.removeObserver(boundsObserver) }
            if let frameObserver { NotificationCenter.default.removeObserver(frameObserver) }
            boundsObserver = nil
            frameObserver = nil
        }

        /// The user scrolled the hours: the anchor keeps the minute at the top, so a reload, a view change or a
        /// period change keeps the place (D10).
        func hoursScrolled() {
            guard let view, let model, applied != nil else { return }
            followWeekViewport()
            let minute = Int((view.contentView.bounds.minY / max(1, hourHeight) * 60).rounded())
            if model.scrollAnchor.minute != minute { model.scrollAnchor.minute = minute }
        }

        func followWeekViewport() {
            guard let view, let model else { return }
            popovers?.followWeekViewport(in: view.contentView, model: model, calendar: calendar)
        }

        /// Puts the strip on the model's period: at once the first time, on a layout change or beyond the prefetch;
        /// else along the strip.
        func follow(
            period: CalendarPeriod, strip: CalendarStripState, layoutChanged: Bool, retargeting: Bool = false
        ) {
            guard let view else { return }
            let start = period.interval.start
            let needsRebase = !strip.window.contains(start)
            if needsRebase {
                strip.window = strip.window.rebased(around: start)
                lastColumn = nil
            }
            let column = strip.window.column(of: start)
            let target = CGFloat(column) * strip.columnWidth
            // Until a programmatic return settles, the model may still describe the last user settle.
            defer { shownPeriod = retargeting ? model?.period ?? period : period }
            if needsRebase {
                view.jump(to: target)
                strip.offset = target
                crossed(offset: target, strip: strip)
                strip.fades += 1
                return
            }
            if shownPeriod == nil || layoutChanged || shownPeriod?.view != period.view {
                view.jump(to: target)
                strip.offset = target
                lastColumn = column
                return
            }
            guard retargeting || shownPeriod != period else { return }
            if !retargeting && view.isMoving && view.settleTarget == target { return }
            let reference = retargeting ? view.offset : view.settleTarget ?? view.offset
            let current = Int((reference / strip.columnWidth).rounded())
            let distance = column - current
            guard distance != 0 || (retargeting && view.isMoving) else { return }
            let currentDay = strip.window.date(atColumn: current)
            let targetDay = strip.window.date(atColumn: column)
            let dayDistance = calendar.dateComponents([.day], from: currentDay, to: targetDay).day ?? distance
            if abs(dayDistance) > DayStripSnap.maxDays {
                view.jump(to: target)
                strip.offset = target
                strip.fades += 1
                if retargeting && model?.period != period { settled(strip: strip) }
            } else if retargeting {
                view.move(to: target)
            } else {
                view.move(byColumns: distance)
            }
        }

        /// Once per column the strip crosses: the strip position moves (the header's live title reads it).
        func crossed(offset: CGFloat, strip: CalendarStripState) {
            let column = Int((offset / max(1, strip.columnWidth)).rounded())
            guard column != lastColumn else { return }
            lastColumn = column
            model?.stripPosition = CalendarStripPosition(
                leadingDay: strip.window.date(atColumn: column),
                fraction: Double(offset / max(1, strip.columnWidth)) - Double(column))
            if view?.isUserMoving == true {
                model?.service.show(periodInterval(at: column, strip: strip), scale: .days)
            }
        }

        /// The strip stopped: the section's period becomes the days it shows.
        func settled(strip: CalendarStripState) {
            guard let model else { return }
            let column = Int((strip.offset / max(1, strip.columnWidth)).rounded())
            let period = CalendarPeriod(view: model.period.view, interval: periodInterval(at: column, strip: strip))
            model.stripPosition = CalendarStripPosition(leadingDay: strip.window.date(atColumn: column))
            shownPeriod = period
            model.show(period)
        }

        private func periodInterval(at column: Int, strip: CalendarStripState) -> DateInterval {
            CalendarWeekGrid.interval(
                of: (column..<(column + periodColumns)).map { strip.window.date(atColumn: $0) }, calendar: calendar)
        }

        /// A mounted strip consumes Today's destination once, without replaying it on a later remount.
        func pendingTodayPeriod(for request: CalendarScrollRequest) -> CalendarPeriod? {
            guard applied != nil, applied != request, request.stripPeriod?.view == model?.period.view else {
                return nil
            }
            return request.stripPeriod
        }

        /// Scrolls the hours to the anchor's minute when first shown, then to each new request's minute.
        func applyScrollAnchor(_ anchor: CalendarScrollAnchor, request: CalendarScrollRequest) {
            guard let view, applied != request else { return }
            let minute = applied == nil ? anchor.minute : request.minute
            applied = request
            let y = min(
                CGFloat(minute) / 60 * hourHeight,
                max(0, hourHeight * 24 - view.contentView.bounds.height))
            view.contentView.scroll(to: NSPoint(x: 0, y: y))
            view.reflectScrolledClipView(view.contentView)
            model?.scrollAnchor.minute = minute
        }
    }
}
