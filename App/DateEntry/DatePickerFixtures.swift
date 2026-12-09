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
                picker.hoveredDay = dates.date(12)
                picker.hoveredChip = .day(.tomorrow)
            case .focus:
                picker.focusedDay = dates.date(10)
                picker.hoveredDay = dates.date(11)
                picker.showsFixtureGridFocus = true
            }
            return window(width: 440, height: 200) {
                SinglePicker(dates: dates, picker: picker, timeZone: nil)
            }
        }

        private static func prepare(_ sample: Sample, in picker: inout DatePickerState) {
            switch sample {
            case .standard, .timeZone:
                break
            case .typed:
                picker.type("next fri 3pm")
            case .pending:
                picker.type("tomorrow")
                // Keep this edit unsettled while the snapshot runner waits for the glass.
                picker.type("tomorrow at", at: .now.advanced(by: .seconds(60)))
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
            window.title = "Date Picker"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: FixtureContent(content: content()))
            return window
        }

        struct FixtureContent<Content: View>: View {
            let content: Content

            var body: some View {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
            let mode: DatePickerState.Mode
            let optional: Bool
            let timeZone: TimeZone?
            @State private var value: Date?
            @State private(set) var picker: DatePickerState
            @State private var presented = true

            init(dates: FixtureDates, picker: DatePickerState, timeZone: TimeZone?) {
                self.dates = dates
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
                            "Due date", selection: $value, mode: mode, timeZone: timeZone, context: dates.context,
                            marks: dates.marks)
                    } else if let value = Binding($value) {
                        DateField(
                            "Date", selection: value, mode: mode, timeZone: timeZone, context: dates.context,
                            marks: dates.marks)
                    }
                }
                .datePickerPopover(isPresented: $presented, state: $picker, context: dates.context, marks: dates.marks)
                {
                    value = $0
                }
            }
        }
    }
#endif
