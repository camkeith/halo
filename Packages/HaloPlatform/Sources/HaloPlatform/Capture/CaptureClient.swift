import Darwin
import HaloCore

/// One consumer's view of the `CaptureHub` (add-capture-hub D1): a `MicrophoneCapturing`, so the dictation
/// controller, onboarding, Try it and the Settings meter keep their seams. Get one with `hub.client(role:)`.
///
/// `start()` adds this client's demand (the input runs while any client demands it) and `pauseInput()` and
/// `stop()` remove it. `level`, `meterReading` and the gate hook follow the hub only while this client
/// demands input; otherwise they read the floor and the empty reading, as the legacy capture does after a
/// pause or stop.
@MainActor public final class CaptureClient: MicrophoneCapturing {
    public let role: CaptureRole
    public let events: AsyncStream<MicrophoneCaptureEvent>
    private let hub: CaptureHub
    /// The hub's key for this client.
    let id: Int

    init(hub: CaptureHub, role: CaptureRole) {
        self.hub = hub
        self.role = role
        (id, events) = hub.register(role: role)
    }

    deinit { hub.unregister(id) }

    public var level: Double { hub.level(for: id) }

    public var meterReading: CaptureMeterReading { hub.meterReading(for: id) }

    public func setGateOpenedHook(_ hook: (@Sendable () -> Void)?) {
        hub.setGateOpenedHook(id, hook)
    }

    public var firstBufferHostTime: UInt64? { hub.firstBufferHostTime(for: id) }

    /// `.dictation` sets the hub's device; `.standard` does only while no `.dictation` client exists (D8).
    public func select(deviceUID: String?) {
        hub.select(id, deviceUID: deviceUID)
    }

    public func prepare() throws {
        try hub.prepare(id)
    }

    public func start() throws {
        try hub.start(id)
    }

    public func stop() {
        hub.stop(id)
    }

    public func pauseInput() {
        hub.pause(id)
    }

    public func beginRecording() -> AsyncStream<[Float]> {
        hub.beginRecording(id)
    }

    public func endRecording() {
        hub.endRecording(id)
    }

    public func finishRecording(through hostTime: UInt64) async {
        let signposter = HaloLog.signposter
        let interval = signposter.beginInterval("captureClose", id: signposter.makeSignpostID())
        await hub.finishRecording(id, through: hostTime)
        signposter.endInterval("captureClose", interval)
    }
}
