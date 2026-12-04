import SwiftUI

/// The microphone picker (add-dictation design.md D11, D12, D14): "Microphone" with a menu of Automatic (the device
/// it resolves to now), the wired, built-in and Bluetooth inputs, and an "Other Devices" submenu with the virtual and
/// aggregate ones. The chosen item carries the checkmark. Settings and onboarding's Microphone step both use it.
struct MicrophonePicker: View {
    let choice: MicrophoneChoice
    let select: @MainActor @Sendable (String?) -> Void

    var body: some View {
        LabeledContent(MicrophoneChoice.title) {
            Menu {
                Picker(selection: selection) {
                    Text(choice.automaticTitle).tag(String?.none)
                    ForEach(choice.mainDevices) { Text($0.name).tag(String?.some($0.id)) }
                } label: {
                    EmptyView()
                }
                .pickerStyle(.inline)
                if !choice.otherDevices.isEmpty {
                    Menu(MicrophoneChoice.otherDevicesTitle) {
                        Picker(selection: selection) {
                            ForEach(choice.otherDevices) { Text($0.name).tag(String?.some($0.id)) }
                        } label: {
                            EmptyView()
                        }
                        .pickerStyle(.inline)
                    }
                }
            } label: {
                Text(choice.selectedTitle)
            }
            .fixedSize()
            .accessibilityLabel(MicrophoneChoice.title)
            .accessibilityValue(choice.selectedTitle)
        }
    }

    private var selection: Binding<String?> {
        binding(choice.selected, select)
    }
}

/// What the microphone picker shows (D11, D12, D14): every input device, the chosen one (nil is Automatic), the
/// device Automatic resolves to now, and why the device in use is not simply the one picked.
public struct MicrophoneChoice: Sendable, Equatable {
    /// An input device in the picker; `id` is its UID.
    public struct Device: Sendable, Equatable, Hashable, Identifiable {
        public var id: String
        public var name: String
        /// Virtual and aggregate inputs, listed under Other Devices.
        public var other: Bool

        public init(id: String, name: String, other: Bool = false) {
            self.id = id
            self.name = name
            self.other = other
        }
    }

    /// Why the microphone in use is not simply the one picked (D6, D14).
    public enum Note: Sendable, Equatable {
        case none
        /// Automatic uses the built-in mic while this Bluetooth input is the default.
        case avoidedBluetooth(device: String)
        /// The lid is closed, so Halo uses this device.
        case lidClosed(device: String)
        /// The default input is this virtual device, which Automatic never picks.
        case avoidedVirtual(device: String)
        /// The chosen device is not connected.
        case missing(device: String)

        /// The line under the picker (D14), nil for `none`.
        public var line: String? {
            switch self {
            case .none: nil
            case .avoidedBluetooth(let device):
                "Halo uses the built-in mic while \(device) is connected, so your audio stays at full quality."
            case .lidClosed(let device): "Your Mac's lid is closed, so Halo uses \(device)."
            case .avoidedVirtual(let device): "Halo doesn't pick virtual devices like \(device) on its own."
            case .missing(let device): "\(device) isn't connected. Halo uses Automatic until it's back."
            }
        }
    }

    public static let title = "Microphone"
    public static let otherDevicesTitle = "Other Devices"

    /// The wired, built-in and Bluetooth inputs first, then the other ones.
    public var devices: [Device]
    /// The chosen device's UID; nil is Automatic.
    public var selected: String?
    /// The device Automatic resolves to now.
    public var automaticDevice: String?
    public var note: Note

    public init(devices: [Device] = [], selected: String? = nil, automaticDevice: String? = nil, note: Note = .none) {
        self.devices = devices
        self.selected = selected
        self.automaticDevice = automaticDevice
        self.note = note
    }

    /// "Automatic (MacBook Pro Microphone)", or "Automatic" when nothing resolves.
    public var automaticTitle: String {
        automaticDevice.map { "Automatic (\($0))" } ?? "Automatic"
    }

    public var mainDevices: [Device] { devices.filter { !$0.other } }
    public var otherDevices: [Device] { devices.filter(\.other) }

    /// The picker's current title: the chosen device, a missing one by its last known name, or Automatic.
    public var selectedTitle: String {
        guard let selected else { return automaticTitle }
        if let device = devices.first(where: { $0.id == selected }) { return device.name }
        if case .missing(let name) = note { return name }
        return automaticTitle
    }
}
