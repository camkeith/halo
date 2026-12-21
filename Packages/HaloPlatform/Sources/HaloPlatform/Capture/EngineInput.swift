import AVFoundation
import AudioToolbox
import CoreAudio
import HaloCore
import Synchronization

/// The live input (add-capture-hub D2): an `AVAudioEngine` input node, pinned to the device before its
/// format is read, connected at that format to an `AVAudioSinkNode` whose block is the hub's realtime
/// receiver. No tap: the sink is called once per IO cycle on the audio thread.
///
/// The engine lives in one `Mutex`. The sink block never takes it, so `start`, `stop` and
/// `prepare` run under it as `MicrophoneCapture` does; teardown takes the engine out first and stops
/// it without the lock, because the configuration-change observer takes the lock.
final class EngineInput: CaptureInput {
    private struct Parts {
        var engine: AVAudioEngine
        var observer: (any NSObjectProtocol)?
        /// The pinned device, nil when the input follows the system default input.
        var pinned: AudioObjectID?
        /// The device the engine was built on: the pinned one, or the default input at build time.
        var device: AudioObjectID?
    }

    private struct State {
        var parts: Parts?
        var running = false
        var onChange: (@Sendable (CaptureInputChange) -> Void)?
    }

    private typealias ListenerBlock =
        @Sendable @convention(block) (UInt32, UnsafePointer<AudioObjectPropertyAddress>) -> Void

    private let state = Mutex(State())
    /// Serial queue for the `coreaudiod` restart listener.
    private let listenerQueue = DispatchQueue(label: "io.github.camkeith.halo.capture.coreaudio")
    /// Held as a block value so the same block is removed that was added (a Swift closure passed twice
    /// would be bridged to two different blocks).
    private let restartListener: Mutex<ListenerBlock?> = Mutex(nil)

    private static var serviceRestarted: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyServiceRestarted, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
    }

    init() {}

    deinit { tearDown() }

    var onConfigurationChange: (@Sendable (CaptureInputChange) -> Void)? {
        get { state.withLock { $0.onChange } }
        set { state.withLock { $0.onChange = newValue } }
    }

    /// Builds a new engine pinned to `deviceID`, with the sink attached and prepared, input not running.
    /// Replaces an earlier engine.
    func build(deviceID: AudioObjectID?, receiver: (CaptureFormat) -> CaptureReceiver) throws -> CaptureFormat {
        tearDown()
        let format = try state.withLock { state -> CaptureFormat in
            let engine = AVAudioEngine()
            let input = engine.inputNode
            let format = try MicrophoneCapture.pinnedFormat(
                deviceID: deviceID,
                hasDefaultInput: { InputDevice.defaultInputID() != nil },
                pin: { deviceID in
                    guard let unit = input.audioUnit else { return kAudioUnitErr_Uninitialized }
                    var deviceID = deviceID
                    return AudioUnitSetProperty(
                        unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &deviceID,
                        UInt32(MemoryLayout<AudioObjectID>.size))
                },
                readFormat: { input.outputFormat(forBus: 0) })
            let captureFormat = CaptureFormat(sampleRate: format.sampleRate, channelCount: Int(format.channelCount))
            let sink = AVAudioSinkNode(receiverBlock: receiver(captureFormat))
            engine.attach(sink)
            engine.connect(input, to: sink, format: format)
            engine.prepare()
            let observer = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
            ) { [weak self] _ in
                self?.configurationChanged()
            }
            state.parts = Parts(
                engine: engine, observer: observer, pinned: deviceID, device: deviceID ?? InputDevice.defaultInputID())
            state.running = false
            return captureFormat
        }
        addRestartListener()
        return format
    }

    func start() throws {
        try state.withLock { state in
            guard let parts = state.parts else { throw MicrophoneCaptureError.noInputDevice }
            guard !state.running else { return }
            try parts.engine.start()
            state.running = true
        }
    }

    /// Stops the IO and prepares the engine again, so the next `start()` is as quick as the first and
    /// the input is not running in between.
    func stop() {
        state.withLock { state in
            guard let parts = state.parts, state.running else { return }
            state.running = false
            parts.engine.stop()
            parts.engine.prepare()
        }
    }

    func tearDown() {
        removeRestartListener()
        let parts = state.withLock { state -> sending Parts? in
            state.running = false
            return state.parts.take()
        }
        guard let parts else { return }
        if let observer = parts.observer { NotificationCenter.default.removeObserver(observer) }
        parts.engine.stop()
    }

    /// Forwards a configuration change unless the engine is still on its device and in the right state:
    /// pinning the unit posts one change by itself, and rebuilding for it would pin again and loop
    /// (add-dictation task 5.4).
    private func configurationChanged() {
        let handler = state.withLock { state -> (@Sendable (CaptureInputChange) -> Void)? in
            guard let parts = state.parts else { return nil }
            let target = parts.pinned.flatMap { Self.isAlive($0) ? $0 : nil } ?? InputDevice.defaultInputID()
            let unchanged = target == parts.device && (!state.running || parts.engine.isRunning)
            return unchanged ? nil : state.onChange
        }
        handler?(.configuration)
    }

    private func addRestartListener() {
        let block: ListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            self.state.withLock { $0.onChange }?(.serviceRestarted)
        }
        var address = Self.serviceRestarted
        guard
            AudioObjectAddPropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address, listenerQueue, block) == noErr
        else { return }
        restartListener.withLock { $0 = block }
    }

    private func removeRestartListener() {
        guard let block = restartListener.withLock({ $0.take() }) else { return }
        var address = Self.serviceRestarted
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, listenerQueue, block)
    }

    /// Whether a pinned device is still connected (`kAudioDevicePropertyDeviceIsAlive`).
    private static func isAlive(_ device: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var alive: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &alive) == noErr && alive != 0
    }
}

extension EngineInput {
    /// The live sleep seam (add-always-on D6): audio input can keep a Mac awake, so while only Always-on demands
    /// input the hub sets `kAudioHardwarePropertySleepingIsAllowed` to 1 for this process, and when another demand
    /// joins or the input stops it puts back the value it found. The hub calls it on its drain thread only.
    static func liveSleepingAllowed() -> @Sendable (Bool) -> Void {
        let saved = Mutex<UInt32?>(nil)
        return { allow in
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertySleepingIsAllowed, mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain)
            let system = AudioObjectID(kAudioObjectSystemObject)
            let size = UInt32(MemoryLayout<UInt32>.size)
            if allow {
                var current: UInt32 = 0
                var read = size
                guard AudioObjectGetPropertyData(system, &address, 0, nil, &read, &current) == noErr else { return }
                saved.withLock { $0 = current }
                var value: UInt32 = 1
                let status = AudioObjectSetPropertyData(system, &address, 0, nil, size, &value)
                if status != noErr {
                    HaloLog.app.notice("capture sleepAllowed failed code=\(status, privacy: .public)")
                }
            } else {
                guard var previous = saved.withLock({ $0.take() }) else { return }
                _ = AudioObjectSetPropertyData(system, &address, 0, nil, size, &previous)
            }
        }
    }
}
