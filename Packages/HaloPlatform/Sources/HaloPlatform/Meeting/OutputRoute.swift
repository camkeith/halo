import CoreAudio
import Foundation
import Synchronization

/// Where the call's audio comes out (add-meeting-capture D10, synthesis D7). Headphones keep the microphone clean;
/// anything else counts as speakers, the safe side, so Me segments captured then carry mixed taint and echo removal
/// runs on them. The raw values are the `meeting route=` log codes.
public enum OutputRoute: String, Sendable, Codable, Equatable {
    case headphones
    case speakers

    /// The built-in output's headphone data source, `'hdpn'`.
    public static let headphoneDataSource: UInt32 = 0x6864_706E

    /// Bluetooth and Bluetooth LE outputs, USB outputs with an input stream (a headset) and the built-in output on
    /// its headphone data source are headphones; built-in speakers, HDMI, AirPlay, USB without input and anything
    /// unknown are speakers.
    public static func classify(transport: UInt32, hasInput: Bool, dataSource: UInt32?) -> OutputRoute {
        switch transport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            .headphones
        case kAudioDeviceTransportTypeUSB:
            hasInput ? .headphones : .speakers
        case kAudioDeviceTransportTypeBuiltIn:
            dataSource == headphoneDataSource ? .headphones : .speakers
        default:
            .speakers
        }
    }

    /// The default output's route now; speakers when there is no default output.
    public static func current() -> OutputRoute {
        guard let device = defaultOutputID() else { return .speakers }
        var transport: UInt32 = 0
        _ = read(
            kAudioDevicePropertyTransportType, of: device, scope: kAudioObjectPropertyScopeGlobal, into: &transport)
        var dataSource: UInt32 = 0
        let hasSource = read(
            kAudioDevicePropertyDataSource, of: device, scope: kAudioObjectPropertyScopeOutput, into: &dataSource)
        return classify(
            transport: transport, hasInput: hasInputStream(device), dataSource: hasSource ? dataSource : nil)
    }

    /// The default output's latency in seconds: the device latency, its safety offset, its IO buffer and its first
    /// output stream's latency, over its nominal rate; 0 when there is no default output or a read fails, at most
    /// 1 s. Always-on pads the end of Halo's own sound by it (add-always-on D6.9).
    @Sendable public static func outputLatencySeconds() -> Double {
        guard let device = defaultOutputID() else { return 0 }
        let output = kAudioObjectPropertyScopeOutput
        var rate: Float64 = 0
        guard
            read(
                kAudioDevicePropertyNominalSampleRate, of: device, scope: kAudioObjectPropertyScopeGlobal, into: &rate),
            rate > 0
        else { return 0 }
        var frames: UInt32 = 0
        for selector in [
            kAudioDevicePropertyLatency, kAudioDevicePropertySafetyOffset, kAudioDevicePropertyBufferFrameSize,
        ] {
            var value: UInt32 = 0
            if read(selector, of: device, scope: output, into: &value) { frames &+= value }
        }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams, mScope: output, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        if AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr,
            size >= UInt32(MemoryLayout<AudioStreamID>.size)
        {
            var streams = [AudioStreamID](repeating: 0, count: Int(size) / MemoryLayout<AudioStreamID>.size)
            if AudioObjectGetPropertyData(device, &address, 0, nil, &size, &streams) == noErr,
                let stream = streams.first
            {
                var latency: UInt32 = 0
                if read(kAudioStreamPropertyLatency, of: stream, scope: kAudioObjectPropertyScopeGlobal, into: &latency)
                {
                    frames &+= latency
                }
            }
        }
        return min(Double(frames) / rate, 1)
    }

    static func defaultOutputID() -> AudioObjectID? {
        var device = AudioObjectID(kAudioObjectUnknown)
        guard
            read(
                kAudioHardwarePropertyDefaultOutputDevice, of: AudioObjectID(kAudioObjectSystemObject),
                scope: kAudioObjectPropertyScopeGlobal, into: &device), device != kAudioObjectUnknown
        else { return nil }
        return device
    }

    private static func hasInputStream(_ device: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr && size > 0
    }

    private static func read<Value: BitwiseCopyable>(
        _ selector: AudioObjectPropertySelector, of object: AudioObjectID, scope: AudioObjectPropertyScope,
        into value: inout Value
    ) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<Value>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr
    }
}

/// Calls `onChange` with the new route when the default output changes or the current output switches its data
/// source (built-in speakers to headphones), and keeps the output's latency read then, so Always-on's own-sound stop
/// reads no Core Audio property on its actor (add-always-on D6.9). Listeners only, no polling; released with the
/// observer.
public final class OutputRouteObserver: Sendable {
    /// A listener block that may be stored and removed later: the same block object is passed to add and remove.
    private typealias Listener =
        @Sendable @convention(block) (UInt32, UnsafePointer<AudioObjectPropertyAddress>) ->
        Void

    private struct Listening {
        var device: AudioObjectID?
        var route: OutputRoute
        var latency: Double
    }

    private let queue = DispatchQueue(label: "halo.output-route")
    private let onChange: @Sendable (OutputRoute) -> Void
    private let readLatency: @Sendable () -> Double
    private let state: Mutex<Listening>
    private let systemBlock: Mutex<Listener?> = Mutex(nil)
    private let deviceBlock: Mutex<Listener?> = Mutex(nil)

    /// `latency` reads the output's latency at init and at each route change; tests pass their own.
    public init(
        onChange: @escaping @Sendable (OutputRoute) -> Void,
        latency: @escaping @Sendable () -> Double = OutputRoute.outputLatencySeconds
    ) {
        self.onChange = onChange
        readLatency = latency
        state = Mutex(Listening(device: nil, route: OutputRoute.current(), latency: latency()))
        let system: Listener = { [weak self] _, _ in self?.refresh() }
        var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal)
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, system)
            == noErr
        {
            systemBlock.withLock { $0 = system }
        }
        listen(to: OutputRoute.defaultOutputID())
    }

    deinit {
        if let block = systemBlock.withLock({ $0 }) {
            var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, block)
        }
        listen(to: nil)
    }

    /// The route last seen.
    public var route: OutputRoute { state.withLock { $0.route } }

    /// The `latency` reader's answer at the last route change, in seconds.
    public var outputLatency: Double { state.withLock { $0.latency } }

    /// Reads the route and the latency again; the listeners call it, and tests call it as a route change.
    func refresh() {
        let device = OutputRoute.defaultOutputID()
        if device != state.withLock({ $0.device }) { listen(to: device) }
        let route = OutputRoute.current()
        let latency = readLatency()
        let changed = state.withLock { state -> Bool in
            defer {
                state.route = route
                state.latency = latency
            }
            return state.route != route
        }
        if changed { onChange(route) }
    }

    /// Moves the data source listener to `device`.
    private func listen(to device: AudioObjectID?) {
        var address = Self.address(kAudioDevicePropertyDataSource, kAudioObjectPropertyScopeOutput)
        let old = state.withLock { $0.device }
        if let old, let block = deviceBlock.withLock({ $0 }) {
            AudioObjectRemovePropertyListenerBlock(old, &address, queue, block)
        }
        deviceBlock.withLock { $0 = nil }
        state.withLock { $0.device = device }
        guard let device else { return }
        let block: Listener = { [weak self] _, _ in self?.refresh() }
        if AudioObjectAddPropertyListenerBlock(device, &address, queue, block) == noErr {
            deviceBlock.withLock { $0 = block }
        }
    }

    private static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope)
        -> AudioObjectPropertyAddress
    {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
}
