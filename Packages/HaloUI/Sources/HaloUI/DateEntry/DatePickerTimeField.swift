import AppKit
import SwiftUI

/// Edits a recurring wall-clock time stored as minutes after midnight.
public struct WallClockTimeField: View {
    private let label: String
    @Binding private var minutes: Int
    @State private var state: DatePickerState
    @FocusState private var focused: Bool
    @Environment(\.locale) private var locale
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(_ label: String, minutes: Binding<Int>) {
        self.label = label
        _minutes = minutes
        _state = State(initialValue: Self.makeState(minutes.wrappedValue, locale: .autoupdatingCurrent))
    }

    public var body: some View {
        DatePickerTimeField(
            state: $state, focused: $focused,
            submit: {
                state.commitTimeText()
                persist()
            },
            committed: persist, standaloneLabel: label
        )
        .onChange(of: minutes) { _, newValue in
            guard selectedMinutes != newValue else { return }
            state = Self.makeState(newValue, locale: locale)
            updateAppearance()
        }
        .onChange(of: locale, initial: true) {
            state.refresh(now: Self.referenceDay, calendar: Self.calendar(locale))
        }
        .onChange(of: contrast, initial: true) { updateAppearance() }
        .onChange(of: reduceMotion) { updateAppearance() }
    }

    private var selectedMinutes: Int? {
        state.value.map { Int($0.timeIntervalSince(Self.referenceDay) / 60) }
    }

    private func persist() {
        if let announcement = state.takeAnnouncement(at: .now) {
            AccessibilityNotification.Announcement(announcement).post()
        }
        guard state.timeError == nil, let selectedMinutes,
            (0..<1440).contains(selectedMinutes), minutes != selectedMinutes
        else { return }
        minutes = selectedMinutes
    }

    private func updateAppearance() {
        state.increaseContrast = contrast == .increased
        state.reduceMotion = reduceMotion
    }

    // A fixed civil day keeps every wall-clock minute representable, even on days with a DST change.
    private static let referenceDay = Date(timeIntervalSinceReferenceDate: 0)

    private static func calendar(_ locale: Locale) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        calendar.timeZone = .gmt
        return calendar
    }

    private static func makeState(_ minutes: Int, locale: Locale) -> DatePickerState {
        let minute = min(1439, max(0, minutes))
        return DatePickerState(
            mode: .dateAndTime, value: referenceDay.addingTimeInterval(Double(minute) * 60),
            now: referenceDay, calendar: calendar(locale))
    }
}

/// The time row of a `.dateAndTime` picker (add-date-picker D9): the time in the Mac's hour cycle, typed or
/// stepped by 5 minutes (Shift: an hour), the zone's short name only when it differs from the Mac's, and the error
/// line reserved under it so a message never resizes the popover.
struct DatePickerTimeField: View {
    @Binding var state: DatePickerState
    let focused: FocusState<Bool>.Binding
    let submit: @MainActor () -> Void
    /// After a typed time is committed, so a new error is announced.
    let committed: @MainActor () -> Void
    var standaloneLabel: String? = nil

    private var colors: PickerColors { PickerColors(highContrast: state.increaseContrast) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: HaloTokens.Spacing.sm) {
                if standaloneLabel == nil {
                    Text("Time")
                        .haloTextStyle(HaloTokens.Typography.body)
                        .foregroundStyle(colors(HaloTokens.Color.ink2))
                        .accessibilityHidden(true)
                }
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
            // The time's own baseline, centered in the row: a form's label stood 9 pt above the time on the upper
            // chevron's, and 6 pt above it on macOS 27.0 without the chevron.
            .alignmentGuide(.firstTextBaseline) { row in
                row[VerticalAlignment.center] + NSFont.systemFont(ofSize: HaloTokens.Typography.body.size).capHeight / 2
            }
            // The picker keeps the line free, so an error moves nothing. A field in a settings row takes it only for an
            // error, or its label would stand above it.
            if standaloneLabel == nil || state.timeError != nil {
                InlineError(message: state.timeError, highContrast: state.increaseContrast)
                    .frame(height: DatePickerLayout.timeErrorHeight, alignment: .topLeading)
            }
        }
    }

    private var zone: String? { zoneName(short: true) }

    private func zoneName(short: Bool) -> String? {
        guard let value = state.value else { return nil }
        return DateEntryFormat.zoneName(state.timeZone, for: value, calendar: state.calendar, short: short)
    }

    private var field: some View {
        let shape = RoundedRectangle(cornerRadius: HaloTokens.Radius.md, style: .continuous)
        let label = standaloneLabel ?? "Time"
        return TextField(label, text: $state.timeText)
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
            .accessibilityLabel(label)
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
