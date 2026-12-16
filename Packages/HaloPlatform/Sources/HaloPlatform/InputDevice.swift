import CoreAudio

/// An input device as CoreAudio reports it (add-permissions-onboarding design.md D10, add-dictation D6). The default
/// input is re-read on every health poll and on an engine configuration change.
public struct InputDevice: Sendable, Equatable, Codable {
    /// How the device connects (add-dictation D6), from `kAudioDevicePropertyTransportType`.
    public enum Transport: String, Sendable, Equatable, Codable {
        case builtIn
        case bluetooth
        /// USB, Thunderbolt, FireWire, PCI, HDMI and any other physical connection.
        case wired
        /// Virtual and aggregate devices (Krisp, BlackHole, meeting apps' devices); never chosen automatically.
        case virtual
    }

    public var name: String
    /// `kAudioDevicePropertyDeviceUID`: stable across launches and reconnections.
    public var uid: String
    public var transport: Transport

    public init(name: String, uid: String, transport: Transport) {
        self.name = name
        self.uid = uid
        self.transport = transport
    }

    /// Bluetooth inputs switch to call quality while recording (add-permissions-onboarding K9).
    public var isBluetooth: Bool { transport == .bluetooth }
    public var isBuiltIn: Bool { transport == .builtIn }

    /// The default input device, or nil when there is none (a Mac mini, Studio or Pro without a microphone).
    public static func current() -> InputDevice? {
        guard let deviceID = defaultInputID() else { return nil }
        return device(deviceID)
    }

    /// Every device with at least one input stream, in CoreAudio's order.
    public static func all() -> [InputDevice] {
        var address = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.filter(hasInput).compactMap(device)
    }

    /// The device's object id for `uid`, nil when it is not connected.
    public static func objectID(uid: String) -> AudioObjectID? {
        var address = address(kAudioHardwarePropertyTranslateUIDToDevice)
        var qualifier = uid as CFString
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &qualifier) { pointer in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<CFString>.size), pointer, &size,
                &deviceID)
        }
        guard status == noErr, deviceID != kAudioObjectUnknown, hasInput(deviceID) else { return nil }
        return deviceID
    }

    /// The default input's object id, nil when there is none. One CoreAudio property read.
    public static func defaultInputID() -> AudioObjectID? {
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        guard
            read(
                kAudioHardwarePropertyDefaultInputDevice, of: AudioObjectID(kAudioObjectSystemObject), into: &deviceID),
            deviceID != kAudioObjectUnknown
        else { return nil }
        return deviceID
    }

    /// The transport class for a `kAudioDevicePropertyTransportType` value (D6).
    public static func transport(for transportType: UInt32) -> Transport {
        switch transportType {
        case kAudioDeviceTransportTypeBuiltIn: .builtIn
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: .bluetooth
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate,
            kAudioDeviceTransportTypeAutoAggregate:
            .virtual
        default: .wired
        }
    }

    private static func device(_ deviceID: AudioObjectID) -> InputDevice? {
        guard let uid = Self.uid(of: deviceID) else { return nil }
        var transportType: UInt32 = 0
        _ = read(kAudioDevicePropertyTransportType, of: deviceID, into: &transportType)
        return InputDevice(
            name: string(kAudioObjectPropertyName, of: deviceID) ?? "", uid: uid,
            transport: transport(for: transportType))
    }

    static func uid(of deviceID: AudioObjectID) -> String? {
        string(kAudioDevicePropertyDeviceUID, of: deviceID)
    }

    private static func hasInput(_ deviceID: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr && size > 0
    }

    private static func string(_ selector: AudioObjectPropertySelector, of object: AudioObjectID) -> String? {
        var value: Unmanaged<CFString>?
        guard withUnsafeMutablePointer(to: &value, { read(selector, of: object, into: $0) }) else { return nil }
        return value?.takeRetainedValue() as String?
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private static func read<Value>(
        _ selector: AudioObjectPropertySelector, of object: AudioObjectID, into value: UnsafeMutablePointer<Value>
    ) -> Bool {
        var address = address(selector)
        var size = UInt32(MemoryLayout<Value>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, value) == noErr
    }
}
