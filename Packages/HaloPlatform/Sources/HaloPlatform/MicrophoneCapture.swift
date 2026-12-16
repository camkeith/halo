import AVFoundation
import AudioToolbox
import Synchronization

public enum MicrophoneCaptureError: Error, Sendable, Equatable {
    /// No default input device, or its format has a sample rate or channel count of 0.
    case noInputDevice
}

public enum MicrophoneCaptureEvent: Sendable, Equatable {
    /// The input changed and the engine was rebuilt on the new format (started again when it was running).
    case deviceChanged
    /// The default input went away; capture stopped.
    case noInputDevice
}

/// The capture the onboarding model and the dictation controller drive (add-permissions-onboarding D10, add-dictation
/// D6). `MicrophoneCapture` is the real one; tests pass a fake, so no test opens the microphone. Main actor, like
/// both of its callers.
@MainActor public protocol MicrophoneCapturing: AnyObject {
    /// The smoothed input level in dBFS.
    var level: Double { get }
    /// Dual-band meter, gate edge and digital silence (add-notch-island D3).
    var meterReading: CaptureMeterReading { get }
    /// Realtime-safe hook for the closed-to-open gate edge. The audio thread may call it.
    func setGateOpenedHook(_ hook: (@Sendable () -> Void)?)
    /// Device changes and the loss of the input device.
    var events: AsyncStream<MicrophoneCaptureEvent> { get }
    /// The host time (mach ticks) of the first buffer since the last `start()`, nil until it arrives.
    var firstBufferHostTime: UInt64? { get }
    /// Pins the next `prepare()` or `start()` to the input with this UID; nil follows the system default input.
    func select(deviceUID: String?)
    /// Builds the engine and its tap without starting the input, so the microphone indicator stays off.
    func prepare() throws
    func start() throws
    /// Stops the input and ends any recording.
    func stop()
    /// Stops the input but keeps the recording open; `start()` continues it.
    func pauseInput()
    /// Starts collecting 16 kHz mono chunks from the running capture, in order.
    func beginRecording() -> AsyncStream<[Float]>
    /// Flushes the last chunk and ends the stream.
    func endRecording()
    /// Ends the stream once it holds the audio up to `hostTime` (mach ticks), keeping nothing after it
    /// (add-capture-hub D7).
    func finishRecording(through hostTime: UInt64) async
}

/// An input device's level and, while recording, its audio as 16 kHz mono Float32 (add-permissions-onboarding D10,
/// add-dictation D6).
///
/// The engine, converter, level and recording state live in one `Mutex` (D3 "Swift 6 shapes"). An engine is built,
/// prepared and started under the lock (it has no tap until then, and a started tap only waits for the lock).
/// Teardown (`removeTap`, `stop`) takes the engine out of the state first and runs without the lock, because the tap
/// block takes the lock and `removeTap` can wait for a running tap block. The tap holds this object, so call `stop()`
/// to release it.
public final class MicrophoneCapture: Sendable {
    /// Samples per chunk yielded while recording: 100 ms at 16 kHz.
    public static let chunkSize = 1_600
    /// The level when there is no signal.
    public static let floor = -100.0
    /// `HaloTokens.Motion.liveAttack` and `liveRelease` (DESIGN.md motion tokens), in seconds.
    static let attack = 0.015
    static let release = 0.12

    private struct EngineParts {
        var engine: AVAudioEngine
        var converter: AVAudioConverter
        var observer: (any NSObjectProtocol)?
        /// The device the engine was built on: the pinned device, or the default input when nothing is pinned.
        var device: AudioObjectID?
    }

