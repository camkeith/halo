#if DEBUG
    import AppKit
    import HaloUI
    import SwiftUI

    @MainActor
    enum DatePickerFixtures {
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
            optional: Bool = false, empty: Bool = false
        ) -> NSWindow {
            let dates = FixtureDates(twentyFourHour: twentyFourHour)
            return window(width: 440, height: 200) {
                SinglePicker(
                    dates: dates, mode: mode, value: empty ? nil : dates.date(9, hour: 14, minute: 30),
                    optional: optional)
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
            window.contentView = NSHostingView(
                rootView: content()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(HaloTokens.Spacing.lg)
                    .background(HaloTokens.Color.ground.color))
            return window
        }

        private struct FixtureDates {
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

            func date(_ day: Int, year: Int = 2026, hour: Int = 0, minute: Int = 0) -> Date {
                calendar.date(from: DateComponents(year: year, month: 12, day: day, hour: hour, minute: minute))!
            }

            func marks(in interval: DateInterval) -> Set<Date> {
                Set([date(3), date(7), date(9), date(12)].filter { $0 >= interval.start && $0 < interval.end })
            }
        }

        private struct SinglePicker: View {
            let dates: FixtureDates
            let mode: DatePickerState.Mode
            let optional: Bool
            @State private var value: Date?
            @State private var picker: DatePickerState
            @State private var presented = true

            init(dates: FixtureDates, mode: DatePickerState.Mode, value: Date?, optional: Bool) {
                self.dates = dates
                self.mode = mode
                self.optional = optional
                _value = State(initialValue: value)
                _picker = State(
                    initialValue: DatePickerState(
                        mode: mode, value: value, isOptional: optional, now: dates.now, calendar: dates.calendar))
            }

            var body: some View {
                Group {
                    if optional {
                        DateField("Due date", selection: $value, mode: mode, context: dates.context, marks: dates.marks)
                    } else if let value = Binding($value) {
                        DateField("Date", selection: value, mode: mode, context: dates.context, marks: dates.marks)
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
