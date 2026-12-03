import AVFoundation
import Synchronization

public enum MicrophoneCaptureError: Error, Sendable, Equatable {
    /// No default input device, or its format has a sample rate or channel count of 0.
    case noInputDevice
}

public enum MicrophoneCaptureEvent: Sendable, Equatable {
    /// The default input changed and the tap now runs on the new device.
    case deviceChanged
    /// The default input went away; capture stopped.
    case noInputDevice
}

/// The default input's level and, while recording, its audio as 16 kHz mono Float32 (design.md D10).
///
/// The engine, converter, level and recording state live in one `Mutex` (D3 "Swift 6 shapes"). A new engine is
/// built and started under the lock (it has no tap until then). Teardown (`removeTap`, `stop`) takes the engine
/// out of the state first and runs without the lock, because the tap block takes the lock and `removeTap` can
/// wait for a running tap block. The tap holds this object, so call `stop()` to release it.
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
    }

    private struct State {
        var parts: EngineParts?
        var running = false
        var level = MicrophoneCapture.floor
        var recording: AsyncStream<[Float]>.Continuation?
        var pending: [Float] = []
    }

    private let state = Mutex(State())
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

    /// Starts the input tap on the default device. Throws `noInputDevice` before any tap is installed when there
    /// is no usable input. Calling it while running does nothing.
    public func start() throws {
        try state.withLock { state in
            guard !state.running else { return }
            state.parts = try makeParts()
            state.running = true
        }
    }

    /// Stops the tap and the engine and finishes any recording.
    public func stop() {
        endRecording()
        guard let parts = takeParts(stopping: true) else { return }
        Self.tearDown(parts)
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

    // MARK: Engine

    /// Takes the engine parts out of the state, so `removeTap` and `stop` run without the lock.
    private func takeParts(stopping: Bool) -> EngineParts? {
        state.withLock { state -> sending EngineParts? in
            if stopping {
                state.running = false
                state.level = Self.floor
            }
            return state.parts.take()
        }
    }

    /// A new engine with the tap installed and running. Called with the lock held: the new engine has no tap
    /// until here, so nothing can be waiting on the lock inside an engine call.
    private func makeParts() throws -> sending EngineParts {
        let engine = AVAudioEngine()
        let converter = try installTap(on: engine)
        do {
            try engine.start()
        } catch {
            engine.inputNode.removeTap(onBus: 0)
            throw error
        }
        let observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            self?.configurationChanged()
        }
        return EngineParts(engine: engine, converter: converter, observer: observer)
    }

    /// Validates the input format and installs the level and recording tap; returns the 16 kHz converter.
    private func installTap(on engine: AVAudioEngine) throws -> AVAudioConverter {
        // `installTap` with a format of 0 Hz or 0 channels raises an Objective-C exception (K18).
        guard InputDevice.current() != nil else { throw MicrophoneCaptureError.noInputDevice }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        try Self.validate(sampleRate: format.sampleRate, channelCount: format.channelCount)
        guard let converter = Self.makeConverter(from: format) else { throw MicrophoneCaptureError.noInputDevice }
        input.installTap(onBus: 0, bufferSize: 1_024, format: format) { [self] buffer, _ in
            process(buffer)
        }
        return converter
    }

    /// The default input changed: replace the engine with one on the new format, or report that there is no
    /// device.
    private func configurationChanged() {
        guard let old = takeParts(stopping: false) else { return }
        Self.tearDown(old)
        do {
            let restarted = try state.withLock { state -> Bool in
                guard state.running, state.parts == nil else { return false }
                state.parts = try makeParts()
                state.pending = []
                return true
            }
            if restarted { eventContinuation.yield(.deviceChanged) }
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
    private func process(_ buffer: AVAudioPCMBuffer) {
        let frames = Int(buffer.frameLength)
        let rms = buffer.floatChannelData.map { Self.rms(UnsafeBufferPointer(start: $0[0], count: frames)) } ?? 0
        let seconds = Double(frames) / buffer.format.sampleRate
        state.withLock { state in
            state.level = Self.smooth(previous: state.level, target: Self.dBFS(rms: rms), dt: seconds)
            guard let continuation = state.recording, let converter = state.parts?.converter else { return }
            state.pending += Self.convert(buffer, using: converter)
            while state.pending.count >= Self.chunkSize {
                continuation.yield(Array(state.pending.prefix(Self.chunkSize)))
                state.pending.removeFirst(Self.chunkSize)
            }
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
