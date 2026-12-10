#if DEBUG
    import AppKit
    @_spi(DatePickerSnapshots) import HaloUI
    import SwiftUI

    @MainActor
    enum DatePickerFixtures {
        enum Sample: Equatable {
            case standard, typed, pending, unreadable, rolled, timeOnly, timeZone, timeError
        }

        enum GridSample {
            case fourRows, sixRows, hover, focus
        }

        enum RangeSample {
            case dragging, acrossMonths, typed, unreadable
        }

        static func fields() -> NSWindow {
            let dates = FixtureDates()
            let pacific = TimeZone(identifier: "America/Los_Angeles")!
            return window(width: 420, height: 460) {
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                    DateField("Due date", selection: .constant(nil), context: dates.context)
                    DateField(
                        "Today", selection: .constant(dates.date(7, hour: 14, minute: 30)), context: dates.context)
                    DateField("Tomorrow", selection: .constant(dates.date(8, hour: 9)), context: dates.context)
                    DateField(
                        "Past date", selection: .constant(dates.date(4, year: 2025)), mode: .date,
                        context: dates.context)
                    DateField(
                        "Pacific time", selection: .constant(dates.date(7, hour: 14, minute: 30)), timeZone: pacific,
                        context: dates.context)
                    DateField(
                        "Hovered date", selection: .constant(dates.date(9)), mode: .date, context: dates.context,
                        isHovered: true)
                    DateField(
                        "Focused date", selection: .constant(dates.date(10)), mode: .date, context: dates.context,
                        isFocused: true)
                    DateField(
                        "Disabled date", selection: .constant(dates.date(11)), mode: .date, isDisabled: true,
                        context: dates.context)
                    DateField(
                        "Invalid date", selection: .constant(dates.date(12)), mode: .date, isInvalid: true,
                        context: dates.context)
                    DateField(
                        "Wrapped date", selection: .constant(dates.date(4, year: 2025, hour: 14, minute: 30)),
                        timeZone: pacific, context: dates.context
                    )
                    .frame(width: 156)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }

        static func single(
            mode: DatePickerState.Mode = .dateAndTime, twentyFourHour: Bool = false,
            optional: Bool = false, empty: Bool = false, sample: Sample = .standard
        ) -> NSWindow {
            let dates = FixtureDates(twentyFourHour: twentyFourHour)
            let value = empty ? nil : dates.date(sample == .timeOnly ? 11 : 9, hour: 14, minute: 30)
            let zone = sample == .timeZone ? TimeZone(identifier: "America/Los_Angeles")! : nil
            var picker = DatePickerState(
                mode: mode, value: value, timeZone: zone, isOptional: optional, now: dates.now, calendar: dates.calendar
            )
            prepare(sample, in: &picker)
            return window(width: 440, height: 200) {
                SinglePicker(dates: dates, picker: picker, timeZone: zone)
            }
        }

        static func grid(_ sample: GridSample) -> NSWindow {
            let dates = FixtureDates()
            let month =
                switch sample {
                case .fourRows: 2
                case .sixRows: 8
                case .hover, .focus: 12
                }
            var picker = DatePickerState(
                mode: .date, value: dates.date(9, month: month), now: dates.now, calendar: dates.calendar)
            switch sample {
            case .fourRows, .sixRows:
                break
            case .hover:
                picker.locksFixtureHover = true
                picker.hoveredDay = dates.date(12)
                picker.hoveredChip = .day(.tomorrow)
            case .focus:
                picker.locksFixtureHover = true
                picker.focusedDay = dates.date(10)
                picker.hoveredDay = dates.date(11)
                picker.showsFixtureGridFocus = true
            }
            return window(width: 440, height: 200) {
                SinglePicker(dates: dates, picker: picker, timeZone: nil)
            }
        }

        static func contrast() -> NSWindow {
            let dates = FixtureDates()
            let context = DatePickerContext.fixed(now: dates.now, calendar: dates.calendar, increaseContrast: true)
            var picker = DatePickerState(
                mode: .date, value: dates.date(9), now: dates.now, calendar: dates.calendar)
            // Add a pending preview without replacing the selected day or the contrast boundaries.
            picker.type("Dec 9")
            picker.type("Dec 9 at")
            picker.holdFixturePreview()
            picker.locksFixtureHover = true
            picker.hoveredDay = dates.date(12)
            picker.hoveredChip = .day(.tomorrow)
            return window(width: 440, height: 200) {
                SinglePicker(dates: dates, picker: picker, timeZone: nil, context: context)
            }
        }

        static func rangeContrast() -> NSWindow {
            let dates = FixtureDates()
            let context = DatePickerContext.fixed(now: dates.now, calendar: dates.calendar, increaseContrast: true)
            let range = DateInterval(start: dates.date(2), end: dates.date(6))
            var picker = DatePickerState(range: range, now: dates.now, calendar: dates.calendar)
            picker.locksFixtureHover = true
            picker.hoveredDay = dates.date(4)
            return window(width: 440, height: 200) {
                RangePicker(dates: dates, picker: picker, context: context)
            }
        }

        static func range(_ sample: RangeSample) -> NSWindow {
            let dates = FixtureDates()
            let opening =
                switch sample {
                case .acrossMonths: DateInterval(start: dates.date(28, month: 11), end: dates.date(4))
                default: DateInterval(start: dates.date(9), end: dates.date(12))
                }
            var picker = DatePickerState(range: opening, now: dates.now, calendar: dates.calendar)
            switch sample {
            case .dragging:
                picker.beginDrag(at: dates.date(9))
                picker.drag(to: dates.date(13))
            case .acrossMonths:
                picker.page(by: -1)
            case .typed:
                picker.type("Dec 1 to 7")
            case .unreadable:
                let now = ContinuousClock.now
                picker.type("blue moon", at: now.advanced(by: .zero - DatePickerState.settleDelay))
                picker.settle(at: now)
            }
            return window(width: 440, height: 200) {
                RangePicker(dates: dates, picker: picker, context: dates.context)
            }
        }

        enum Placement {
            case bottom, right, left

            var alignment: Alignment {
                switch self {
                case .bottom: .bottom
                case .right: .trailing
                case .left: .leading
                }
            }
        }

        static func edge(_ placement: Placement) -> NSWindow {
            let dates = FixtureDates()
            let picker = DatePickerState(
                mode: .dateAndTime, value: dates.date(9, hour: 14, minute: 30), now: dates.now,
                calendar: dates.calendar)
            let window = EdgeWindow(placement: placement)
            configure(window)
            window.contentView = NSHostingView(
                rootView: FixtureContent(
                    content: SinglePicker(dates: dates, picker: picker, timeZone: nil), alignment: placement.alignment))
            return window
        }

        static func nested() -> NSWindow {
            let window = NestedWindow(
                contentRect: CGRect(x: 0, y: 0, width: 440, height: 200),
                styleMask: [.titled, .closable], backing: .buffered, defer: true)
            configure(window)
            window.installAnchor()
            return window
        }

        private static func prepare(_ sample: Sample, in picker: inout DatePickerState) {
            switch sample {
            case .standard, .timeZone:
                break
            case .typed:
                picker.type("next fri 3pm")
            case .pending:
                picker.type("tomorrow")
                picker.type("tomorrow at")
                picker.holdFixturePreview()
            case .unreadable:
                let now = ContinuousClock.now
                picker.type("blue moon", at: now.advanced(by: .zero - DatePickerState.settleDelay))
                picker.settle(at: now)
            case .rolled:
                picker.type("6")
            case .timeOnly:
                picker.type("3pm")
            case .timeError:
                picker.timeText = "25:99"
                picker.commitTimeText()
            }
        }

        private static func window<Content: View>(
            width: CGFloat, height: CGFloat, @ViewBuilder content: () -> Content
        ) -> NSWindow {
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: width, height: height),
                styleMask: [.titled, .closable], backing: .buffered, defer: true)
            configure(window)
            window.contentView = NSHostingView(rootView: FixtureContent(content: content()))
            return window
        }

        private static func configure(_ window: NSWindow) {
            window.title = "Date Picker"
            window.isReleasedWhenClosed = false
        }

        private final class EdgeWindow: NSWindow, SnapshotPlacement {
            let placement: Placement

            init(placement: Placement) {
                self.placement = placement
                super.init(
                    contentRect: CGRect(x: 0, y: 0, width: 360, height: 160),
                    styleMask: [.titled, .closable], backing: .buffered, defer: true)
            }

            func place(on screen: NSScreen) {
                let visible = screen.visibleFrame
                let origin =
                    switch placement {
                    case .bottom: CGPoint(x: visible.midX - frame.width / 2, y: visible.minY)
                    case .right: CGPoint(x: visible.maxX - frame.width, y: visible.midY - frame.height / 2)
                    case .left: CGPoint(x: visible.minX, y: visible.midY - frame.height / 2)
                    }
                setFrameOrigin(origin)
            }
        }

        private final class NestedWindow: NSWindow {
            private var anchor: NSButton?
            private var parentPopover: NSPopover?

            func installAnchor() {
                let button = NSButton(title: "Meeting details", target: self, action: #selector(showDetails))
                button.sizeToFit()
                button.setFrameOrigin(CGPoint(x: 24, y: 140))
                contentView?.addSubview(button)
                anchor = button
            }

            override func becomeKey() {
                super.becomeKey()
                Task { @MainActor [weak self] in self?.showDetails() }
            }

            @objc private func showDetails() {
                guard isKeyWindow, let anchor, parentPopover == nil else { return }
                let dates = FixtureDates()
                let picker = DatePickerState(
                    mode: .dateAndTime, value: dates.date(9, hour: 14, minute: 30), now: dates.now,
                    calendar: dates.calendar)
                let controller = NSHostingController(
                    rootView: FixtureContent(content: SinglePicker(dates: dates, picker: picker, timeZone: nil)))
                controller.sizingOptions = []
                let popover = NSPopover()
                popover.behavior = .transient
                popover.animates = false
                popover.contentViewController = controller
                popover.contentSize = NSSize(width: 280, height: 96)
                parentPopover = popover
                popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
                controller.view.window?.makeKey()
            }
        }

        struct FixtureContent<Content: View>: View {
            let content: Content
            var alignment: Alignment = .topLeading

            var body: some View {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
                    .padding(HaloTokens.Spacing.lg)
                    .background(HaloTokens.Color.ground.color)
            }
        }

        struct FixtureDates {
            let calendar: Calendar
            let now: Date

            init(twentyFourHour: Bool = false) {
                var calendar = Calendar(identifier: .gregorian)
                calendar.locale = Locale(identifier: twentyFourHour ? "en_GB" : "en_US")
                calendar.timeZone = TimeZone(identifier: "America/New_York")!
                calendar.firstWeekday = twentyFourHour ? 2 : 1
                self.calendar = calendar
                now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 18, minute: 44))!
            }

            var context: DatePickerContext { .fixed(now: now, calendar: calendar) }

            func date(_ day: Int, month: Int = 12, year: Int = 2026, hour: Int = 0, minute: Int = 0) -> Date {
                calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
            }

            func marks(in interval: DateInterval) -> Set<Date> {
                Set([date(3), date(7), date(9), date(12)].filter { $0 >= interval.start && $0 < interval.end })
            }
        }

        struct SinglePicker: View {
            let dates: FixtureDates
            let context: DatePickerContext
            let mode: DatePickerState.Mode
            let optional: Bool
            let timeZone: TimeZone?
            @State private var value: Date?
            @State private(set) var picker: DatePickerState
            @State private var presented = true

            init(
                dates: FixtureDates, picker: DatePickerState, timeZone: TimeZone?, context: DatePickerContext? = nil
            ) {
                self.dates = dates
                self.context = context ?? dates.context
                mode = picker.mode
                optional = picker.isOptional
                self.timeZone = timeZone
                _value = State(initialValue: picker.initialValue)
                _picker = State(initialValue: picker)
            }

            var body: some View {
                Group {
                    if optional {
                        DateField(
                            "Due date", selection: $value, mode: mode, timeZone: timeZone, context: context,
                            marks: dates.marks)
                    } else if let value = Binding($value) {
                        DateField(
                            "Date", selection: value, mode: mode, timeZone: timeZone, context: context,
                            marks: dates.marks)
                    }
                }
                .datePickerPopover(isPresented: $presented, state: $picker, context: context, marks: dates.marks) {
                    value = $0
                }
            }
        }

        struct RangePicker: View {
            let dates: FixtureDates
            let context: DatePickerContext
            @State private var range: DateInterval?
            @State private(set) var picker: DatePickerState
            @State private var presented = true

            init(dates: FixtureDates, picker: DatePickerState, context: DatePickerContext) {
                self.dates = dates
                self.context = context
                _range = State(initialValue: picker.range)
                _picker = State(initialValue: picker)
            }

            var body: some View {
                let title = range.map { DateEntryFormat.rangeText($0, calendar: dates.calendar, now: dates.now) }
                Button {
                    presented = true
                } label: {
                    Label(title ?? "Choose range", systemImage: "calendar")
                }
                .buttonStyle(HaloButtonStyle(.secondary))
                .dateRangePickerPopover(
                    isPresented: $presented, state: $picker, context: context, marks: dates.marks
                ) { range = $0 }
            }
        }
    }
#endif
