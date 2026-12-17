import Charts
import HaloCore
import SwiftUI

public struct GraphTimeStripBucket: Sendable {
    public let interval: DateInterval
    public let notes: Int
    public let meetings: Int

    public init(interval: DateInterval, notes: Int, meetings: Int) {
        self.interval = interval
        self.notes = notes
        self.meetings = meetings
    }
}

public struct GraphTimeStripView: View {
    private let extent: DateInterval
    private let calendar: Calendar
    private let now: Date
    private let buckets: [GraphTimeStripBucket]
    private let onPreview: (GraphTimeFilter?) -> Void
    private let onCommit: (GraphTimeFilter) -> Void
    private let committedRange: DateInterval?
    @State private var strip: GraphTimeStrip
    @State private var dragging = false
    @State private var cancelled = false
    @GestureState private var pointerActive = false
    @FocusState private var focus: TimeStripBrush.Handle?

    public init(
        filter: GraphTimeFilter, extent: DateInterval, calendar: Calendar, now: Date,
        buckets: [GraphTimeStripBucket], onPreview: @escaping (GraphTimeFilter?) -> Void,
        onCommit: @escaping (GraphTimeFilter) -> Void
    ) {
        let calendar = Calendar.gregorian(matching: calendar)
        self.calendar = calendar
        self.now = now
        self.buckets = buckets
        self.onPreview = onPreview
        self.onCommit = onCommit
        let mode: GraphTimeStrip.Mode
        let selection: DateInterval
        switch filter {
        case .during(let range):
            mode = .during
            committedRange = range
            selection = range ?? extent
        case .asOf(let end):
            mode = .asOf
            committedRange = nil
            let earlier = calendar.date(byAdding: .day, value: -1, to: end) ?? extent.start
            selection = DateInterval(start: min(extent.start, earlier), end: end)
        }
        self.extent = DateInterval(start: min(extent.start, selection.start), end: max(extent.end, selection.end))
        let brush = TimeStripBrush(selection: selection, calendar: calendar) { range in
            onCommit(mode == .during ? .during(range) : .asOf(range.end))
        }
        _strip = State(initialValue: GraphTimeStrip(mode: mode, brush: brush))
    }

