import AppKit
import HaloPlatform

/// The microphone menu (improve-notch-island D12): Automatic and every input device, a checkmark on the current
/// choice, writing the same setting as Settings › Dictation's picker. D12's Choose a microphone action pops it up.
/// While a dictation captures every row is disabled and the first line gives the reason.
@MainActor final class MicrophoneMenu: NSObject {
    static let capturingReason = "Change the microphone after this dictation"

    private let settings: DictationSettings
    private let devices: [InputDevice]
    private let capturing: Bool

    init(settings: DictationSettings, devices: [InputDevice], capturing: Bool = false) {
        self.settings = settings
        self.devices = devices
        self.capturing = capturing
    }

    /// The rows: Automatic, a separator, then each device by name; the reason first while capturing.
    func make() -> NSMenu {
        let menu = NSMenu(title: "Microphone")
        menu.autoenablesItems = false
        if capturing {
            let reason = NSMenuItem(title: Self.capturingReason, action: nil, keyEquivalent: "")
            reason.isEnabled = false
            menu.addItem(reason)
            menu.addItem(.separator())
        }
        let automatic = NSMenuItem(title: "Automatic", action: #selector(choose(_:)), keyEquivalent: "")
        automatic.target = self
        automatic.state = settings.microphone == .automatic ? .on : .off
        menu.addItem(automatic)
        if !devices.isEmpty { menu.addItem(.separator()) }
        for device in devices {
            let item = NSMenuItem(title: device.name, action: #selector(choose(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = device.uid
            item.state = settings.microphone == .device(uid: device.uid) ? .on : .off
            menu.addItem(item)
        }
        if capturing {
            for item in menu.items where item.action != nil { item.isEnabled = false }
        }
        return menu
    }

    /// Pops the menu up at `point` (global). The pop-up tracks synchronously, so this object outlives it.
    func popUp(at point: CGPoint) {
        _ = withExtendedLifetime(self) {
            make().popUp(positioning: nil, at: point, in: nil)
        }
    }

    @objc private func choose(_ item: NSMenuItem) {
        guard let uid = item.representedObject as? String else {
            settings.microphone = .automatic
            settings.microphoneName = nil
            return
        }
        settings.microphoneName = devices.first { $0.uid == uid }?.name
        settings.microphone = .device(uid: uid)
    }
}
