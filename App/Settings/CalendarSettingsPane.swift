import AppKit
import HaloUI
import SwiftUI

/// Working hours are wall-clock minutes in whichever zone the calendar displays, not absolute instants.
struct CalendarSettingsPane: View {
    let section: CalendarSection

    var body: some View {
        SettingsPane {
            Section("Working hours") {
                timeRow("Day starts at", \.dayStart)
                timeRow("Day ends at", \.dayEnd)
            }
        }
    }

    private func timeRow(_ label: String, _ key: WritableKeyPath<CalendarSettings, Int>) -> some View {
        LabeledContent(label) {
            CalendarTimeField(
                label: label,
                minute: Binding(
                    get: { section.settings[keyPath: key] },
                    set: { minute in section.update { $0[keyPath: key] = minute } })
            )
            .fixedSize()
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
