import CoreAudio
import Foundation
import Synchronization

/// What the default output device reports: its transport type, UID and output-scope data source. A missing
/// property reads as nil.
public struct OutputDeviceFacts: Sendable, Equatable {
    public var transport: UInt32?
    public var uid: String?
    public var dataSource: UInt32?

    public init(transport: UInt32? = nil, uid: String? = nil, dataSource: UInt32? = nil) {
        self.transport = transport
        self.uid = uid
        self.dataSource = dataSource
    }
}

/// Reads the default output device and reports changes to it (improve-notch-island D18). Live: CoreAudio.
public protocol OutputDeviceSource: Sendable {
    /// One read of the default output device's facts.
    func read() -> OutputDeviceFacts
    /// Calls `changed` on `queue` when the default output device or its data source changes.
    func listen(on queue: DispatchQueue, changed: @escaping @Sendable () -> Void)
}

/// Whether the default output is headphones, cached (improve-notch-island D18, O18), for the dictation cue. Named
/// apart from the meeting `OutputRoute` (add-meeting-capture D10), whose table also counts a USB headset as
/// headphones because it decides echo removal, not a sound cue. The route is read once at
/// `start()` and again whenever a listener fires, always on its own queue; `current` returns the cache and never
/// reads a property, so the hotkey path never touches CoreAudio. Unknown counts as speakers, the safe side.
public final class OutputRouteCache: Sendable {
    /// The built-in headphone device's UID on Apple silicon.
    public static let builtInHeadphoneUID = "BuiltInHeadphoneOutputDevice"
    /// The built-in output's headphone data source, 'hdpn'.
    public static let headphoneDataSource: UInt32 = 0x6864_706E

    private let source: any OutputDeviceSource
    private let queue = DispatchQueue(label: "io.github.camkeith.halo.output-route")
    private let cache = Mutex(false)

    public init(source: any OutputDeviceSource = CoreAudioOutputSource()) {
        self.source = source
    }

    /// True when the cached route is headphones. Never reads a property.
    public var isHeadphones: Bool { cache.withLock { $0 } }

    /// Installs the listeners and reads the route once, off the calling thread.
    public func start() {
        source.listen(on: queue) { [weak self] in self?.refresh() }
        queue.async { [weak self] in self?.refresh() }
    }

    /// Waits for every read queued so far (tests).
    func drain() { queue.sync {} }

    private func refresh() {
        let headphones = Self.isHeadphones(source.read())
        cache.withLock { $0 = headphones }
    }

    /// Bluetooth or Bluetooth LE; or a built-in device that is the headphone device or reports the headphone
    /// data source. Everything else (built-in speakers, USB, HDMI, DisplayPort, AirPlay, aggregate, unknown) is
    /// speakers.
    public static func isHeadphones(_ facts: OutputDeviceFacts) -> Bool {
        switch facts.transport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            true
        case kAudioDeviceTransportTypeBuiltIn:
            facts.uid == builtInHeadphoneUID || facts.dataSource == headphoneDataSource
        default:
            false
        }
    }
}

/// The live source: `kAudioHardwarePropertyDefaultOutputDevice` on the system object, and the current device's
/// output-scope `kAudioDevicePropertyDataSource`. The data-source listener follows the default device.
public final class CoreAudioOutputSource: OutputDeviceSource {
    private typealias ListenerBlock =
        @Sendable @convention(block) (UInt32, UnsafePointer<AudioObjectPropertyAddress>) -> Void

    private struct Listening {
        var queue: DispatchQueue
        var changed: @Sendable () -> Void
        /// The device whose data source is observed, and the block added to it.
        var device: AudioObjectID?
        var dataSourceBlock: ListenerBlock?
    }

    private let state = Mutex<Listening?>(nil)

    public init() {}

    public func read() -> OutputDeviceFacts {
        guard let device = Self.defaultOutput() else { return OutputDeviceFacts() }
        var transport: UInt32 = 0
        var transportAddress = Self.address(kAudioDevicePropertyTransportType)
        let hasTransport = Self.get(device, &transportAddress, &transport)
        var uid: Unmanaged<CFString>?
        var uidAddress = Self.address(kAudioDevicePropertyDeviceUID)
        let hasUID = withUnsafeMutablePointer(to: &uid) { Self.get(device, &uidAddress, $0) }
        var dataSource: UInt32 = 0
        var dataSourceAddress = Self.address(kAudioDevicePropertyDataSource, scope: kAudioObjectPropertyScopeOutput)
        let hasDataSource = Self.get(device, &dataSourceAddress, &dataSource)
        return OutputDeviceFacts(
            transport: hasTransport ? transport : nil,
            uid: hasUID ? uid?.takeRetainedValue() as String? : nil,
            dataSource: hasDataSource ? dataSource : nil)
    }

    public func listen(on queue: DispatchQueue, changed: @escaping @Sendable () -> Void) {
        state.withLock { $0 = Listening(queue: queue, changed: changed) }
        let block: ListenerBlock = { [weak self] _, _ in
            self?.followDefaultDevice()
            changed()
        }
        var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        _ = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, block)
        queue.async { [weak self] in self?.followDefaultDevice() }
    }

    /// Moves the data-source listener to the current default output device. Runs on the listening queue only.
    private func followDefaultDevice() {
        let device = Self.defaultOutput()
        guard let listening = state.withLock({ $0 }), listening.device != device else { return }
        var address = Self.address(kAudioDevicePropertyDataSource, scope: kAudioObjectPropertyScopeOutput)
        if let old = listening.device, let block = listening.dataSourceBlock {
            AudioObjectRemovePropertyListenerBlock(old, &address, listening.queue, block)
        }
        var added: ListenerBlock?
        if let device {
            let changed = listening.changed
            let block: ListenerBlock = { _, _ in changed() }
            if AudioObjectAddPropertyListenerBlock(device, &address, listening.queue, block) == noErr { added = block }
        }
        state.withLock {
            $0?.device = added == nil ? nil : device
            $0?.dataSourceBlock = added
        }
    }

    private static func defaultOutput() -> AudioObjectID? {
        var device = AudioObjectID(kAudioObjectUnknown)
        var address = address(kAudioHardwarePropertyDefaultOutputDevice)
        guard get(AudioObjectID(kAudioObjectSystemObject), &address, &device), device != kAudioObjectUnknown
        else { return nil }
        return device
    }

    private static func address(
        _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func get<Value>(
        _ object: AudioObjectID, _ address: inout AudioObjectPropertyAddress, _ value: UnsafeMutablePointer<Value>
    ) -> Bool {
        var size = UInt32(MemoryLayout<Value>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, value) == noErr
    }
}
