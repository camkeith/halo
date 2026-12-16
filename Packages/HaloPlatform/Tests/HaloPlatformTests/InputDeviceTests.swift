import CoreAudio
import HaloPlatform
import Testing

struct InputDeviceTests {
    @Test func bluetoothTransports() {
        #expect(InputDevice.transport(for: kAudioDeviceTransportTypeBluetooth) == .bluetooth)
        #expect(InputDevice.transport(for: kAudioDeviceTransportTypeBluetoothLE) == .bluetooth)
    }

    @Test func builtInTransport() {
        #expect(InputDevice.transport(for: kAudioDeviceTransportTypeBuiltIn) == .builtIn)
    }

    @Test func physicalConnectionsAreWired() {
        for type in [
            kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeThunderbolt, kAudioDeviceTransportTypeFireWire,
            kAudioDeviceTransportTypePCI, kAudioDeviceTransportTypeHDMI,
        ] {
            #expect(InputDevice.transport(for: type) == .wired)
        }
    }

    @Test func virtualAndAggregateAreVirtual() {
        #expect(InputDevice.transport(for: kAudioDeviceTransportTypeVirtual) == .virtual)
        #expect(InputDevice.transport(for: kAudioDeviceTransportTypeAggregate) == .virtual)
        #expect(InputDevice.transport(for: kAudioDeviceTransportTypeAutoAggregate) == .virtual)
    }

    @Test func flagsFollowTheTransport() {
        let airPods = InputDevice(name: "AirPods Pro", uid: "a", transport: .bluetooth)
        let builtIn = InputDevice(name: "MacBook Pro Microphone", uid: "b", transport: .builtIn)
        #expect(airPods.isBluetooth && !airPods.isBuiltIn)
        #expect(builtIn.isBuiltIn && !builtIn.isBluetooth)
    }
}
