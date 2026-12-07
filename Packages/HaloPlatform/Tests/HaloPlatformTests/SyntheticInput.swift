import AVFoundation
import CoreAudio
import Darwin
import Foundation
import Synchronization

@testable import HaloPlatform

/// A `CaptureInput` that never touches CoreAudio (add-capture-hub D15).
///
/// Stepped mode: `deliver(cycles:samples:hostTimes:)` calls the receiver synchronously, as the audio
/// thread would, only while the input runs and is not stalled. Paced mode (set `pacing` before
/// `start()`): a thread waits the simulated start delay, then emits one cycle per period with
/// `mach_wait_until`, stamping each cycle with the host time of its first frame and handing it over
/// one period later, as hardware does. The receiver is called under the input's lock, so once
/// `stop()` or `tearDown()` returns it is not called again until the next `start()`.
final class SyntheticInput: CaptureInput {
    struct Pacing: Sendable {
        var framesPerCycle = 512
        /// Start to the first frame's host time (the measured engine start is about 48 ms).
        var startDelay: Duration = .milliseconds(48)
    }

    private struct State {
        var format: CaptureFormat
        var receiver: CaptureReceiver?
        var onChange: (@Sendable (CaptureInputChange) -> Void)?
        var running = false
        var stalled = false
        var startError: (any Error)?
        var buildError: (any Error)?
        var pacing: Pacing?
        /// Bumped by every start, stop and teardown, so a paced thread from an earlier start exits.
        var generation = 0
        /// Frames delivered since the last `build`, the source of the signal's sample index.
        var frame = 0
        var nextHostTime: UInt64 = 0
        var builds: [AudioObjectID?] = []
        var starts = 0
        var stops = 0
        var tearDowns = 0
    }

    private let state: Mutex<State>
    /// The test signal: the input's frame index since the last `build` to a sample value, the same on
    /// every channel.
    let signal: @Sendable (Int) -> Float
    /// When set, the test signal is a function of each frame's host time instead (the paired check's
    /// utterance, placed relative to a key-down).
    let timedSignal: (@Sendable (UInt64) -> Float)?

    init(
        sampleRate: Double = 48_000, channelCount: Int = 1, pacing: Pacing? = nil,
        signal: @escaping @Sendable (Int) -> Float = { _ in 0 }, timedSignal: (@Sendable (UInt64) -> Float)? = nil
    ) {
        state = Mutex(State(format: CaptureFormat(sampleRate: sampleRate, channelCount: channelCount), pacing: pacing))
        self.signal = signal
        self.timedSignal = timedSignal
    }

    // MARK: CaptureInput

    var onConfigurationChange: (@Sendable (CaptureInputChange) -> Void)? {
        get { state.withLock { $0.onChange } }
        set { state.withLock { $0.onChange = newValue } }
    }

    func build(deviceID: AudioObjectID?, receiver: (CaptureFormat) -> CaptureReceiver) throws -> CaptureFormat {
        try state.withLock { state in
            state.builds.append(deviceID)
            if let error = state.buildError { throw error }
            state.receiver = receiver(state.format)
            state.running = false
            state.stalled = false
            state.generation += 1
            state.frame = 0
            return state.format
        }
    }

    func start() throws {
        let paced = try state.withLock { state -> (generation: Int, pacing: Pacing, format: CaptureFormat)? in
            state.starts += 1
            if let error = state.startError {
                state.startError = nil
                throw error
            }
            guard state.receiver != nil, !state.running else { return nil }
            state.running = true
            state.generation += 1
            state.nextHostTime = mach_absolute_time()
            guard let pacing = state.pacing else { return nil }
            return (state.generation, pacing, state.format)
        }
        if let paced { runPaced(generation: paced.generation, pacing: paced.pacing, format: paced.format) }
    }

    func stop() {
        state.withLock { state in
            state.stops += 1
            state.running = false
            state.generation += 1
        }
    }

    func tearDown() {
        state.withLock { state in
            state.tearDowns += 1
            state.running = false
            state.receiver = nil
            state.generation += 1
        }
    }

    // MARK: Test controls

