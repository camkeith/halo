import SwiftUI

/// The Microphone step's body (design.md D10): the permission row; after the grant the input device, the
/// microphone picker (add-dictation D12), the device or Bluetooth notice, the live meter and "Heard you" or the no-sound line; before it, the written path when the
/// step opens Settings.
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
                    LevelMeterView(level: state.level, listening: true)
                    if let proof = state.proofLine {
                        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                            StatusGlyph(state.microphonePhase == .heard ? .ready : .attention)
                            Text(proof)
                                .haloTextStyle(HaloTokens.Typography.callout)
                                .foregroundStyle(HaloTokens.Color.ink.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            } else if state.permission != .granted, !state.guideLines.isEmpty {
                GuideLinesView(lines: state.guideLines)
            }
        }
    }
}
