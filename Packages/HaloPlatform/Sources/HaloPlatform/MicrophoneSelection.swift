/// The microphone setting `dictation.microphone` (add-dictation D6): Automatic, or one input device by its UID.
public enum MicrophoneSelection: Codable, Sendable, Equatable {
    case automatic
    case device(uid: String)

    /// The device capture uses and why (D6).
    public struct Resolution: Sendable, Equatable {
        /// Why Halo picked `device`, so Settings and onboarding can say so.
        public enum Reason: String, Sendable, Equatable {
            /// The chosen device, or the system default input.
            case `default`
            /// The default input is Bluetooth, so the built-in microphone is used and the headset keeps full quality.
            case avoidedBluetooth
            /// The lid is closed, so the built-in microphone (disconnected in hardware) is never used.
            case lidClosed
            /// The default input is a virtual or aggregate device, which Automatic never picks.
            case avoidedVirtual
            /// The chosen device is not connected; Automatic is used until it is back.
            case missingChosen
        }

        /// The device to pin; nil when no input is usable (capture then follows the system default input).
        public var device: InputDevice?
        public var reason: Reason
        /// The chosen device's last known name when it is missing (`missingChosen`).
        public var missingName: String?

        public init(device: InputDevice?, reason: Reason, missingName: String? = nil) {
            self.device = device
            self.reason = reason
            self.missingName = missingName
        }
    }

    /// The device to capture from (D6). A chosen device that is connected always wins. `lastKnownName` is the
    /// chosen device's name as last seen, reported back when it is missing.
    public func resolve(
        defaultInput: InputDevice?, devices: [InputDevice], lidClosed: Bool, lastKnownName: String? = nil
    ) -> Resolution {
        switch self {
        case .device(let uid):
            if let chosen = devices.first(where: { $0.uid == uid }) {
                return Resolution(device: chosen, reason: .default)
            }
            var fallback = Self.automatic(defaultInput: defaultInput, devices: devices, lidClosed: lidClosed)
            fallback.reason = .missingChosen
            fallback.missingName = lastKnownName
            return fallback
        case .automatic:
            return Self.automatic(defaultInput: defaultInput, devices: devices, lidClosed: lidClosed)
        }
    }

    /// D6 rules 1 to 4.
    private static func automatic(defaultInput: InputDevice?, devices: [InputDevice], lidClosed: Bool) -> Resolution {
        // 1. Virtual and aggregate devices are never chosen.
        let usable = devices.filter { $0.transport != .virtual }
        let usableDefault = defaultInput.flatMap { input in usable.first { $0.uid == input.uid } }
        let builtIn = usable.first(where: \.isBuiltIn)
        let wired = usable.filter { $0.transport == .wired }
        let bluetooth = usable.filter(\.isBluetooth)

        // 3. Lid closed: never the built-in input.
        if lidClosed {
            let pick =
                (usableDefault?.transport == .wired ? usableDefault : nil) ?? wired.first
                ?? (usableDefault?.isBluetooth == true ? usableDefault : nil) ?? bluetooth.first
            if let pick { return Resolution(device: pick, reason: .lidClosed) }
            return nothingLeft(defaultInput)
        }

        // 2. Lid open: the default input, with a Bluetooth default replaced by the built-in input.
        if let usableDefault {
            if usableDefault.isBluetooth, let builtIn { return Resolution(device: builtIn, reason: .avoidedBluetooth) }
            return Resolution(device: usableDefault, reason: .default)
        }
        if defaultInput?.transport == .virtual, let pick = builtIn ?? wired.first ?? bluetooth.first {
            return Resolution(device: pick, reason: .avoidedVirtual)
        }
        return nothingLeft(defaultInput)
    }

    /// 4. Nothing left: the default input as macOS reports it (never a virtual one), and the session's audio decides.
    private static func nothingLeft(_ defaultInput: InputDevice?) -> Resolution {
        Resolution(device: defaultInput?.transport == .virtual ? nil : defaultInput, reason: .default)
    }
}