    public var body: some View {
        HStack {
            Menu("Range") {
                ForEach(GraphTimePreset.allCases, id: \.self) { preset in
                    Button(title(preset)) {
                        cancel()
                        onCommit(.during(preset.interval(now: now, calendar: calendar)))
                    }
                }
            }.fixedSize()
            GeometryReader { geometry in
                let width = max(1, geometry.size.width)
                let start = position(strip.brush.displayed.start, width)
                let end = position(strip.brush.displayed.end, width)
                ZStack(alignment: .leading) {
                    histogram
                        .contentShape(Rectangle())
                        .gesture(drawRange(width: width), including: strip.mode == .during ? .all : .none)
                    if strip.mode == .during {
                        if committedRange != nil {
                            control(.window, "Move range", width)
                                .frame(width: max(1, end - start)).offset(x: start)
                        } else {
                            Rectangle()
                                .fill(HaloTokens.Color.graphite.color.opacity(0.15))
                                .frame(width: max(1, end - start)).offset(x: start)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                        control(.start, "Start", width)
                            .frame(width: 12).offset(x: max(0, start - 12))
                    }
                    control(.end, strip.mode == .during ? "End" : "As of", width)
                        .frame(width: 12).offset(x: min(width - 12, end))
                }
            }.padding(.horizontal, 12)
            HStack {
                Text("Preview")
                Button("Apply") { apply() }.disabled(dragging)
                Button("Cancel") { cancel() }
            }
            .opacity(strip.isPreviewing ? 1 : 0)
            .disabled(!strip.isPreviewing)
            .accessibilityHidden(!strip.isPreviewing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(height: 64)
        .background(HaloTokens.Color.sunken.color)
        .tint(HaloTokens.Color.ink.color)
        .environment(\.timeZone, calendar.timeZone)
        .onChange(of: pointerActive) { _, active in
            if !active, dragging {
                cancel()
                dragging = false
                cancelled = false
            }
        }
    }

    private var histogram: some View {
        Chart(buckets, id: \.interval.start) { bucket in
            BarMark(
                xStart: .value("Start", bucket.interval.start), xEnd: .value("End", bucket.interval.end),
                y: .value("Evidence", bucket.notes + bucket.meetings)
            )
            .foregroundStyle(HaloTokens.Color.ink.color.opacity(0.45))
            .accessibilityLabel(Text(label(bucket.interval)))
            .accessibilityValue(Text("\(bucket.notes) note citations, \(bucket.meetings) meeting citations"))
        }
        .chartXScale(domain: extent.start...extent.end)
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
    }

    private func position(_ date: Date, _ width: CGFloat) -> CGFloat {
        width * min(1, max(0, date.timeIntervalSince(extent.start) / max(1, extent.duration)))
    }

    private func label(_ interval: DateInterval) -> String {
        let style = Date.FormatStyle(date: .abbreviated, time: .standard, timeZone: calendar.timeZone)
        return interval.start.formatted(style) + " to " + interval.end.formatted(style)
    }

    private func control(_ handle: TimeStripBrush.Handle, _ name: String, _ width: CGFloat) -> some View {
        Rectangle()
            .fill(HaloTokens.Color.graphite.color.opacity(handle == .window ? 0.15 : 1))
            .contentShape(Rectangle())
            .focusable()
            .focused($focus, equals: handle)
            .accessibilityLabel(Text(name))
            .accessibilityValue(Text(label(strip.brush.displayed)))
            .accessibilityAdjustableAction { direction in
                nudge(handle, direction == .increment ? 1 : -1)
            }
            .onKeyPress(keys: [.leftArrow, .rightArrow, "[", "]", "{", "}"]) { press in
                let forward = [.rightArrow, "]", "}"].contains(press.key)
                let window = press.modifiers.contains(.shift) && strip.mode == .during
                nudge(window ? .window : handle, forward ? 1 : -1)
                return .handled
            }
            .onKeyPress(.escape) {
                cancel()
                return .handled
            }
            .onKeyPress(.return) {
                apply()
                return .handled
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .updating($pointerActive) { _, active, _ in active = true }
                    .onChanged { value in
                        guard !cancelled else { return }
                        if !dragging {
                            focus = handle
                            dragging = true
                            strip.brush.beginDrag(handle)
                        }
                        let anchor = handle == .end ? strip.brush.selection.end : strip.brush.selection.start
                        let translated = anchor.addingTimeInterval(value.translation.width / width * extent.duration)
                        strip.brush.previewDrag(by: daySteps(from: anchor, to: translated))
                        preview()
                    }
                    .onEnded { _ in
                        dragging = false
                        cancelled = false
                        strip.brush.finishDrag()
                        onPreview(nil)
                    })
    }

    private func daySteps(from start: Date, to proposed: Date) -> Int {
        let days = calendar.dateComponents([.day], from: start, to: proposed).day ?? 0
        let next = days + (proposed >= start ? 1 : -1)
        guard let near = calendar.date(byAdding: .day, value: days, to: start),
            let far = calendar.date(byAdding: .day, value: next, to: start)
        else { return days }
        return abs(proposed.timeIntervalSince(near)) <= abs(proposed.timeIntervalSince(far)) ? days : next
    }

    private func drawRange(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .updating($pointerActive) { _, active, _ in active = true }
            .onChanged { value in
                guard !cancelled else { return }
                dragging = true
                let start = day(at: value.startLocation.x, width: width)
                let end = day(at: value.location.x, width: width)
                let last = max(start.start, end.start)
                let range = DateInterval(
                    start: min(start.start, end.start), end: start.start == end.start ? end.end : last)
                strip.brush.previewDraw(range)
                preview()
            }
            .onEnded { _ in
                dragging = false
                cancelled = false
                apply()
            }
    }

    private func day(at x: CGFloat, width: CGFloat) -> DateInterval {
        let fraction = min(1, max(0, x / width))
        let date = extent.start.addingTimeInterval(fraction * extent.duration)
        return calendar.dateInterval(of: .day, for: date) ?? DateInterval(start: date, end: date)
    }

    private func nudge(_ handle: TimeStripBrush.Handle, _ days: Int) {
        strip.brush.nudge(handle, by: days)
        preview()
    }

    private func preview() {
        onPreview(strip.isPreviewing ? strip.canvasFilter(committedRange: committedRange) : nil)
    }

    private func apply() {
        guard !dragging else { return }
        strip.brush.applyKeyboard()
        onPreview(nil)
    }

    private func cancel() {
        cancelled = dragging
        strip.brush.cancel()
        onPreview(nil)
    }

    private func title(_ preset: GraphTimePreset) -> String {
        switch preset {
        case .last7Days: "7 days"
        case .last30Days: "30 days"
        case .last90Days: "90 days"
        case .year: "Year"
        case .all: "All"
        }
    }
}
