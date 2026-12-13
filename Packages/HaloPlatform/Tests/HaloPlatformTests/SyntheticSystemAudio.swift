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
        var recording: SystemAudioRecording.Sender?
        var stalled = false
        var zeros = false
        var position = 0
        var discontinuityNext = false
        var generation = 0
        var startRequests = 0
        var starts = 0
        var stops = 0
        var startError: (any Error)?
    }

    let startHostTime: UInt64
    let chunkSize: Int
    private let fixture: [Float]
    private let paced: Bool
    private let state = Mutex(State())

    init(
        fixture: [Float] = SyntheticSystemAudio.tone, startHostTime: UInt64 = mach_absolute_time(),
        chunkSize: Int = 1_600, paced: Bool = false
    ) {
        self.fixture = fixture.isEmpty ? [0] : fixture
        self.startHostTime = startHostTime
        self.chunkSize = chunkSize
        self.paced = paced
    }

    deinit {
        state.withLock { $0.recording?.finish() }
    }

    /// 1 s of a 440 Hz tone at 16 kHz.
    static let tone: [Float] = (0..<16_000).map { Float(sin(Double($0) * 2 * .pi * 440 / 16_000)) * 0.3 }

    // MARK: SystemAudioSource

    func start() throws -> SystemAudioRecording {
        let (recording, generation) = try state.withLock { state -> (SystemAudioRecording.Sender, Int?) in
            state.startRequests += 1
            if let recording = state.recording { return (recording, nil) }
            state.starts += 1
            if let error = state.startError {
                state.startError = nil
                throw error
            }
            let recording = SystemAudioRecording.Sender()
            state.recording = recording
            state.discontinuityNext = false
            state.generation += 1
            return (recording, state.generation)
        }
        if paced, let generation { runPaced(generation: generation) }
        return recording.recording
    }

    func stop() {
        state.withLock { state in
            state.stops += 1
            state.recording?.finish()
            state.recording = nil
            state.generation += 1
        }
    }

    // MARK: Test controls

    /// Advances the clock by `count` chunks, delivering each while running and not stalled. Returns the number
    /// delivered.
    @discardableResult
    func step(_ count: Int = 1) -> Int {
        step(count, generation: nil)
    }

    private func step(_ count: Int, generation: Int?) -> Int {
        var delivered = 0
        for _ in 0..<count {
            let sent = state.withLock { state -> Bool in
                if let generation, generation != state.generation { return false }
                defer { state.position += chunkSize }
                guard let recording = state.recording, !state.stalled else { return false }
                let samples =
                    state.zeros
                    ? [Float](repeating: 0, count: chunkSize)
                    : (0..<chunkSize).map { fixture[(state.position + $0) % fixture.count] }
                let chunk = TimedChunk(
                    samples: samples, hostTime: hostTime(atSample: state.position),
                    discontinuity: state.discontinuityNext)
                state.discontinuityNext = false
                recording.chunks.yield(chunk)
                return true
            }
            if sent { delivered += 1 }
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
            if let reason {
                state.discontinuityNext = true
                state.recording?.events.yield(.rebuilt(reason))
            }
        }
    }

    /// A format change: the source rebuilds, posts `rebuilt(.format)`, and the next chunk is a discontinuity.
    func changeFormat() {
        state.withLock {
            $0.discontinuityNext = true
            $0.recording?.events.yield(.rebuilt(.format))
        }
    }

    /// Posts an event as the live source would.
    func post(_ event: SystemAudioEvent) {
        state.withLock { state in
            state.recording?.events.yield(event)
            if event == .unavailable {
                state.recording?.finish()
                state.recording = nil
                state.generation += 1
            }
        }
    }

    /// The next `start()` throws `error` once.
    func failNextStart(with error: any Error) {
        state.withLock { $0.startError = error }
    }

    var isRunning: Bool { state.withLock { $0.recording != nil } }
    var startRequests: Int { state.withLock { $0.startRequests } }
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
                _ = self.step(1, generation: generation)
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
