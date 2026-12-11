import CoreAudio
import Testing

@testable import HaloPlatform

/// The output route table (add-meeting-capture D10); pure, no device is read.
@Suite struct OutputRouteTests {
    struct Row: Sendable, CustomTestStringConvertible {
        var name: String
        var transport: UInt32
        var hasInput: Bool
        var dataSource: UInt32? = nil
        var route: OutputRoute

        var testDescription: String { name }
    }

    static let speakerSource: UInt32 = 0x6973_706B  // 'ispk'

    static let rows: [Row] = [
        Row(name: "Bluetooth", transport: kAudioDeviceTransportTypeBluetooth, hasInput: true, route: .headphones),
        Row(name: "Bluetooth LE", transport: kAudioDeviceTransportTypeBluetoothLE, hasInput: false, route: .headphones),
        Row(name: "USB headset", transport: kAudioDeviceTransportTypeUSB, hasInput: true, route: .headphones),
        Row(name: "USB without input", transport: kAudioDeviceTransportTypeUSB, hasInput: false, route: .speakers),
        Row(
            name: "built-in speaker", transport: kAudioDeviceTransportTypeBuiltIn, hasInput: false,
            dataSource: speakerSource, route: .speakers),
        Row(
            name: "built-in, no data source", transport: kAudioDeviceTransportTypeBuiltIn, hasInput: false,
            route: .speakers),
        Row(
            name: "built-in headphones", transport: kAudioDeviceTransportTypeBuiltIn, hasInput: false,
            dataSource: OutputRoute.headphoneDataSource, route: .headphones),
        Row(name: "HDMI", transport: kAudioDeviceTransportTypeHDMI, hasInput: false, route: .speakers),
        Row(name: "AirPlay", transport: kAudioDeviceTransportTypeAirPlay, hasInput: false, route: .speakers),
        Row(name: "DisplayPort", transport: kAudioDeviceTransportTypeDisplayPort, hasInput: false, route: .speakers),
        Row(name: "unknown", transport: kAudioDeviceTransportTypeUnknown, hasInput: true, route: .speakers),
    ]

    @Test(arguments: rows) func classifies(_ row: Row) {
        #expect(
            OutputRoute.classify(transport: row.transport, hasInput: row.hasInput, dataSource: row.dataSource)
                == row.route)
    }

    @Test func theHeadphoneDataSourceIsHdpn() {
        #expect(OutputRoute.headphoneDataSource == UInt32(ascii: "hdpn"))
    }
}

extension UInt32 {
    fileprivate init(ascii: String) {
        self = ascii.utf8.reduce(0) { $0 << 8 | UInt32($1) }
    }
}