    private struct State {
        /// Built and prepared; running when `running` is true.
        var parts: EngineParts?
        var running = false
        /// The device to pin (`kAudioDevicePropertyDeviceUID`); nil follows the system default input.
        var deviceUID: String?
        var level = MicrophoneCapture.floor
        var meter = CaptureMeter()
        var meterReading = CaptureMeterReading(
            lowDBFS: MicrophoneCapture.floor, highDBFS: MicrophoneCapture.floor, gateOpened: false,
            gateOpen: false, digitalSilence: false)
        var recording: AsyncStream<[Float]>.Continuation?
        var pending: [Float] = []
        var firstBufferHostTime: UInt64?
    }

    private let state = Mutex(State())
    /// Invoked on the audio thread only on the gate-open edge (add-notch-island 12.3).
    private let gateOpenedHook = Mutex<(@Sendable () -> Void)?>(nil)
    /// Device changes and the loss of the input device.
    public let events: AsyncStream<MicrophoneCaptureEvent>
    private let eventContinuation: AsyncStream<MicrophoneCaptureEvent>.Continuation

    public init() {
        (events, eventContinuation) = AsyncStream.makeStream(of: MicrophoneCaptureEvent.self)
    }

    deinit {
        eventContinuation.finish()
    }

    /// The smoothed input level in dBFS, `floor` when stopped.
    public var level: Double { state.withLock { $0.level } }

    /// Dual-band meter, gate edge and digital silence from the latest tap buffer.
    public var meterReading: CaptureMeterReading { state.withLock { $0.meterReading } }

    /// Installs the gate-open wake. Pass nil to clear it. The hook must stay realtime-safe.
    public func setGateOpenedHook(_ hook: (@Sendable () -> Void)?) {
        gateOpenedHook.withLock { $0 = hook }
    }

    /// The host time (mach ticks) of the first buffer since the last `start()`, nil until it arrives (D6
    /// `keyToAudioMs`).
    public var firstBufferHostTime: UInt64? { state.withLock { $0.firstBufferHostTime } }

    /// Pins the next `prepare()` or `start()` to the input with this UID; nil follows the system default input. A UID
    /// that is not connected then follows the system default too. The system default input never changes (D6).
    public func select(deviceUID: String?) {
        state.withLock { $0.deviceUID = deviceUID }
    }

    /// Builds a new engine on the selected device, installs the tap and prepares the engine without starting it, so
    /// the input stays off (D6). Replaces an earlier prepared engine; does nothing while running. Throws
    /// `noInputDevice` before any tap is installed when there is no usable input.
    public func prepare() throws {
        if let old = state.withLock({ state -> sending EngineParts? in state.running ? nil : state.parts.take() }) {
            Self.tearDown(old)
        }
        try state.withLock { state in
            guard !state.running, state.parts == nil else { return }
            state.parts = try makeParts(deviceUID: state.deviceUID)
        }
    }

    /// Starts the prepared engine, preparing it first when needed. Throws `noInputDevice` before any tap is installed
    /// when there is no usable input. Calling it while running does nothing.
    public func start() throws {
        try state.withLock { state in
            guard !state.running else { return }
            if state.parts == nil { state.parts = try makeParts(deviceUID: state.deviceUID) }
            guard let parts = state.parts else { return }
            state.firstBufferHostTime = nil
            do {
                try parts.engine.start()
            } catch {
                // Never started, so no tap block runs and teardown cannot wait for one.
                state.parts = nil
                Self.tearDown(parts)
                throw error
            }
            state.running = true
        }
    }

    /// Stops the tap and the engine and finishes any recording.
    public func stop() {
        endRecording()
        guard let parts = takeParts(stopping: true) else { return }
        Self.tearDown(parts)
    }

    /// Stops and tears down the engine but keeps the recording stream and its pending samples; `start()` continues
    /// the same stream (D6 "Pause"). The converter's remaining samples join the pending ones.
    public func pauseInput() {
        let parts = state.withLock { state -> sending EngineParts? in
            let parts = state.parts.take()
            state.running = false
            state.level = Self.floor
            state.meter.reset()
            state.meterReading = CaptureMeterReading(
                lowDBFS: Self.floor, highDBFS: Self.floor, gateOpened: false, gateOpen: false,
                digitalSilence: false)
            if state.recording != nil, let converter = parts?.converter {
                state.pending += Self.flush(converter)
            }
            return parts
        }
        if let parts { Self.tearDown(parts) }
    }

