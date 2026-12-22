import AVFoundation
import CoreAudio
import Darwin
import Foundation
import HaloCore
import Synchronization

/// Who a hub client is (add-capture-hub D1). The role decides only who owns the device selection (D8)
/// and the drain's delivery order (D4).
public enum CaptureRole: Sendable, Equatable {
    /// Dictation: owns the device selection and is delivered to first.
    case dictation
    /// Every other consumer: onboarding, Try it, the Settings meter.
    case standard
    /// Always-on's reader (add-always-on D6): delivered last, never sets the device, and never holds back a
    /// device change, which it gets as a discontinuity. While only `.standing` clients demand input, the Mac may
    /// sleep.
    case standing
}

/// The hub's waits (add-capture-hub D7, D9). Tests pass short values.
struct CaptureTiming: Sendable {
    /// A finish that sees no cycle ends with what it has after this.
    var finishDeadline: Duration = .milliseconds(50)
    /// No IO cycle for this long while running is a stall, once the current start has delivered its first cycle.
    var stallTimeout: Duration = .milliseconds(500)
    /// No first IO cycle for this long after a start is a stall: a Bluetooth input can take over a second to
    /// deliver its first cycle, and that is a slow start, not a stall.
    var firstCycleTimeout: Duration = .seconds(2)
    /// A second stall within this window of a stall rebuild stops the input.
    var stallRepeatWindow: Duration = .seconds(2)
    /// Wait before the one retry of a failed start, which the drain runs (never the caller).
    var startRetryDelay: Duration = .milliseconds(250)

    static let standard = CaptureTiming()
}

/// How the hub finds devices: a selected UID to its object id, and the system default input.
/// Tests pass fixed answers, so no hub test reads CoreAudio.
struct CaptureDevices: Sendable {
    var resolve: @Sendable (String) -> AudioObjectID?
    var defaultInput: @Sendable () -> AudioObjectID?
    var uid: @Sendable (AudioObjectID) -> String? = { _ in nil }

    static let live = CaptureDevices(
        resolve: { InputDevice.objectID(uid: $0) }, defaultInput: { InputDevice.defaultInputID() },
        uid: { InputDevice.uid(of: $0) })
}

/// The drain's wake: the Mach semaphore the realtime block signals, and the counters the drain and the
/// tests share. The drain thread holds it strongly and the hub's `deinit` only marks it released, so the
/// semaphore is destroyed after the last waiter is gone and its name is never reused under a waiter. It also holds
/// the sleep seam, so the drain thread itself puts the sleep value back when the hub goes, and every call to the
/// seam is made on that thread.
final class CaptureDrainSignal: Sendable {
    let semaphore: semaphore_t
    /// `CaptureInputChange` bits posted by the input, handled on the drain.
    let changes = Atomic<Int>(0)
    /// `settle()` requests and the passes that completed them.
    let requested = Atomic<Int>(0)
    let completed = Atomic<Int>(0)
    /// Every return from the semaphore wait.
    let wakes = Atomic<Int>(0)
    let released = Atomic<Bool>(false)
    let exited = Atomic<Bool>(false)
    /// Lets the Mac sleep while the input runs (true), or puts back what it was (false). Drain thread only.
    let sleepingAllowed: @Sendable (Bool) -> Void
    /// The last value given to `sleepingAllowed`.
    let sleepAllowedApplied = Atomic<Bool>(false)

    init(sleepingAllowed: @escaping @Sendable (Bool) -> Void = { _ in }) {
        self.sleepingAllowed = sleepingAllowed
        var semaphore: semaphore_t = 0
        let result = semaphore_create(mach_task_self_, &semaphore, SYNC_POLICY_FIFO, 0)
        precondition(result == KERN_SUCCESS, "semaphore_create failed")
        self.semaphore = semaphore
    }

    deinit { semaphore_destroy(mach_task_self_, semaphore) }

    func signal() { semaphore_signal(semaphore) }

    /// Gives `allow` to the seam when it differs from the last value. Drain thread only.
    func applySleep(_ allow: Bool) {
        guard allow != sleepAllowedApplied.load(ordering: .sequentiallyConsistent) else { return }
        sleepAllowedApplied.store(allow, ordering: .sequentiallyConsistent)
        sleepingAllowed(allow)
    }
}

/// Halo's one microphone input and its independent readers (add-capture-hub D1 to D9, synthesis D32).
///
/// The input is Prepared at idle and runs only while a client demands it. A realtime sink block stages
/// each IO cycle (D3); the `halo.capture` drain thread meters it, converts it once to 16 kHz mono, keeps
/// 30 s of it in memory (D5) and pushes it to every open reader, `.dictation` first (D4). Control state
/// lives in one `Mutex`; the realtime block never takes it. Starting runs on the caller; stopping when
/// the last demand ends, rebuilds after a device change, and stall handling run on the drain thread.
public final class CaptureHub: Sendable {
    enum Phase: String, Sendable {
        case off, prepared, running, asleep
    }

    enum RebuildReason: String, Sendable {
        case deviceChanged, formatChanged, serviceRestarted, stalled, selection
    }

    /// What tests can observe of the hub's history.
    struct Diagnostics: Equatable, Sendable {
        var phase: Phase
        var rebuilds: [RebuildReason]
        var failureCodes: [Int]
        var meterUpdates: Int
        var historyEndIndex: Int
        var historyIsZero: Bool
        /// Readers waiting for a finish.
        var finishing: Int
    }

    private struct Finish {
        var hostTime: UInt64
        var token: Int
        var resume: CheckedContinuation<Void, Never>
    }

