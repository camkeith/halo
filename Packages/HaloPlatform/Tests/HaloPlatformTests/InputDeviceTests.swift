import CoreAudio
import HaloPlatform
import Testing

struct InputDeviceTests {
    @Test func bluetoothTransports() {
        #expect(InputDevice.isBluetooth(transportType: kAudioDeviceTransportTypeBluetooth))
        #expect(InputDevice.isBluetooth(transportType: kAudioDeviceTransportTypeBluetoothLE))
    }

    @Test func wiredTransports() {
        #expect(!InputDevice.isBluetooth(transportType: kAudioDeviceTransportTypeBuiltIn))
        #expect(!InputDevice.isBluetooth(transportType: kAudioDeviceTransportTypeUSB))
    }
}