    /// Starts collecting audio; chunks of `chunkSize` samples arrive in order. Ends any earlier recording.
    public func beginRecording() -> AsyncStream<[Float]> {
        let (stream, continuation) = AsyncStream.makeStream(of: [Float].self)
        state.withLock { state in
            state.recording?.finish()
            state.parts?.converter.reset()
            state.pending = []
            state.recording = continuation
        }
        return stream
    }

    /// Flushes the converter, yields the remaining samples and finishes the stream.
    public func endRecording() {
        state.withLock { state in
            guard let continuation = state.recording else { return }
            if let converter = state.parts?.converter {
                state.pending += Self.flush(converter)
                converter.reset()
            }
            if !state.pending.isEmpty { continuation.yield(state.pending) }
            continuation.finish()
            state.recording = nil
            state.pending = []
        }
    }

    /// The legacy finish: waits the fixed 100 ms tail the dictation controller used to wait, then ends the stream
    /// (add-capture-hub D7, D11). `hostTime` is not used; this path is the paired check's baseline.
    public func finishRecording(through hostTime: UInt64) async {
        try? await Task.sleep(for: .milliseconds(100))
        endRecording()
    }

    /// Adds converted samples to the recording and yields every full chunk. Testable without a microphone.
    func append(converted samples: [Float]) {
        state.withLock { state in Self.append(samples, to: &state) }
    }

    private static func append(_ samples: [Float], to state: inout State) {
        guard let continuation = state.recording else { return }
        state.pending += samples
        while state.pending.count >= chunkSize {
            continuation.yield(Array(state.pending.prefix(chunkSize)))
            state.pending.removeFirst(chunkSize)
        }
    }

    // MARK: Engine

    /// Takes the engine parts out of the state, so `removeTap` and `stop` run without the lock.
    private func takeParts(stopping: Bool) -> EngineParts? {
        state.withLock { state -> sending EngineParts? in
            if stopping {
                state.running = false
                state.level = Self.floor
                state.meter.reset()
                state.meterReading = CaptureMeterReading(
                    lowDBFS: Self.floor, highDBFS: Self.floor, gateOpened: false, gateOpen: false,
                    digitalSilence: false)
            }
            return state.parts.take()
        }
    }

