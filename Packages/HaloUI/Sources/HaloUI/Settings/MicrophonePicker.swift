import SwiftUI

/// The microphone picker (add-dictation design.md D11, D12, D14): "Microphone" with a menu of Automatic (the device
/// it resolves to now), the wired, built-in and Bluetooth inputs, and an "Other Devices" submenu with the virtual and
/// aggregate ones. The chosen item carries the checkmark.
struct MicrophonePicker: View {
    let state: DictationSettingsViewState
    let select: @MainActor @Sendable (String?) -> Void

    var body: some View {
        LabeledContent(DictationSettingsViewState.microphoneTitle) {
            Menu {
                Picker(selection: selection) {
                    Text(state.automaticTitle).tag(String?.none)
                    ForEach(state.mainDevices) { Text($0.name).tag(String?.some($0.id)) }
                } label: {
                    EmptyView()
                }
                .pickerStyle(.inline)
                if !state.otherDevices.isEmpty {
                    Menu(DictationSettingsViewState.otherDevicesTitle) {
                        Picker(selection: selection) {
                            ForEach(state.otherDevices) { Text($0.name).tag(String?.some($0.id)) }
                        } label: {
                            EmptyView()
                        }
                        .pickerStyle(.inline)
                    }
                }
            } label: {
                Text(state.selectedTitle)
            }
            .fixedSize()
            .accessibilityLabel(DictationSettingsViewState.microphoneTitle)
            .accessibilityValue(state.selectedTitle)
        }
    }

    private var selection: Binding<String?> {
        binding(state.selectedDevice, select)
    }
}