    /// Delivers `cycles` cycles of `samples` frames each through the receiver, synchronously. Host
    /// times come from `hostTimes` (the cycle's index in this call to its first frame's host time) or,
    /// by default, continue from the last start at the input's rate. Returns the number of cycles the
    /// receiver got: none while stopped or stalled.
    @discardableResult
    func deliver(cycles: Int, samples: Int = 512, hostTimes: ((Int) -> UInt64)? = nil) -> Int {
        var delivered = 0
        for cycle in 0..<cycles {
            let sent = state.withLock { state -> Bool in
                guard state.running, !state.stalled, let receiver = state.receiver else { return false }
                let hostTime = hostTimes?(cycle) ?? state.nextHostTime
                emit(&state, receiver: receiver, frames: samples, hostTime: hostTime)
                return true
            }
            if sent { delivered += 1 }
        }
        return delivered
    }

    /// The device format the next `build` reports becomes `sampleRate`; then posts a configuration
    /// change, as a device switch would.
    func changeFormat(sampleRate: Double) {
        let handler = state.withLock { state in
            state.format.sampleRate = sampleRate
            return state.onChange
        }
        handler?(.configuration)
    }

    /// Stops delivering cycles while still running, until the next `build`.
    func stall() {
        state.withLock { $0.stalled = true }
    }

    /// Every `build` throws `error` (recorded in `builds` first) until this is called with nil, as when
    /// the device is gone.
    func failBuilds(with error: (any Error)?) {
        state.withLock { $0.buildError = error }
    }

    /// The next `start()` throws `error` once.
    func failNextStart(with error: any Error) {
        state.withLock { $0.startError = error }
    }

    /// The device each `build` received, in order (nil is the system default input).
    var builds: [AudioObjectID?] { state.withLock { $0.builds } }
    var isRunning: Bool { state.withLock { $0.running } }
    var starts: Int { state.withLock { $0.starts } }
    var stops: Int { state.withLock { $0.stops } }
    var tearDowns: Int { state.withLock { $0.tearDowns } }

    // MARK: Delivery

    /// One cycle of `frames` frames on every channel through the receiver. Called with the lock held.
    private func emit(_ state: inout State, receiver: CaptureReceiver, frames: Int, hostTime: UInt64) {
        let values: [Float]
        if let timedSignal {
            let ticksPerFrame = Double(Self.ticks(seconds: 1)) / state.format.sampleRate
            values = (0..<frames).map { timedSignal(hostTime + UInt64(Double($0) * ticksPerFrame)) }
        } else {
            values = (0..<frames).map { signal(state.frame + $0) }
        }
        let channels = [[Float]](repeating: values, count: state.format.channelCount)
        withBufferList(channels) { list, _ in
            var stamp = AudioTimeStamp()
            stamp.mHostTime = hostTime
            stamp.mFlags = .hostTimeValid
            _ = receiver(&stamp, AVAudioFrameCount(frames), list)
        }
        state.frame += frames
        state.nextHostTime = hostTime + Self.ticks(seconds: Double(frames) / state.format.sampleRate)
    }

    private func runPaced(generation: Int, pacing: Pacing, format: CaptureFormat) {
        let period = Self.ticks(seconds: Double(pacing.framesPerCycle) / format.sampleRate)
        let first = mach_absolute_time() + Self.ticks(duration: pacing.startDelay)
        let thread = Thread { [weak self] in
            var hostTime = first
            while true {
                // A cycle is handed over when its last frame has been captured.
                mach_wait_until(hostTime + period)
                guard let self else { return }
                let alive = self.state.withLock { state -> Bool in
                    guard state.generation == generation, let receiver = state.receiver else { return false }
                    if !state.stalled {
                        self.emit(&state, receiver: receiver, frames: pacing.framesPerCycle, hostTime: hostTime)
                    }
                    return true
                }
                guard alive else { return }
                hostTime += period
            }
        }
        thread.name = "halo.synthetic-input"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    static func ticks(seconds: Double) -> UInt64 {
        let timebase = MachTimebase.live
        return UInt64((seconds * 1e9 * Double(timebase.denom) / Double(timebase.numer)).rounded())
    }

    static func ticks(duration: Duration) -> UInt64 {
        let (seconds, attoseconds) = duration.components
        return ticks(seconds: Double(seconds) + Double(attoseconds) / 1e18)
    }
}
