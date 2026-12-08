import AppKit
import HaloPlatform

/// The microphone menu (improve-notch-island D12): Automatic and every input device, a checkmark on the current
/// choice, writing the same setting as Settings › Dictation's picker. D12's Choose a microphone action pops it up.
@MainActor final class MicrophoneMenu: NSObject {
    private let settings: DictationSettings
    private let devices: [InputDevice]

    init(settings: DictationSettings, devices: [InputDevice]) {
        self.settings = settings
        self.devices = devices
    }

    /// The rows: Automatic, a separator, then each device by name.
    func make() -> NSMenu {
        let menu = NSMenu(title: "Microphone")
        menu.autoenablesItems = false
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
        return menu
    }

    /// Pops the menu up at `point` (global). The pop-up tracks synchronously, so this object outlives it.
    func popUp(at point: CGPoint) {
        make().popUp(positioning: nil, at: point, in: nil)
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
