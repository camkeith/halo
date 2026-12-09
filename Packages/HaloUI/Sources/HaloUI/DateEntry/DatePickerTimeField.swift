import AppKit
import SwiftUI

/// The time row of a `.dateAndTime` picker (add-date-picker D9): the time in the Mac's hour cycle, typed or
/// stepped by 5 minutes (Shift: an hour), the zone's short name only when it differs from the Mac's, and the error
/// line reserved under it so a message never resizes the popover.
struct DatePickerTimeField: View {
    @Binding var state: DatePickerState
    let focused: FocusState<Bool>.Binding
    let submit: @MainActor () -> Void
    /// After a typed time is committed, so a new error is announced.
    let committed: @MainActor () -> Void

    private var colors: PickerColors { PickerColors(highContrast: state.increaseContrast) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: HaloTokens.Spacing.sm) {
                Text("Time")
                    .haloTextStyle(HaloTokens.Typography.body)
                    .foregroundStyle(colors(HaloTokens.Color.ink2))
                    .accessibilityHidden(true)
                field
                steppers
                if let zone {
                    Text(zone)
                        .haloTextStyle(HaloTokens.Typography.callout)
                        .foregroundStyle(colors(HaloTokens.Color.ink2))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(zoneName(short: false) ?? zone)
                }
                Spacer(minLength: 0)
            }
            .frame(height: DatePickerLayout.timeRowHeight)
            InlineError(message: state.timeError, highContrast: state.increaseContrast)
                .frame(height: DatePickerLayout.timeErrorHeight, alignment: .topLeading)
        }
    }

    private var zone: String? { zoneName(short: true) }

    private func zoneName(short: Bool) -> String? {
        guard let value = state.value else { return nil }
        return DateEntryFormat.zoneName(state.timeZone, for: value, calendar: state.calendar, short: short)
    }

    private var field: some View {
        let shape = RoundedRectangle(cornerRadius: HaloTokens.Radius.md, style: .continuous)
        return TextField("Time", text: $state.timeText)
            .textFieldStyle(.plain)
            .labelsHidden()
            .haloTextStyle(HaloTokens.Typography.body)
            .foregroundStyle(colors(HaloTokens.Color.ink))
            .padding(.horizontal, HaloTokens.Spacing.sm)
            .frame(width: 96, height: DatePickerLayout.timeRowHeight)
            .background(colors(HaloTokens.Color.surface), in: shape)
            .overlay {
                shape.strokeBorder(
                    colors(state.timeError == nil ? HaloTokens.Color.border : HaloTokens.Color.error), lineWidth: 1)
            }
            .focused(focused)
            .onSubmit(submit)
            .onChange(of: focused.wrappedValue) { _, isFocused in
                if !isFocused { commit() }
            }
            .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                step(up: press.key == .upArrow, hour: press.modifiers.contains(.shift))
                return .handled
            }
            .accessibilityLabel("Time")
            .accessibilityIdentifier(DatePickerIdentifier.time)
    }

    private var steppers: some View {
        VStack(spacing: 0) {
            stepButton("chevron.up", label: DatePickerState.laterLabel, help: DatePickerState.laterHelp, up: true)
            stepButton(
                "chevron.down", label: DatePickerState.earlierLabel, help: DatePickerState.earlierHelp, up: false)
        }
    }

    private func stepButton(_ symbol: String, label: String, help: String, up: Bool) -> some View {
        Button {
            step(up: up, hour: NSEvent.modifierFlags.contains(.shift))
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .frame(width: 14, height: 12)
        }
        .buttonStyle(
            PickerButtonStyle(
                foreground: HaloTokens.Color.ink2, horizontalPadding: HaloTokens.Spacing.xxs,
                height: DatePickerLayout.timeRowHeight / 2, highContrast: state.increaseContrast,
                reduceMotion: state.reduceMotion)
        )
        .help(help)
        .accessibilityLabel(label)
        .accessibilityHint(DatePickerState.stepHint)
    }

    private func step(up: Bool, hour: Bool) {
        state.stepTime(by: (hour ? 60 : 5) * (up ? 1 : -1))
        committed()
    }

    private func commit() {
        state.commitTimeText()
        committed()
    }
}
