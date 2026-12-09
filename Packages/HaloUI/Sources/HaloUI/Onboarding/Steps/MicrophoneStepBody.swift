import SwiftUI

/// The Microphone step's body (design.md D10): the permission row; after the grant the input device, the
/// microphone picker (add-dictation D12), the device or Bluetooth notice and one status row (onboarding-live-mark D6:
/// the no-sound line, Too loud, "Heard you", Too quiet or Sounds good); the plate's live mark is the meter. Before the
/// grant, the written path when the step opens Settings.
struct MicrophoneStepBody: View {
    let state: OnboardingViewState
    let actions: OnboardingActions

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            PermissionRow(state: state)
            if state.showsMicrophoneMeter {
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
                    if let device = state.deviceLine {
                        HStack(spacing: HaloTokens.Spacing.sm) {
                            Image(systemName: "mic")
                                .font(.system(size: 12, weight: .regular))
                                .foregroundStyle(HaloTokens.Color.ink3.color)
                                .frame(width: 16)
                                .accessibilityHidden(true)
                            Text(device)
                                .haloTextStyle(HaloTokens.Typography.callout)
                                .foregroundStyle(HaloTokens.Color.ink.color)
                                .lineLimit(1)
                        }
                    }
                    if state.showsMicrophonePicker {
                        MicrophonePicker(choice: state.microphoneChoice, select: actions.setMicrophone)
                            .haloTextStyle(HaloTokens.Typography.callout)
                    }
                    if let bluetooth = state.bluetoothLine {
                        Text(bluetooth)
                            .haloTextStyle(HaloTokens.Typography.callout)
                            .foregroundStyle(HaloTokens.Color.ink2.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    MicrophoneStatusRow(status: state.microphoneStatus)
                }
            } else if state.permission != .granted, !state.guideLines.isEmpty {
                GuideLinesView(lines: state.guideLines)
            }
        }
    }
}

/// The Microphone step's one status row (onboarding-live-mark D6). It keeps two lines of height while the meter shows,
/// so the first verdict does not move the column, and fades its text in. A glyph row is ink; a plain verdict line is
/// ink-2. Nothing here is gold. The verdict lines announce themselves once they have stood for 1 s; "Heard you" and
/// the no-sound line are announced by the window.
private struct MicrophoneStatusRow: View {
    let status: OnboardingViewState.MicrophoneStatus?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var announcements = MicrophoneStatusAnnouncements()

    private static let reservedHeight = 2 * HaloTokens.Typography.callout.lineHeight

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let status {
                HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                    if let glyph = status.glyph { StatusGlyph(glyph) }
                    Text(status.text)
                        .haloTextStyle(HaloTokens.Typography.callout)
                        .foregroundStyle((status.glyph == nil ? HaloTokens.Color.ink2 : HaloTokens.Color.ink).color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .id(status.text)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, minHeight: Self.reservedHeight, alignment: .topLeading)
        .animation(
            .easeOut(duration: reduceMotion ? HaloTokens.Motion.reduceMotionFade : HaloTokens.Motion.quick),
            value: status?.text
        )
        .onChange(of: status?.text) { _, text in
            if text == nil { announcements.reset() }
        }
        .task(id: status?.text) {
            guard let status, status.announcesItself else { return }
            let start = ContinuousClock.now
            try? await Task.sleep(until: start + MicrophoneStatusAnnouncements.standTime, clock: .continuous)
            guard !Task.isCancelled,
                let text = announcements.announcement(for: status, since: start, at: .now)
            else { return }
            AccessibilityNotification.Announcement(text).post()
        }
    }
}

struct MicrophoneStatusAnnouncements {
    static let standTime: Duration = .seconds(1)
    private static let repeatCooldown: Duration = .seconds(10)
    private var lastSpoken: [String: ContinuousClock.Instant] = [:]

    mutating func reset() {
        lastSpoken.removeAll()
    }

    mutating func announcement(
        for status: OnboardingViewState.MicrophoneStatus?, since start: ContinuousClock.Instant,
        at now: ContinuousClock.Instant
    ) -> String? {
        guard start.duration(to: now) >= Self.standTime, let status, status.announcesItself else { return nil }
        // Measure at the start of the new episode so an unchanged line never becomes eligible as it ages.
        if let previous = lastSpoken[status.text], start < previous + Self.repeatCooldown { return nil }
        lastSpoken[status.text] = now
        return status.text
    }
}