    /// Where a reader's chunks go: plain sample arrays, or timed chunks (add-meeting-capture D2).
    private enum Sink {
        case plain(AsyncStream<[Float]>.Continuation)
        case timed(AsyncStream<TimedChunk>.Continuation)

        func finish() {
            switch self {
            case .plain(let continuation): continuation.finish()
            case .timed(let continuation): continuation.finish()
            }
        }
    }

    private struct Reader {
        var sink: Sink
        /// The instant to place the first sample at, until anchors exist to place it (D6).
        var placement: UInt64?
        /// History index of the next sample to deliver.
        var nextIndex = 0
        var pending: [Float] = []
        /// Paused: drops audio, keeps the stream.
        var suspended = false
        var finish: Finish?
        /// Timed readers: the next chunk follows a rebuild, stop or overrun.
        var discontinuity = false
        /// Timed readers: the next chunk follows a rebuild for a device change or a new selection.
        var deviceChanged = false
    }

    private struct Client {
        var role: CaptureRole
        var events: AsyncStream<MicrophoneCaptureEvent>.Continuation
        var demanding = false
        var startInstant: UInt64 = 0
        /// A recording already began at `startInstant`, so the next one starts at its own call (D6).
        var startClaimed = false
        var firstBufferHostTime: UInt64?
        var hook: (@Sendable () -> Void)?
        var reader: Reader?
    }

    private struct Live {
        var format: CaptureFormat
        var ring: StagingRing
        var converter: AVAudioConverter
        /// The device the input was built on: the pinned one, or the default input at build time.
        var device: AudioObjectID?
        /// Proof requires a device the audio unit was explicitly pinned to.
        var deviceUID: String?
    }

    private struct State {
        var phase = Phase.off
        var selectedUID: String?
        /// A selection made while a reader recorded, applied when the last one ends (D8).
        var pendingUID: String??
        var live: Live?
        var running = false
        var startGeneration: UInt64 = 0
        /// Whether the input was built when the Mac went to sleep, so a wake rebuilds only what existed.
        var builtBeforeSleep = false
        var clients: [Int: Client] = [:]
        var nextID = 0
        var nextToken = 0
        var history = CaptureHistory()
        /// History index of the first sample of the current build, and input frames since that build.
        var anchorBase = 0
        var inputFrames = 0
        /// Host time just past the newest drained cycle.
        var lastCycleEnd: UInt64 = 0
        /// Machine time of the last drained cycle or start, for the stall watchdog.
        var lastActivity: UInt64 = 0
        /// The input started and has not delivered a cycle since, so the watchdog waits the first-cycle timeout.
        var awaitingFirstCycle = false
        /// When the watchdog last rebuilt the input in this run; nil once the input stops.
        var lastStallRebuild: UInt64?
        /// When the drain retries a start that failed (D9); nil when none is pending.
        var retryAt: UInt64?
        var meter = CaptureMeter()
        var level = MicrophoneCapture.floor
        var reading = CaptureHub.emptyReading
        var batch = StagedBatch()
        var overrunsSeen = 0
        var overrunsUnlogged = 0
        var lastOverrunLog: UInt64 = 0
        var rebuilds: [RebuildReason] = []
        /// Tests only: when set, each pass records the clients it delivered to, in order, in `lastDelivered`.
        var recordsDelivery = false
        var lastDelivered: [Int] = []
        var failureCodes: [Int] = []
        var meterUpdates = 0
    }

    private enum LogLine {
        case state(Phase)
        case rebuild(RebuildReason)
        case overrun(Int)
        case failed(Int)
    }

    /// Work done after the lock is released: log lines and gate hooks.
    private struct Effects {
        var logs: [LogLine] = []
        var hooks: [@Sendable () -> Void] = []
    }

    /// The reading of a client that holds no demand: both bands at the floor, gate closed.
    static let emptyReading = CaptureMeterReading(
        lowDBFS: MicrophoneCapture.floor, highDBFS: MicrophoneCapture.floor, gateOpened: false, gateOpen: false,
        digitalSilence: false)

    private let input: any CaptureInput
    private let timing: CaptureTiming
    private let devices: CaptureDevices
    private let signal: CaptureDrainSignal
    private let timebase: mach_timebase_info_data_t
    private let state = Mutex(State())

    /// The app's hub: the live `AVAudioEngine` sink input, the standard timing and the system's sleep property.
    public convenience init() {
        self.init(
            input: EngineInput(), timing: .standard, devices: .live, sleepingAllowed: EngineInput.liveSleepingAllowed())
    }

    init(
        input: any CaptureInput, timing: CaptureTiming, devices: CaptureDevices = .live,
        sleepingAllowed: @escaping @Sendable (Bool) -> Void = { _ in }
    ) {
        self.input = input
        self.timing = timing
        self.devices = devices
        let signal = CaptureDrainSignal(sleepingAllowed: sleepingAllowed)
        self.signal = signal
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        self.timebase = timebase
        input.onConfigurationChange = { change in
            signal.changes.bitwiseOr(change.bit, ordering: .sequentiallyConsistent)
            signal.signal()
        }
        Self.startDrain(hub: self, signal: signal)
    }

    deinit {
        input.onConfigurationChange = nil
        input.tearDown()
        state.withLock { state in
            for client in state.clients.values {
                client.reader?.sink.finish()
                client.events.finish()
            }
            state.clients = [:]
            state.live?.ring.reset()
            state.live = nil
        }
        signal.released.store(true, ordering: .sequentiallyConsistent)
        signal.signal()
    }