    /// A new engine pinned to the device, with the tap installed, prepared and not started. Called with the lock
    /// held: the new engine has no tap until here, so nothing can be waiting on the lock inside an engine call.
    private func makeParts(deviceUID: String?) throws -> sending EngineParts {
        let engine = AVAudioEngine()
        let pinned = deviceUID.flatMap(InputDevice.objectID(uid:))
        let converter = try installTap(on: engine, deviceID: pinned)
        engine.prepare()
        let observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            self?.configurationChanged()
        }
        return EngineParts(
            engine: engine, converter: converter, observer: observer, device: pinned ?? InputDevice.defaultInputID())
    }

    /// Pins the input unit, validates the format and installs the level and recording tap; returns the 16 kHz
    /// converter.
    private func installTap(on engine: AVAudioEngine, deviceID: AudioObjectID?) throws -> AVAudioConverter {
        let input = engine.inputNode
        let format = try Self.pinnedFormat(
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
        guard let converter = Self.makeConverter(from: format) else { throw MicrophoneCaptureError.noInputDevice }
        input.installTap(onBus: 0, bufferSize: 1_024, format: format) { [self] buffer, when in
            process(buffer, hostTime: when.isHostTimeValid ? when.hostTime : mach_absolute_time())
        }
        return converter
    }

    /// Pins `deviceID` (when given) before the format is read, then validates the format (D6, K19): pinning can
    /// change the format, and `installTap` with a format of 0 Hz or 0 channels raises an Objective-C exception
    /// (add-permissions-onboarding K18). Without a device to pin, the system default input must exist.
    static func pinnedFormat(
        deviceID: AudioObjectID?, hasDefaultInput: () -> Bool, pin: (AudioObjectID) -> OSStatus,
        readFormat: () -> AVAudioFormat
    ) throws -> AVAudioFormat {
        if let deviceID {
            guard pin(deviceID) == noErr else { throw MicrophoneCaptureError.noInputDevice }
        } else {
            guard hasDefaultInput() else { throw MicrophoneCaptureError.noInputDevice }
        }
        let format = readFormat()
        try validate(sampleRate: format.sampleRate, channelCount: format.channelCount)
        return format
    }

    /// The input changed: replace the engine with one on the new device and format (started again when it ran), or
    /// report that there is no device.
    private func configurationChanged() {
        // Pinning the input unit itself posts one configuration change (checked on macOS 26.1 in task 5.4); rebuilding
        // for it would pin again and loop. Keep an engine that is still on its device and still in the right state.
        let unchanged = state.withLock { state -> Bool in
            guard let parts = state.parts else { return false }
            let target = state.deviceUID.flatMap(InputDevice.objectID(uid:)) ?? InputDevice.defaultInputID()
            return target == parts.device && (!state.running || parts.engine.isRunning)
        }
        if unchanged { return }
        guard let old = takeParts(stopping: false) else { return }
        Self.tearDown(old)
        do {
            let rebuilt = try state.withLock { state -> Bool in
                guard state.parts == nil else { return false }
                state.parts = try makeParts(deviceUID: state.deviceUID)
                if state.running {
                    try state.parts?.engine.start()
                    state.pending = []
                }
                return true
            }
            if rebuilt { eventContinuation.yield(.deviceChanged) }
        } catch {
            stop()
            eventContinuation.yield(.noInputDevice)
        }
    }

    private static func tearDown(_ parts: EngineParts) {
        if let observer = parts.observer { NotificationCenter.default.removeObserver(observer) }
        parts.engine.inputNode.removeTap(onBus: 0)
        parts.engine.stop()
    }

    /// The tap block (audio tap thread): update the level and, while recording, convert and yield.
    private func process(_ buffer: AVAudioPCMBuffer, hostTime: UInt64) {
        let frames = Int(buffer.frameLength)
        let channel = buffer.floatChannelData.map { UnsafeBufferPointer(start: $0[0], count: frames) }
        let rms = channel.map(Self.rms) ?? 0
        let seconds = Double(frames) / buffer.format.sampleRate
        let samples = channel.map(Array.init) ?? []
        let opened = state.withLock { state -> Bool in
            // A block still in flight after `stop()` or `pauseInput()` took the engine away.
            guard state.running, let converter = state.parts?.converter else { return false }
            if state.firstBufferHostTime == nil { state.firstBufferHostTime = hostTime }
            state.level = Self.smooth(previous: state.level, target: Self.dBFS(rms: rms), dt: seconds)
            let reading = state.meter.process(samples: samples, durationSeconds: seconds)
            state.meterReading = reading
            if state.recording != nil {
                Self.append(Self.convert(buffer, using: converter), to: &state)
            }
            return reading.gateOpened
        }
        if opened {
            let hook = gateOpenedHook.withLock { $0 }
            hook?()
        }
    }

    // MARK: Pure helpers

    /// Throws `noInputDevice` for a format with a sample rate or channel count of 0.
    public static func validate(sampleRate: Double, channelCount: UInt32) throws {
        guard sampleRate > 0, channelCount > 0 else { throw MicrophoneCaptureError.noInputDevice }
    }

    /// Root mean square of the samples; 0 for none.
    public static func rms(_ samples: some Collection<Float>) -> Double {
        guard !samples.isEmpty else { return 0 }
        let sum = samples.reduce(0.0) { $0 + Double($1) * Double($1) }
        return (sum / Double(samples.count)).squareRoot()
    }

    /// Level in dBFS, never below `floor`.
    public static func dBFS(rms: Double) -> Double {
        guard rms > 0 else { return floor }
        return max(floor, 20 * log10(rms))
    }

    /// One-pole smoothing toward `target` over `dt` seconds: `attack` when rising, `release` when falling.
    public static func smooth(previous: Double, target: Double, dt: Double) -> Double {
        let timeConstant = target > previous ? attack : release
        let next = previous + (target - previous) * (1 - exp(-dt / timeConstant))
        return max(floor, next)
    }

    /// The 16 kHz mono Float32 format sent to the speech service.
    public static let speechFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

    /// A converter from the input format to `speechFormat`, mixing all channels down to one.
    public static func makeConverter(from format: AVAudioFormat) -> AVAudioConverter? {
        let converter = AVAudioConverter(from: format, to: speechFormat)
        converter?.downmix = true
        return converter
    }

    /// Converts one input buffer; the converter keeps a few samples for the next call or `flush`.
    public static func convert(_ buffer: AVAudioPCMBuffer, using converter: AVAudioConverter) -> [Float] {
        // The converter's input block is `@Sendable`, so it is handed a fresh copy behind a `Mutex`.
        guard let copy = copy(buffer) else { return [] }
        let input = Mutex<AVAudioPCMBuffer?>(copy)
        let ratio = converter.outputFormat.sampleRate / converter.inputFormat.sampleRate
        return drain(converter, capacity: AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64) { status in
            let next = input.withLock { $0.take() }
            status.pointee = next == nil ? .noDataNow : .haveData
            return next
        }
    }

    /// Ends the stream and returns the samples the converter still holds; `reset()` it before reuse.
    public static func flush(_ converter: AVAudioConverter) -> [Float] {
        drain(converter, capacity: 1_024) { status in
            status.pointee = .endOfStream
            return nil
        }
    }

    private static func drain(
        _ converter: AVAudioConverter, capacity: AVAudioFrameCount,
        input: @escaping @Sendable (UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer?
    ) -> [Float] {
        guard let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity) else {
            return []
        }
        var samples: [Float] = []
        while true {
            output.frameLength = 0
            let status = converter.convert(to: output, error: nil) { _, inputStatus in input(inputStatus) }
            if let data = output.floatChannelData, output.frameLength > 0 {
                samples += UnsafeBufferPointer(start: data[0], count: Int(output.frameLength))
            }
            // `haveData` means the output filled up and more may be waiting.
            guard status == .haveData else { return samples }
        }
    }

    /// A copy with no tie to `buffer`, built from sample arrays; the input format is the standard
    /// deinterleaved Float32 that `AVAudioEngine` taps deliver.
    private static func copy(_ buffer: AVAudioPCMBuffer) -> sending AVAudioPCMBuffer? {
        guard let data = buffer.floatChannelData else { return nil }
        let frames = Int(buffer.frameLength)
        let channels = (0..<Int(buffer.format.channelCount)).map {
            Array(UnsafeBufferPointer(start: data[$0], count: frames))
        }
        return makeBuffer(channels: channels, sampleRate: buffer.format.sampleRate)
    }

    /// A standard deinterleaved Float32 buffer holding `channels` (all the same length).
    static func makeBuffer(channels: [[Float]], sampleRate: Double) -> sending AVAudioPCMBuffer? {
        let frames = channels.first?.count ?? 0
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: UInt32(channels.count)),
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
            let data = buffer.floatChannelData
        else { return nil }
        buffer.frameLength = AVAudioFrameCount(frames)
        for (index, samples) in channels.enumerated() {
            data[index].update(from: samples, count: frames)
        }
        return buffer
    }
}

extension MicrophoneCapture: MicrophoneCapturing {}
