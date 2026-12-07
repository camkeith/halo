import CoreAudio
import Darwin
import Foundation
import HaloPlatform
import Synchronization

/// A `SystemAudioSource` that never touches Core Audio (add-meeting-capture D22): fixture samples, looped, on a
/// host-time clock that starts at `startHostTime` and advances one chunk per step whether or not a chunk is
/// delivered (a stall or a stopped source still lets time pass).
///
/// Stepped mode: `step(_:)` delivers chunks synchronously. Paced mode (`paced: true`): `start()` begins a task that
/// steps one chunk per chunk duration in real time until `stop()`.
final class SyntheticSystemAudio: SystemAudioSource {
    private struct State {
        var running = false
        var stalled = false
        var zeros = false
        var position = 0
        var discontinuityNext = false
        var generation = 0
        var starts = 0
        var stops = 0
        var startError: (any Error)?
    }

    let chunks: AsyncStream<TimedChunk>
    let events: AsyncStream<SystemAudioEvent>
    let startHostTime: UInt64
    let chunkSize: Int
    private let fixture: [Float]
    private let paced: Bool
    private let chunkContinuation: AsyncStream<TimedChunk>.Continuation
    private let eventContinuation: AsyncStream<SystemAudioEvent>.Continuation
    private let state = Mutex(State())

    init(
        fixture: [Float] = SyntheticSystemAudio.tone, startHostTime: UInt64 = mach_absolute_time(),
        chunkSize: Int = 1_600, paced: Bool = false
    ) {
        self.fixture = fixture.isEmpty ? [0] : fixture
        self.startHostTime = startHostTime
        self.chunkSize = chunkSize
        self.paced = paced
        (chunks, chunkContinuation) = AsyncStream.makeStream(of: TimedChunk.self)
        (events, eventContinuation) = AsyncStream.makeStream(of: SystemAudioEvent.self)
    }

    deinit {
        chunkContinuation.finish()
        eventContinuation.finish()
    }

    /// 1 s of a 440 Hz tone at 16 kHz.
    static let tone: [Float] = (0..<16_000).map { Float(sin(Double($0) * 2 * .pi * 440 / 16_000)) * 0.3 }

    // MARK: SystemAudioSource

    func start() throws {
        let generation = try state.withLock { state -> Int in
            state.starts += 1
            if let error = state.startError {
                state.startError = nil
                throw error
            }
            state.running = true
            state.generation += 1
            return state.generation
        }
        if paced { runPaced(generation: generation) }
    }

    func stop() {
        state.withLock { state in
            state.stops += 1
            state.running = false
            state.generation += 1
        }
    }

    // MARK: Test controls

    /// Advances the clock by `count` chunks, delivering each while running and not stalled. Returns the number
    /// delivered.
    @discardableResult
    func step(_ count: Int = 1) -> Int {
        var delivered = 0
        for _ in 0..<count {
            let chunk = state.withLock { state -> TimedChunk? in
                defer { state.position += chunkSize }
                guard state.running, !state.stalled else { return nil }
                let samples =
                    state.zeros
                    ? [Float](repeating: 0, count: chunkSize)
                    : (0..<chunkSize).map { fixture[(state.position + $0) % fixture.count] }
                let chunk = TimedChunk(
                    samples: samples, hostTime: hostTime(atSample: state.position),
                    discontinuity: state.discontinuityNext)
                state.discontinuityNext = false
                return chunk
            }
            if let chunk {
                chunkContinuation.yield(chunk)
                delivered += 1
            }
        }
        return delivered
    }

    /// Delivers `seconds` of exact zeros (a denied tap, or a call app rendering digital silence).
    @discardableResult
    func deliverZeros(seconds: Double) -> Int {
        state.withLock { $0.zeros = true }
        defer { state.withLock { $0.zeros = false } }
        return step(Int((seconds * 16_000 / Double(chunkSize)).rounded()))
    }

    /// Stops delivering while time passes, until `resume(rebuilt:)`.
    func stall() {
        state.withLock { $0.stalled = true }
    }

    /// Delivers again; with a reason, as after a rebuild: the event is posted and the next chunk is a discontinuity.
    func resume(rebuilt reason: SystemAudioRebuildReason? = nil) {
        state.withLock { state in
            state.stalled = false
            if reason != nil { state.discontinuityNext = true }
        }
        if let reason { eventContinuation.yield(.rebuilt(reason)) }
    }

    /// A format change: the source rebuilds, posts `rebuilt(.format)`, and the next chunk is a discontinuity.
    func changeFormat() {
        state.withLock { $0.discontinuityNext = true }
        eventContinuation.yield(.rebuilt(.format))
    }

    /// Posts an event as the live source would.
    func post(_ event: SystemAudioEvent) {
        eventContinuation.yield(event)
    }

    /// The next `start()` throws `error` once.
    func failNextStart(with error: any Error) {
        state.withLock { $0.startError = error }
    }

    var isRunning: Bool { state.withLock { $0.running } }
    var starts: Int { state.withLock { $0.starts } }
    var stops: Int { state.withLock { $0.stops } }
    /// Samples of clock time since `startHostTime`.
    var position: Int { state.withLock { $0.position } }

    func hostTime(atSample sample: Int) -> UInt64 {
        startHostTime + SyntheticInput.ticks(seconds: Double(sample) / 16_000)
    }

    private func runPaced(generation: Int) {
        let period = Duration.seconds(Double(chunkSize) / 16_000)
        Task.detached { [weak self] in
            while true {
                try? await Task.sleep(for: period)
                guard let self, self.state.withLock({ $0.generation == generation }) else { return }
                self.step()
            }
        }
    }
}

/// A list of audio processes with running input and output flags (add-meeting-capture D22); `set` calls the
/// watcher's change callback as the live listeners would.
final class FakeProcessList: AudioProcessWatcher {
    private let list: Mutex<[AudioProcess]>
    private let onChange = Mutex<(@Sendable () -> Void)?>(nil)

    init(_ processes: [AudioProcess] = []) {
        list = Mutex(processes)
    }

    func processes() -> [AudioProcess] { list.withLock { $0 } }

    func set(_ processes: [AudioProcess]) {
        list.withLock { $0 = processes }
        onChange.withLock { $0 }?()
    }

    func startWatching(_ onChange: @escaping @Sendable () -> Void) {
        self.onChange.withLock { $0 = onChange }
    }

    func stopWatching() {
        onChange.withLock { $0 = nil }
    }

    /// One process with the given flags.
    static func process(
        _ bundleID: String, pid: pid_t = 900, input: Bool = false, output: Bool = false
    ) -> AudioProcess {
        AudioProcess(
            objectID: AudioObjectID(pid), pid: pid, bundleID: bundleID, runsInput: input, runsOutput: output)
    }
}