    // MARK: Public

    /// A new client of this hub. `.dictation` is for the dictation controller only.
    @MainActor public func client(role: CaptureRole = .standard) -> CaptureClient {
        CaptureClient(hub: self, role: role)
    }

    /// Builds the input on the selected device without starting it, so the microphone indicator stays off.
    /// Rebuilds when the built device is no longer the one the selection resolves to; does nothing while
    /// running or asleep. Throws `noInputDevice` when there is no usable input.
    func prepare() throws {
        var effects = Effects()
        defer { run(effects) }
        try state.withLock { state in try prepare(&state, effects: &effects) }
    }

    /// Stops and tears the input down before the Mac sleeps; readers stay open.
    public func systemWillSleep() {
        var effects = Effects()
        state.withLock { state in
            if state.phase != .asleep { state.builtBeforeSleep = state.live != nil || state.retryAt != nil }
            state.retryAt = nil
            stopInput(&state, tearDown: true, effects: &effects)
            state.phase = .asleep
            effects.logs.append(.state(.asleep))
        }
        run(effects)
    }

    /// Prepares the input again after a wake, if it was built before the sleep or a client demands input, and
    /// starts it if a client still demands input. A hub that was never built stays Off, so a wake never opens
    /// the microphone before the app has asked for it.
    public func systemDidWake() {
        var effects = Effects()
        state.withLock { state in
            guard state.phase == .asleep else { return }
            state.phase = .off
            guard state.builtBeforeSleep || demanded(state) else {
                effects.logs.append(.state(.off))
                return
            }
            do {
                try prepare(&state, effects: &effects)
                if demanded(state) { try startInput(&state, effects: &effects) }
            } catch {
                lose(&state, effects: &effects)
            }
        }
        signal.signal()
        run(effects)
    }

    // MARK: Clients

    func register(role: CaptureRole) -> (id: Int, events: AsyncStream<MicrophoneCaptureEvent>) {
        let (events, continuation) = AsyncStream.makeStream(of: MicrophoneCaptureEvent.self)
        let id = state.withLock { state -> Int in
            state.nextID += 1
            state.clients[state.nextID] = Client(role: role, events: continuation)
            return state.nextID
        }
        return (id, events)
    }

    func unregister(_ id: Int) {
        var effects = Effects()
        state.withLock { state in
            guard let client = state.clients.removeValue(forKey: id) else { return }
            if var reader = client.reader { end(&reader, history: state.history) }
            client.events.finish()
            applyPendingSelection(&state, effects: &effects)
        }
        signal.signal()
        run(effects)
    }

    func select(_ id: Int, deviceUID: String?) {
        var effects = Effects()
        state.withLock { state in
            guard let client = state.clients[id], client.role != .standing else { return }
            if client.role == .standard, state.clients.values.contains(where: { $0.role == .dictation }) { return }
            if holdsSelection(state) {
                state.pendingUID = .some(deviceUID)
                return
            }
            state.pendingUID = nil
            guard deviceUID != state.selectedUID else { return }
            state.selectedUID = deviceUID
            if state.live != nil { rebuild(&state, reason: .selection, effects: &effects) }
        }
        run(effects)
    }

    func start(_ id: Int) throws {
        let instant = mach_absolute_time()
        var effects = Effects()
        defer {
            // The drain decides whether the Mac may sleep from the new demands.
            signal.signal()
            run(effects)
        }
        try state.withLock { state in
            guard var client = state.clients[id] else { return }
            // A start on a client that already demands input (a re-press while the last session finishes, a Try it
            // press on the step's running meter) moves only the instant the next recording starts at (D6).
            let resuming = !client.demanding
            client.demanding = true
            client.startInstant = instant
            client.startClaimed = false
            client.firstBufferHostTime = nil
            if resuming, client.reader != nil {
                client.reader?.suspended = false
                client.reader?.placement = instant
            }
            state.clients[id] = client
            guard resuming, state.phase != .asleep, !state.running, state.retryAt == nil else { return }
            do {
                if state.live == nil { try prepare(&state, effects: &effects) }
                try startInput(&state, effects: &effects)
            } catch {
                state.clients[id]?.demanding = false
                state.clients[id]?.reader?.suspended = true
                throw error
            }
        }
    }

    func pause(_ id: Int) {
        state.withLock { state in
            state.clients[id]?.demanding = false
            state.clients[id]?.reader?.suspended = true
        }
        signal.signal()
    }

    func stop(_ id: Int) {
        var effects = Effects()
        state.withLock { state in
            state.clients[id]?.demanding = false
            endReader(id, in: &state, effects: &effects)
        }
        signal.signal()
        run(effects)
    }

    func beginRecording(_ id: Int) -> AsyncStream<[Float]> {
        let (stream, continuation) = AsyncStream.makeStream(of: [Float].self)
        open(id, sink: .plain(continuation))
        return stream
    }

    /// A recording whose chunks carry the host time of their first sample (add-meeting-capture D2).
    func beginTimedRecording(_ id: Int) -> AsyncStream<TimedChunk> {
        let (stream, continuation) = AsyncStream.makeStream(of: TimedChunk.self)
        open(id, sink: .timed(continuation))
        return stream
    }

    private func open(_ id: Int, sink: Sink) {
        state.withLock { state in
            guard var client = state.clients[id] else {
                sink.finish()
                return
            }
            if var old = client.reader { end(&old, history: state.history) }
            // At the start instant only for the first recording since that start; otherwise at this call, so no
            // reader ever receives audio from before it asked for it (D6, no pre-roll).
            let placement = client.demanding && !client.startClaimed ? client.startInstant : mach_absolute_time()
            client.startClaimed = true
            client.reader = Reader(sink: sink, placement: placement, suspended: !client.demanding)
            state.clients[id] = client
        }
    }

