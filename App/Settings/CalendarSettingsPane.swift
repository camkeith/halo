import AppKit
import HaloUI
import SwiftUI

/// Settings for the same Calendar section shown in the library window.
struct CalendarSettingsPane: View {
    let section: CalendarSection

    var body: some View {
        SettingsPane {
            Section("Show Calendar Events") {
                LabeledContent(accessDescription) {
                    accessAction
                }
            }
            Section("Working hours") {
                timeRow("Day starts at", \.dayStart)
                timeRow("Day ends at", \.dayEnd)
            }
            Section("Week") {
                choiceRow("Days per week", options: [("7", 7), ("5", 5)], key: \.daysPerWeek)
                choiceRow("Swipe moves by", options: [("Day", false), ("Week", true)], key: \.swipeByWeek)
                choiceRow("First day of week", options: firstWeekdayOptions, key: \.firstWeekday)
                CalendarSettingsCheckbox(title: "Show week numbers", isOn: binding(\.showWeekNumbers)).fixedSize()
                CalendarSettingsCheckbox(title: "Time zone support", isOn: binding(\.timeZoneSupport)).fixedSize()
            }
        }
    }

    private var firstWeekdayOptions: [(title: String, value: Int?)] {
        [("System", nil)] + section.calendar.weekdaySymbols.enumerated().map { ($0.element, $0.offset + 1) }
    }

    private var accessDescription: String {
        switch section.model.service.access {
        case .notDetermined: "See your calendar here. Halo shows your events next to your dictations."
        case .denied: "Halo can't see your calendar."
        case .restricted: "Calendar access is turned off on this Mac by its administrator."
        case .writeOnly: "Halo needs Full Access to show your events."
        case .fullAccess: "Halo has Full Access to show your events."
        }
    }

    @ViewBuilder private var accessAction: some View {
        if section.model.service.access == .notDetermined {
            CalendarBannerButton(title: "Show My Calendar", enabled: !section.requestingCalendarAccess) {
                Task { await section.requestCalendarAccess() }
            }
            .fixedSize()
        } else if section.offersCalendarAccessRecovery,
            case .shown(let help) = section.router.availability(.openCalendarAccessSettings)
        {
            CalendarBannerButton(title: "Open System Settings", help: help) {
                Task { await section.openCalendarAccessSettings() }
            }
            .fixedSize()
        }
    }

    private func binding<Value>(_ key: WritableKeyPath<CalendarSettings, Value>) -> Binding<Value> {
        Binding(
            get: { section.settings[keyPath: key] },
            set: { value in section.update { $0[keyPath: key] = value } })
    }

    private func timeRow(_ label: String, _ key: WritableKeyPath<CalendarSettings, Int>) -> some View {
        LabeledContent(label) {
            CalendarTimeField(label: label, minute: binding(key)).fixedSize()
        }
    }

    private func choiceRow<Value: Equatable>(
        _ label: String, options: [(title: String, value: Value)], key: WritableKeyPath<CalendarSettings, Value>
    ) -> some View {
        LabeledContent(label) {
            CalendarChoiceField(label: label, options: options, selection: binding(key)).fixedSize()
        }
    }
}

private struct CalendarSettingsCheckbox: NSViewRepresentable {
    let title: String
    @Binding var isOn: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSButton {
        NSButton(checkboxWithTitle: title, target: context.coordinator, action: #selector(Coordinator.commit(_:)))
    }

    func updateNSView(_ button: NSButton, context: Context) {
        let binding = $isOn
        context.coordinator.onChange = { binding.wrappedValue = $0 }
        button.state = isOn ? .on : .off
    }

    final class Coordinator: NSObject {
        var onChange: (Bool) -> Void = { _ in }

        @objc func commit(_ button: NSButton) {
            onChange(button.state == .on)
        }
    }
}

private struct CalendarChoiceField<Value: Equatable>: NSViewRepresentable {
    let label: String
    let options: [(title: String, value: Value)]
    @Binding var selection: Value

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.addItems(withTitles: options.map(\.title))
        button.setAccessibilityLabel(label)
        button.target = context.coordinator
        button.action = #selector(Coordinator.commit(_:))
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        let binding = $selection
        context.coordinator.onChange = { index in
            guard options.indices.contains(index) else { return }
            binding.wrappedValue = options[index].value
        }
        button.selectItem(at: options.firstIndex { $0.value == selection } ?? -1)
    }

    final class Coordinator: NSObject {
        var onChange: (Int) -> Void = { _ in }

        @objc func commit(_ button: NSPopUpButton) {
            onChange(button.indexOfSelectedItem)
        }
    }
}

/// D21's interim typed field and stepper. Use a fixed 24-hour day so DST cannot skip or repeat a value.
private struct CalendarTimeField: NSViewRepresentable {
    let label: String
    @Binding var minute: Int

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSDatePicker {
        let picker = NSDatePicker()
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = .hourMinute
        picker.isContinuous = true
        picker.timeZone = .gmt
        picker.minDate = Date(timeIntervalSinceReferenceDate: 0)
        picker.maxDate = Date(timeIntervalSinceReferenceDate: 1439 * 60)
        picker.setAccessibilityLabel(label)
        picker.target = context.coordinator
        picker.action = #selector(Coordinator.commit(_:))
        return picker
    }

    func updateNSView(_ picker: NSDatePicker, context: Context) {
        let binding = $minute
        context.coordinator.onChange = { binding.wrappedValue = $0 }
        let date = Date(timeIntervalSinceReferenceDate: Double(minute) * 60)
        if picker.dateValue != date { picker.dateValue = date }
    }

    final class Coordinator: NSObject {
        var onChange: (Int) -> Void = { _ in }

        @objc func commit(_ picker: NSDatePicker) {
            onChange(Int(picker.dateValue.timeIntervalSinceReferenceDate / 60))
        }
    }
}
