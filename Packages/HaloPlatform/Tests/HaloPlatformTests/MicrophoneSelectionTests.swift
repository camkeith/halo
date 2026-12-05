import Foundation
import HaloPlatform
import Testing

struct MicrophoneSelectionTests {
    let builtIn = InputDevice(name: "MacBook Pro Microphone", uid: "builtin", transport: .builtIn)
    let airPods = InputDevice(name: "AirPods Pro", uid: "airpods", transport: .bluetooth)
    let usb = InputDevice(name: "USB Mic", uid: "usb", transport: .wired)
    let blackHole = InputDevice(name: "BlackHole 2ch", uid: "blackhole", transport: .virtual)
    let aggregate = InputDevice(name: "Aggregate Device", uid: "aggregate", transport: .virtual)

    @Test func bluetoothDefaultWithABuiltInGivesBuiltIn() {
        let resolution = MicrophoneSelection.automatic.resolve(
            defaultInput: airPods, devices: [builtIn, airPods], lidClosed: false)
        #expect(resolution == .init(device: builtIn, reason: .avoidedBluetooth))
    }

    @Test func bluetoothDefaultWithoutABuiltInGivesTheBluetoothDevice() {
        let resolution = MicrophoneSelection.automatic.resolve(
            defaultInput: airPods, devices: [airPods, usb], lidClosed: false)
        #expect(resolution == .init(device: airPods, reason: .default))
    }

    @Test func lidClosedWithABluetoothDefaultAndNoWiredInputKeepsBluetooth() {
        let resolution = MicrophoneSelection.automatic.resolve(
            defaultInput: airPods, devices: [builtIn, airPods], lidClosed: true)
        #expect(resolution == .init(device: airPods, reason: .lidClosed))
    }

    @Test func lidClosedWithAUSBMicAndAirPodsGivesTheUSBMic() {
        let resolution = MicrophoneSelection.automatic.resolve(
            defaultInput: airPods, devices: [builtIn, airPods, usb], lidClosed: true)
        #expect(resolution == .init(device: usb, reason: .lidClosed))
    }

    @Test func lidClosedNeverGivesBuiltIn() {
        let others = [airPods, usb]
        for defaultInput in [builtIn, airPods, usb, blackHole] {
            for other in others {
                let devices = [builtIn, blackHole, other]
                let resolution = MicrophoneSelection.automatic.resolve(
                    defaultInput: defaultInput, devices: devices, lidClosed: true)
                #expect(resolution.device == other)
                #expect(resolution.reason == .lidClosed)
            }
        }
    }

    @Test func aVirtualDefaultGivesBuiltInWithReasonAvoidedVirtual() {
        let resolution = MicrophoneSelection.automatic.resolve(
            defaultInput: blackHole, devices: [blackHole, airPods, builtIn], lidClosed: false)
        #expect(resolution == .init(device: builtIn, reason: .avoidedVirtual))
    }

    @Test func automaticNeverResolvesToAVirtualDevice() {
        let deviceSets = [
            [blackHole], [blackHole, aggregate], [aggregate, builtIn], [blackHole, usb], [aggregate, airPods],
        ]
        for devices in deviceSets {
            for defaultInput in devices + [nil] {
                for lidClosed in [false, true] {
                    let resolution = MicrophoneSelection.automatic.resolve(
                        defaultInput: defaultInput, devices: devices, lidClosed: lidClosed)
                    #expect(resolution.device?.transport != .virtual)
                }
            }
        }
    }

    @Test func aMissingChosenDeviceFallsBackWithItsLastKnownName() {
        let resolution = MicrophoneSelection.device(uid: "usb").resolve(
            defaultInput: airPods, devices: [builtIn, airPods], lidClosed: false, lastKnownName: "USB Mic")
        #expect(resolution == .init(device: builtIn, reason: .missingChosen, missingName: "USB Mic"))
    }

    @Test func aPresentChosenDeviceWins() {
        for chosen in [airPods, usb, blackHole, builtIn] {
            let resolution = MicrophoneSelection.device(uid: chosen.uid).resolve(
                defaultInput: builtIn, devices: [builtIn, airPods, usb, blackHole], lidClosed: false)
            #expect(resolution == .init(device: chosen, reason: .default))
        }
    }

    @Test func theDefaultInputIsUsedWhenNothingIsAvoided() {
        let resolution = MicrophoneSelection.automatic.resolve(
            defaultInput: usb, devices: [builtIn, usb], lidClosed: false)
        #expect(resolution == .init(device: usb, reason: .default))
    }

    @Test func theSettingRoundTripsThroughCodable() throws {
        for selection in [MicrophoneSelection.automatic, .device(uid: "usb")] {
            let data = try JSONEncoder().encode(selection)
            #expect(try JSONDecoder().decode(MicrophoneSelection.self, from: data) == selection)
        }
    }
}
