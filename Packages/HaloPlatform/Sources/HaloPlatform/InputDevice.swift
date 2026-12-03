import CoreAudio

/// The default input device as CoreAudio reports it (design.md D10). Re-read on every health poll and on an
/// engine configuration change.
public struct InputDevice: Sendable, Equatable, Codable {
    public var name: String
    public var isBluetooth: Bool

    public init(name: String, isBluetooth: Bool) {
        self.name = name
        self.isBluetooth = isBluetooth
    }

    /// The default input device, or nil when there is none (a Mac mini, Studio or Pro without a microphone).
    public static func current() -> InputDevice? {
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        guard
            read(
                kAudioHardwarePropertyDefaultInputDevice, of: AudioObjectID(kAudioObjectSystemObject), into: &deviceID),
            deviceID != kAudioObjectUnknown
        else { return nil }
        var name: Unmanaged<CFString>?
        let hasName = withUnsafeMutablePointer(to: &name) { read(kAudioObjectPropertyName, of: deviceID, into: $0) }
        var transportType: UInt32 = 0
        _ = read(kAudioDevicePropertyTransportType, of: deviceID, into: &transportType)
        let deviceName = hasName ? (name?.takeRetainedValue() as String?) ?? "" : ""
        return InputDevice(name: deviceName, isBluetooth: isBluetooth(transportType: transportType))
    }

    /// Bluetooth and Bluetooth LE inputs switch to call quality while recording (K9).
    public static func isBluetooth(transportType: UInt32) -> Bool {
        transportType == kAudioDeviceTransportTypeBluetooth || transportType == kAudioDeviceTransportTypeBluetoothLE
    }

    private static func read<Value>(
        _ selector: AudioObjectPropertySelector, of object: AudioObjectID, into value: UnsafeMutablePointer<Value>
    ) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<Value>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, value) == noErr
    }
}