    func endRecording(_ id: Int) {
        var effects = Effects()
        state.withLock { state in endReader(id, in: &state, effects: &effects) }
        run(effects)
    }

    /// Ends the reader once it holds every sample up to `hostTime` (D7), at once when it is paused or
    /// the input is not running, and after the finish deadline otherwise.
    func finishRecording(_ id: Int, through hostTime: UInt64) async {
        let token = state.withLock { state -> Int in
            state.nextToken += 1
            return state.nextToken
        }
        var deadline: Task<Void, Never>?
        await withCheckedContinuation { (resume: CheckedContinuation<Void, Never>) in
            var effects = Effects()
            let waiting = state.withLock { state -> Bool in
                guard var reader = state.clients[id]?.reader else {
                    resume.resume()
                    return false
                }
                // A second finish on the same reader replaces the first, which returns now.
                reader.finish?.resume.resume()
                reader.finish = Finish(hostTime: hostTime, token: token, resume: resume)
                let ended = advance(&reader, in: state, final: reader.suspended || !state.running)
                state.clients[id]?.reader = ended ? nil : reader
                if ended { applyPendingSelection(&state, effects: &effects) }
                return !ended
            }
            run(effects)
            // The deadline starts once the finish is registered, so it can never expire before it.
            if waiting {
                deadline = Task { [weak self, timing] in
                    try? await Task.sleep(for: timing.finishDeadline)
                    guard !Task.isCancelled else { return }
                    self?.expireFinish(id, token: token)
                }
            }
        }
        deadline?.cancel()
    }

    private func expireFinish(_ id: Int, token: Int) {
        var effects = Effects()
        state.withLock { state in
            guard var reader = state.clients[id]?.reader, reader.finish?.token == token else { return }
            _ = advance(&reader, in: state, final: true)
            state.clients[id]?.reader = nil
            applyPendingSelection(&state, effects: &effects)
        }
        run(effects)
    }

    func setGateOpenedHook(_ id: Int, _ hook: (@Sendable () -> Void)?) {
        state.withLock { $0.clients[id]?.hook = hook }
    }

    func level(for id: Int) -> Double {
        state.withLock { state in state.clients[id]?.demanding == true ? state.level : MicrophoneCapture.floor }
    }

    func inputSample(for id: Int) -> CaptureInputSample? {
        state.withLock { state in
            guard state.clients[id]?.demanding == true, state.running, !state.awaitingFirstCycle,
                let uid = state.live?.deviceUID
            else { return nil }
            return CaptureInputSample(deviceUID: uid, generation: state.startGeneration, level: state.level)
        }
    }

    func meterReading(for id: Int) -> CaptureMeterReading {
        state.withLock { state in state.clients[id]?.demanding == true ? state.reading : Self.emptyReading }
    }

    func firstBufferHostTime(for id: Int) -> UInt64? {
        state.withLock { $0.clients[id]?.firstBufferHostTime }
    }

    // MARK: Test support

