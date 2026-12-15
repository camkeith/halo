import CoreAudio
import Foundation
import Synchronization
import Testing

@testable import HaloPlatform

/// A four-character code as CoreAudio spells it ('hdpn').
private func fourCC(_ code: String) -> UInt32 {
    code.utf8.reduce(0) { $0 << 8 | UInt32($1) }
}

/// The output route (improve-notch-island D18): headphones only for Bluetooth, Bluetooth LE and the built-in
/// headphone device or source; everything else is speakers. `isHeadphones` reads only the cache.
struct OutputRouteCacheTests {
    /// A source with settable facts that counts its reads and keeps the listener it was given.
    final class CountingSource: OutputDeviceSource {
        private struct State {
            var facts = OutputDeviceFacts()
            var reads = 0
            var listener: (@Sendable () -> Void)?
            var queue: DispatchQueue?
        }

        private let state = Mutex(State())

        var facts: OutputDeviceFacts {
            get { state.withLock { $0.facts } }
            set { state.withLock { $0.facts = newValue } }
        }

        var reads: Int { state.withLock { $0.reads } }

        func read() -> OutputDeviceFacts {
            state.withLock {
                $0.reads += 1
                return $0.facts
            }
        }

        func listen(on queue: DispatchQueue, changed: @escaping @Sendable () -> Void) {
            state.withLock {
                $0.listener = changed
                $0.queue = queue
            }
        }

        /// Fires the listener on its queue, as CoreAudio does.
        func fire() {
            let (listener, queue) = state.withLock { ($0.listener, $0.queue) }
            if let listener, let queue { queue.async(execute: listener) }
        }
    }

    @Test(arguments: [
        ("Bluetooth", OutputDeviceFacts(transport: kAudioDeviceTransportTypeBluetooth), true),
        ("Bluetooth LE", OutputDeviceFacts(transport: kAudioDeviceTransportTypeBluetoothLE), true),
        (
            "built-in speaker bltn", OutputDeviceFacts(transport: fourCC("bltn"), uid: "BuiltInSpeakerDevice"),
            false
        ),
        (
            "built-in speaker ispk",
            OutputDeviceFacts(
                transport: kAudioDeviceTransportTypeBuiltIn, uid: "BuiltInSpeakerDevice", dataSource: fourCC("ispk")),
            false
        ),
        (
            "built-in headphone device by UID",
            OutputDeviceFacts(transport: kAudioDeviceTransportTypeBuiltIn, uid: "BuiltInHeadphoneOutputDevice"), true
        ),
        (
            "built-in with hdpn",
            OutputDeviceFacts(
                transport: kAudioDeviceTransportTypeBuiltIn, uid: "BuiltInSpeakerDevice", dataSource: fourCC("hdpn")),
            true
        ),
        ("USB", OutputDeviceFacts(transport: kAudioDeviceTransportTypeUSB, dataSource: fourCC("hdpn")), false),
        ("HDMI", OutputDeviceFacts(transport: kAudioDeviceTransportTypeHDMI), false),
        ("AirPlay", OutputDeviceFacts(transport: kAudioDeviceTransportTypeAirPlay), false),
        (
            "aggregate",
            OutputDeviceFacts(transport: kAudioDeviceTransportTypeAggregate, uid: "BuiltInHeadphoneOutputDevice"),
            false
        ),
        ("unknown", OutputDeviceFacts(), false),
    ])
    func classifies(_ name: String, _ facts: OutputDeviceFacts, _ headphones: Bool) {
        #expect(OutputRouteCache.isHeadphones(facts) == headphones, "\(name)")
    }

    @Test func theFourCharacterCodesMatchCoreAudio() {
        #expect(fourCC("bltn") == kAudioDeviceTransportTypeBuiltIn)
        #expect(fourCC("hdpn") == OutputRouteCache.headphoneDataSource)
    }

    @Test func currentReadsOnlyTheCacheAndAListenerRefreshesIt() {
        let source = CountingSource()
        source.facts = OutputDeviceFacts(transport: kAudioDeviceTransportTypeBuiltIn, dataSource: fourCC("ispk"))
        let route = OutputRouteCache(source: source)
        #expect(!route.isHeadphones)
        #expect(source.reads == 0)

        route.start()
        route.drain()
        #expect(source.reads == 1)
        for _ in 0..<100 { _ = route.isHeadphones }
        #expect(source.reads == 1)
        #expect(!route.isHeadphones)

        // Headphones plugged in: nothing changes until the listener fires.
        source.facts = OutputDeviceFacts(transport: kAudioDeviceTransportTypeBuiltIn, dataSource: fourCC("hdpn"))
        #expect(!route.isHeadphones)
        source.fire()
        route.drain()
        #expect(source.reads == 2)
        #expect(route.isHeadphones)

        source.facts = OutputDeviceFacts(transport: kAudioDeviceTransportTypeHDMI)
        source.fire()
        route.drain()
        #expect(!route.isHeadphones)
        #expect(source.reads == 3)
    }
}