    /// Returns once the drain has finished a pass that began after this call.
    func settle() async {
        let request = signal.requested.add(1, ordering: .sequentiallyConsistent).newValue
        signal.signal()
        let deadline = ContinuousClock.now + .seconds(5)
        while signal.completed.load(ordering: .sequentiallyConsistent) < request, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .microseconds(200))
        }
    }

    var drainWakes: Int { signal.wakes.load(ordering: .sequentiallyConsistent) }
    var drainSignal: CaptureDrainSignal { signal }

    /// Tests only: from now on each drain pass records the readers it delivered to (production never does).
    func recordDeliveryOrder() { state.withLock { $0.recordsDelivery = true } }

    /// The roles of the readers the last drain pass delivered to, in delivery order, once `recordDeliveryOrder()`
    /// was called. Tests only.
    var lastDeliveredRoles: [CaptureRole?] {
        state.withLock { state in state.lastDelivered.map { state.clients[$0]?.role } }
    }
    var isRunningInput: Bool { state.withLock { $0.running } }
    /// The current build's staging ring, so a test can hold it and check that it was zeroed.
    var stagingRing: StagingRing? { state.withLock { $0.live?.ring } }

    var diagnostics: Diagnostics {
        state.withLock { state in
            Diagnostics(
                phase: state.phase, rebuilds: state.rebuilds, failureCodes: state.failureCodes,
                meterUpdates: state.meterUpdates, historyEndIndex: state.history.endIndex,
                historyIsZero: state.history.storage.allSatisfy { $0 == 0 },
                finishing: state.clients.values.count { $0.reader?.finish != nil })
        }
    }

    // MARK: Drain

    private static func startDrain(hub: CaptureHub, signal: CaptureDrainSignal) {
        let thread = Thread { [weak hub] in
            defer {
                // The hub is gone: put the sleep value back here, so the seam is only ever called on this thread.
                signal.applySleep(false)
                signal.exited.store(true, ordering: .sequentiallyConsistent)
            }
            while true {
                // The strong reference ends before the wait, so the hub can go while the thread waits.
                let timeout: mach_timespec_t?
                if let strong = hub { timeout = strong.waitTimeout } else { return }
                if let timeout {
                    _ = semaphore_timedwait(signal.semaphore, timeout)
                } else {
                    _ = semaphore_wait(signal.semaphore)
                }
                signal.wakes.add(1, ordering: .sequentiallyConsistent)
                if signal.released.load(ordering: .sequentiallyConsistent) { return }
                hub?.drainPass()
            }
        }
        thread.name = "halo.capture"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// The time left to a pending start retry, else the stall or first-cycle timeout while running; nil (wait
    /// without a timeout) otherwise.
    private var waitTimeout: mach_timespec_t? {
        let (running, retryAt, awaiting) = state.withLock { ($0.running, $0.retryAt, $0.awaitingFirstCycle) }
        if let retryAt {
            let now = mach_absolute_time()
            let ticks = Double(retryAt > now ? retryAt - now : 0)
            let nanoseconds = ticks * Double(timebase.numer) / Double(timebase.denom)
            return timespec(seconds: nanoseconds / 1e9)
        }
        guard running else { return nil }
        return timespec(seconds: seconds(awaiting ? timing.firstCycleTimeout : timing.stallTimeout))
    }

    private func timespec(seconds: Double) -> mach_timespec_t {
        let whole = seconds.rounded(.down)
        return mach_timespec_t(tv_sec: UInt32(whole), tv_nsec: clock_res_t(((seconds - whole) * 1e9).rounded(.down)))
    }

    private func drainPass() {
        let request = signal.requested.load(ordering: .sequentiallyConsistent)
        let changes = signal.changes.exchange(0, ordering: .sequentiallyConsistent)
        var effects = Effects()
        var allowSleep = false
        state.withLock { state in
            if let retryAt = state.retryAt, mach_absolute_time() >= retryAt { retryStart(&state, effects: &effects) }
            if state.live != nil, state.phase != .asleep {
                // A restart posts configuration changes too; its one rebuild covers them.
                if changes & CaptureInputChange.serviceRestarted.bit != 0 {
                    rebuild(&state, reason: .serviceRestarted, effects: &effects)
                } else if changes & CaptureInputChange.configuration.bit != 0 {
                    rebuild(&state, reason: .deviceChanged, effects: &effects)
                }
            }
            let cycles = drainRing(&state, effects: &effects)
            let now = mach_absolute_time()
            let timeout = state.awaitingFirstCycle ? timing.firstCycleTimeout : timing.stallTimeout
            if state.running, cycles == 0, now >= state.lastActivity + ticks(timeout) {
                stalled(&state, at: now, effects: &effects)
            }
            if state.running, !demanded(state) { release(&state, effects: &effects) }
            applyPendingSelection(&state, effects: &effects)
            allowSleep = onlyStandingDemands(state)
        }
        signal.applySleep(allowSleep)
        signal.completed.store(request, ordering: .sequentiallyConsistent)
        run(effects)
    }

    /// Reads every staged cycle, meters, converts, appends to the history and delivers. Returns the
    /// number of cycles read.
    @discardableResult
    private func drainRing(_ state: inout State, effects: inout Effects) -> Int {
        guard let live = state.live else { return 0 }
        var batch = StagedBatch()
        swap(&batch, &state.batch)
        live.ring.read(into: &batch)
        let cycles = batch.cycles.count
        if cycles > 0 {
            process(batch, format: live.format, converter: live.converter, in: &state, effects: &effects)
            state.lastActivity = mach_absolute_time()
            state.awaitingFirstCycle = false
        }
        swap(&batch, &state.batch)
        countOverruns(live.ring, in: &state, effects: &effects)
        deliver(&state, final: false, effects: &effects)
        return cycles
    }

    private func process(
        _ batch: StagedBatch, format: CaptureFormat, converter: AVAudioConverter, in state: inout State,
        effects: inout Effects
    ) {
        let rate = format.sampleRate
        var anchors: [CaptureHistory.Anchor] = []
        anchors.reserveCapacity(batch.cycles.count)
        batch.samples.withUnsafeBufferPointer { samples in
            var offset = 0
            for cycle in batch.cycles {
                let slice = UnsafeBufferPointer(rebasing: samples[offset..<(offset + cycle.frameCount)])
                let seconds = Double(cycle.frameCount) / rate
                state.level = MicrophoneCapture.smooth(
                    previous: state.level, target: MicrophoneCapture.dBFS(rms: MicrophoneCapture.rms(slice)),
                    dt: seconds)
                let reading = state.meter.process(samples: slice, durationSeconds: seconds)
                state.reading = reading
                state.meterUpdates += 1
                if reading.gateOpened {
                    effects.hooks += state.clients.values.filter(\.demanding).compactMap(\.hook)
                }
                let offset16k = Int((Double(state.inputFrames) * CaptureHistory.sampleRate / rate).rounded())
                let index = state.anchorBase + offset16k
                anchors.append(CaptureHistory.Anchor(sampleIndex: index, hostTime: cycle.hostTime, sampleRate: rate))
                state.inputFrames += cycle.frameCount
                state.lastCycleEnd = cycle.hostTime + ticks(seconds: seconds)
                offset += cycle.frameCount
            }
        }
        let converted =
            MicrophoneCapture.makeBuffer(channels: [batch.samples], sampleRate: rate).map {
                MicrophoneCapture.convert($0, using: converter)
            } ?? []
        state.history.append(converted, anchors: anchors)
    }

    private func countOverruns(_ ring: StagingRing, in state: inout State, effects: inout Effects) {
        let total = ring.overruns
        guard total > state.overrunsSeen || state.overrunsUnlogged > 0 else { return }
        // Cycles were dropped before this pass's samples: what readers hold so far ends a timed chunk.
        if total > state.overrunsSeen { breakTimedReaders(&state) }
        state.overrunsUnlogged += total - state.overrunsSeen
        state.overrunsSeen = total
        let now = mach_absolute_time()
        guard now >= state.lastOverrunLog + ticks(seconds: 1) else { return }
        effects.logs.append(.overrun(state.overrunsUnlogged))
        state.overrunsUnlogged = 0
        state.lastOverrunLog = now
    }

    /// Pushes new samples to every reader (`.dictation` first), completes finishes and records each
    /// demanding client's first buffer time. `final`: nothing more will arrive, so finishes end now.
    private func deliver(_ state: inout State, final: Bool, effects: inout Effects) {
        let order = state.clients.keys.sorted { lhs, rhs in
            (Self.rank(state.clients[lhs]?.role), lhs) < (Self.rank(state.clients[rhs]?.role), rhs)
        }
        if state.recordsDelivery { state.lastDelivered.removeAll(keepingCapacity: true) }
        for id in order {
            guard var client = state.clients[id] else { continue }
            if var reader = client.reader {
                if state.recordsDelivery { state.lastDelivered.append(id) }
                let ended = advance(&reader, in: state, final: final && reader.finish != nil)
                client.reader = ended ? nil : reader
            }
            if client.demanding, client.firstBufferHostTime == nil, state.history.anchorCount > 0 {
                let first = state.history.index(at: client.startInstant, timebase: timebase)
                if state.history.endIndex > first {
                    client.firstBufferHostTime = state.history.hostTime(at: first, timebase: timebase)
                }
            }
            state.clients[id] = client
        }
    }

    /// Moves the reader forward to the newest converted sample, or to its finish instant, yielding every
    /// full chunk. Returns true when the reader's finish completed and its stream ended.
    private func advance(_ reader: inout Reader, in state: State, final: Bool) -> Bool {
        let history = state.history
        // Placed once a drained cycle covers the instant, so a gap before the next cycle cannot shift it.
        if let placement = reader.placement, history.anchorCount > 0, state.lastCycleEnd > placement {
            let index = history.index(at: placement, timebase: timebase)
            // A timed chunk never spans a jump in the timeline.
            if index != reader.nextIndex { flushTimed(&reader, history: history) }
            reader.nextIndex = index
            reader.placement = nil
        }
        guard !reader.suspended, reader.placement == nil else {
            if final { end(&reader, history: history) }
            return final
        }
        var limit = history.endIndex
        var complete = final
        if let finish = reader.finish, history.anchorCount > 0, state.lastCycleEnd >= finish.hostTime {
            let end = history.index(at: finish.hostTime, timebase: timebase)
            limit = min(limit, end)
            complete = complete || history.endIndex >= end
            if reader.nextIndex > end {
                reader.pending.removeLast(min(reader.pending.count, reader.nextIndex - end))
                reader.nextIndex = end
            }
        }
        if limit > reader.nextIndex {
            reader.pending += history.samples(from: reader.nextIndex, to: limit)
            reader.nextIndex = limit
        }
        while reader.pending.count >= MicrophoneCapture.chunkSize {
            yieldChunk(&reader, count: MicrophoneCapture.chunkSize, history: history)
        }
        guard complete, reader.finish != nil else { return false }
        end(&reader, history: history)
        return true
    }

    /// Yields the first `count` pending samples. A timed chunk takes the host time of its first sample, whose
    /// history index is `nextIndex - pending.count`.
    private func yieldChunk(_ reader: inout Reader, count: Int, history: CaptureHistory) {
        let samples = Array(reader.pending.prefix(count))
        switch reader.sink {
        case .plain(let continuation):
            continuation.yield(samples)
        case .timed(let continuation):
            let first = reader.nextIndex - reader.pending.count
            let hostTime = history.hostTime(at: first, timebase: timebase) ?? 0
            continuation.yield(
                TimedChunk(
                    samples: samples, hostTime: hostTime, discontinuity: reader.discontinuity,
                    deviceChanged: reader.deviceChanged))
            reader.discontinuity = false
            reader.deviceChanged = false
        }
        reader.pending.removeFirst(count)
    }

    /// A timed reader's partial chunk goes out now, while the history still places it.
    private func flushTimed(_ reader: inout Reader, history: CaptureHistory) {
        guard case .timed = reader.sink, !reader.pending.isEmpty else { return }
        yieldChunk(&reader, count: reader.pending.count, history: history)
    }

    /// The timeline breaks (a rebuild, a stop or dropped cycles): every timed reader yields its partial chunk
    /// and marks its next chunk as a discontinuity, and as a device change with `deviceChanged`.
    private func breakTimedReaders(_ state: inout State, deviceChanged: Bool = false) {
        for id in state.clients.keys {
            guard var reader = state.clients[id]?.reader, case .timed = reader.sink else { continue }
            flushTimed(&reader, history: state.history)
            reader.discontinuity = true
            if deviceChanged { reader.deviceChanged = true }
            state.clients[id]?.reader = reader
        }
    }

    /// Yields the reader's partial chunk, ends its stream and resumes a waiting finish.
    private func end(_ reader: inout Reader, history: CaptureHistory) {
        if !reader.pending.isEmpty { yieldChunk(&reader, count: reader.pending.count, history: history) }
        reader.sink.finish()
        reader.finish?.resume.resume()
        reader.finish = nil
    }

    private func endReader(_ id: Int, in state: inout State, effects: inout Effects) {
        guard var reader = state.clients[id]?.reader else { return }
        end(&reader, history: state.history)
        state.clients[id]?.reader = nil
        applyPendingSelection(&state, effects: &effects)
    }

    // MARK: Input lifecycle

    private func demanded(_ state: State) -> Bool {
        state.clients.values.contains { $0.demanding }
    }

    /// Builds when Off, or rebuilds when the built device is no longer the target; not while running.
    private func prepare(_ state: inout State, effects: inout Effects) throws {
        guard state.phase != .asleep, !state.running else { return }
        let target = state.selectedUID.flatMap(devices.resolve) ?? devices.defaultInput()
        if let live = state.live {
            if live.device == target { return }
            discardLive(&state)
            // A paused timed reader takes the new device's first chunk as a device change.
            breakTimedReaders(&state, deviceChanged: true)
            effects.logs.append(.rebuild(.deviceChanged))
            state.rebuilds.append(.deviceChanged)
        }
        do {
            try build(&state)
        } catch {
            state.phase = .off
            effects.logs.append(.state(.off))
            throw error
        }
        if state.phase != .prepared {
            state.phase = .prepared
            effects.logs.append(.state(.prepared))
        }
    }

    /// A new input on the selected device with a staging ring and converter for its format.
    private func build(_ state: inout State) throws {
        let pinned = state.selectedUID.flatMap(devices.resolve)
        var ring: StagingRing?
        let semaphore = signal.semaphore
        let format = try input.build(deviceID: pinned) { format in
            let made = StagingRing(sampleRate: format.sampleRate)
            ring = made
            return StagingRing.receiver(writingInto: made, signalling: semaphore)
        }
        guard let ring, let mono = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1),
            let converter = MicrophoneCapture.makeConverter(from: mono)
        else {
            input.tearDown()
            throw MicrophoneCaptureError.noInputDevice
        }
        state.live = Live(
            format: format, ring: ring, converter: converter, device: pinned ?? devices.defaultInput(),
            deviceUID: pinned.flatMap(devices.uid))
        state.anchorBase = state.history.endIndex
        state.inputFrames = 0
        state.overrunsSeen = 0
    }

    /// Starts the built input. Any failure other than `noInputDevice` is logged, the input is torn down and
    /// the drain retries once on a fresh build after the retry delay (D9), so the caller (the hotkey path)
    /// never waits; demands stay in place meanwhile.
    private func startInput(_ state: inout State, effects: inout Effects) throws {
        guard state.live != nil else { throw MicrophoneCaptureError.noInputDevice }
        do {
            try input.start()
        } catch let error as MicrophoneCaptureError {
            throw error
        } catch {
            let code = (error as NSError).code
            state.failureCodes.append(code)
            effects.logs.append(.failed(code))
            discardLive(&state)
            state.phase = .off
            effects.logs.append(.state(.off))
            state.retryAt = mach_absolute_time() + ticks(timing.startRetryDelay)
            // Wake the drain so it waits for the retry from now on.
            signal.signal()
            return
        }
        markRunning(&state, effects: &effects)
    }

    /// The one retry of a failed start (D9): a fresh build and a start while a client still demands input; a
    /// second failure stops the input and tells every client the device is gone.
    private func retryStart(_ state: inout State, effects: inout Effects) {
        state.retryAt = nil
        guard demanded(state), state.phase != .asleep, !state.running else { return }
        do {
            try prepare(&state, effects: &effects)
            try input.start()
        } catch {
            lose(&state, effects: &effects)
            return
        }
        markRunning(&state, effects: &effects)
    }

    private func markRunning(_ state: inout State, effects: inout Effects) {
        state.running = true
        state.startGeneration &+= 1
        resetMeter(&state)
        state.phase = .running
        state.lastActivity = mach_absolute_time()
        state.awaitingFirstCycle = true
        effects.logs.append(.state(.running))
        // Wake the drain so it waits with the stall timeout from now on.
        signal.signal()
    }

    /// Stops the input: drains what is staged, flushes the converter to the readers, completes finishes
    /// and zeroes every buffer (D5). The input stays built (Prepared) unless `tearDown` is set.
    private func stopInput(_ state: inout State, tearDown: Bool, effects: inout Effects) {
        halt(&state, final: true, effects: &effects)
        breakTimedReaders(&state)
        state.lastStallRebuild = nil
        if tearDown {
            discardLive(&state)
        } else {
            state.live?.ring.reset()
        }
        state.batch.zero()
        state.history.clear()
        state.anchorBase = 0
        state.inputFrames = 0
        state.lastCycleEnd = 0
        state.overrunsSeen = 0
        resetMeter(&state)
        for id in state.clients.keys where state.clients[id]?.reader != nil {
            state.clients[id]?.reader?.nextIndex = 0
        }
    }

    private func resetMeter(_ state: inout State) {
        state.meter.reset()
        state.level = MicrophoneCapture.floor
        state.reading = Self.emptyReading
    }

    /// Stops the IO, drains what is staged and flushes the converter to the readers; `final` completes finishes.
    private func halt(_ state: inout State, final: Bool, effects: inout Effects) {
        if state.running { input.stop() }
        drainRing(&state, effects: &effects)
        if let live = state.live {
            state.history.append(MicrophoneCapture.flush(live.converter), anchors: [])
            live.converter.reset()
        }
        deliver(&state, final: final, effects: &effects)
        state.running = false
    }

    /// Tears the input down and zeroes its staging ring before dropping it (D5). The input no longer calls
    /// the realtime block once torn down, so the reset races nothing.
    private func discardLive(_ state: inout State) {
        input.tearDown()
        state.live?.ring.reset()
        state.live = nil
    }

    /// No demand is left: stop the input and return to Prepared.
    private func release(_ state: inout State, effects: inout Effects) {
        stopInput(&state, tearDown: false, effects: &effects)
        state.phase = .prepared
        effects.logs.append(.state(.prepared))
    }

    /// The device is gone: stop, drop every demand and tell every client.
    private func lose(_ state: inout State, effects: inout Effects) {
        state.retryAt = nil
        stopInput(&state, tearDown: true, effects: &effects)
        state.phase = .off
        effects.logs.append(.state(.off))
        dropDemands(&state)
    }

    /// Drops every demand, pauses every reader (its stream stays open) and tells every client the device is gone.
    private func dropDemands(_ state: inout State) {
        for id in state.clients.keys {
            state.clients[id]?.demanding = false
            state.clients[id]?.reader?.suspended = true
            state.clients[id]?.events.yield(.noInputDevice)
        }
    }

    /// Tears the input down and builds it again, keeping readers open and restarting if it ran.
    private func rebuild(_ state: inout State, reason: RebuildReason, effects: inout Effects) {
        let wasRunning = state.running
        let oldFormat = state.live?.format
        if wasRunning { halt(&state, final: false, effects: &effects) }
        breakTimedReaders(&state, deviceChanged: reason == .deviceChanged || reason == .selection)
        discardLive(&state)
        let newFormat: CaptureFormat?
        do {
            try build(&state)
            newFormat = state.live?.format
            if state.phase != .asleep { state.phase = .prepared }
            if wasRunning, demanded(state) { try startInput(&state, effects: &effects) }
        } catch {
            lose(&state, effects: &effects)
            return
        }
        let logged: RebuildReason =
            reason == .deviceChanged && oldFormat != nil && oldFormat != newFormat ? .formatChanged : reason
        state.rebuilds.append(logged)
        effects.logs.append(.rebuild(logged))
        if [.deviceChanged, .formatChanged, .selection].contains(logged) {
            for client in state.clients.values { client.events.yield(.deviceChanged) }
        }
    }

    /// No IO cycle for the stall timeout (or no first cycle for the first-cycle timeout): rebuild once. A second
    /// stall within the repeat window, or a rebuilt input that never delivers a cycle, stops the input and
    /// reports the device as gone (D9).
    private func stalled(_ state: inout State, at now: UInt64, effects: inout Effects) {
        if let last = state.lastStallRebuild,
            state.awaitingFirstCycle || now < last + ticks(timing.stallRepeatWindow)
        {
            stopInput(&state, tearDown: false, effects: &effects)
            state.phase = .prepared
            effects.logs.append(.state(.prepared))
            dropDemands(&state)
            return
        }
        state.lastStallRebuild = now
        rebuild(&state, reason: .stalled, effects: &effects)
    }

    /// Delivery order: `.dictation`, then `.standard`, then `.standing` (D4; add-always-on D6).
    static func rank(_ role: CaptureRole?) -> Int {
        switch role {
        case .dictation: 0
        case .standard, nil: 1
        case .standing: 2
        }
    }

    /// A reader other than a `.standing` one records, so a device change waits for it (D8). Always-on's reader
    /// never holds one back: it would wait for hours.
    private func holdsSelection(_ state: State) -> Bool {
        state.clients.values.contains { $0.reader != nil && $0.role != .standing }
    }

    /// Only `.standing` clients demand input, so the Mac may sleep while it runs (add-always-on D6).
    private func onlyStandingDemands(_ state: State) -> Bool {
        let demanding = state.clients.values.filter(\.demanding)
        return !demanding.isEmpty && demanding.allSatisfy { $0.role == .standing }
    }

    /// Applies a deferred selection once no reader that holds it records (D8).
    private func applyPendingSelection(_ state: inout State, effects: inout Effects) {
        guard let pending = state.pendingUID, !holdsSelection(state) else {
            return
        }
        state.pendingUID = nil
        guard pending != state.selectedUID else { return }
        state.selectedUID = pending
        if state.live != nil { rebuild(&state, reason: .selection, effects: &effects) }
    }

    // MARK: Effects and time

    private func run(_ effects: Effects) {
        for line in effects.logs { Self.log(line) }
        for hook in effects.hooks { hook() }
    }

    /// Codes and numbers only (D13): never a device name, UID or sample value.
    private static func log(_ line: LogLine) {
        switch line {
        case .state(let phase):
            HaloLog.app.notice("capture state=\(phase.rawValue, privacy: .public)")
        case .rebuild(let reason):
            HaloLog.app.notice("capture rebuild reason=\(reason.rawValue, privacy: .public)")
        case .overrun(let cycles):
            HaloLog.app.notice("capture overrun cycles=\(cycles, privacy: .public)")
        case .failed(let code):
            HaloLog.app.notice("capture failed code=\(code, privacy: .public)")
        }
    }

    private func seconds(_ duration: Duration) -> Double {
        let (seconds, attoseconds) = duration.components
        return Double(seconds) + Double(attoseconds) / 1e18
    }

    private func ticks(_ duration: Duration) -> UInt64 {
        ticks(seconds: seconds(duration))
    }

    private func ticks(seconds: Double) -> UInt64 {
        UInt64((seconds * 1e9 * Double(timebase.denom) / Double(timebase.numer)).rounded())
    }
}

extension CaptureInputChange {
    fileprivate var bit: Int {
        switch self {
        case .configuration: 1
        case .serviceRestarted: 2
        }
    }
}
