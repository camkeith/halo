import Foundation
import HaloCore
import Synchronization

/// Where Always-on's conversations go (add-always-on D6): the store's meeting journal in the app, a collecting fake in
/// tests. Calls arrive in order, one at a time.
public protocol AlwaysOnSink: Sendable {
    /// A new conversation whose first sample is at host time `hostTime`.
    func beginConversation(at hostTime: UInt64) async throws
    /// A piece of the open conversation; its first sample is `offset` samples (a whole second) after the
    /// conversation's first sample.
    func beginPiece(at offset: Int) async throws
    /// Whole seconds of the open piece.
    func append(_ samples: [Float]) async throws
    /// Samples `start..<end` of the conversation were zeroed for a dictation (a `dictation` span).
    func dictation(from start: Int, to end: Int) async throws
    /// Samples `start..<end` of conversation `number` (0 for the first this recorder began; it may have ended) were
    /// already written and must be zero: a key-down or Halo's own sound whose signal came after they were written.
    /// It may come after the recorder stopped, with no conversation open (D6.8). The store's contract for it is task
    /// 2.2's: the range is written again as silence under a new key, and words made from it are removed.
    func zero(conversation number: Int, from start: Int, to end: Int) async throws
    /// Samples `start..<end` of conversation `number`, already zeroed by `zero`, are a `dictation` span: a late
    /// key-down's range up to the instant its dictation settled. A span may repeat or overlap one sent before (a
    /// key-down replayed to a new recorder); the store keeps their union.
    func dictation(conversation number: Int, from start: Int, to end: Int) async throws
    /// The ends come after a failed call too, so the store can close what it opened; one with nothing open is
    /// ignored.
    func endPiece() async throws
    func endConversation() async throws
}

/// The speech service's `alwaysOn` session as the recorder uses it (D7): speech flags only, no transcript.
public protocol AlwaysOnDetector: Sendable {
    /// Opens a session. Throws when nothing serves the language or the voice detector is missing.
    func open() async throws -> UUID
    /// Appends samples and returns one speech flag per 4,096-sample window completed, counted from the session's
    /// first sample. Throws when the service lost the session.
    func flags(_ samples: [Float], session: UUID) async throws -> [Bool]
    /// Ends the session; no transcript is wanted.
    func close(_ session: UUID) async
}

/// What the recorder reports to its owner.
public enum AlwaysOnRecorderEvent: Sendable, Equatable {
    /// The voice detector failed, answered no flags, or did not answer for 30 s. The open conversation was ended and
    /// the recorder stopped.
    case speechUnavailable
    /// The sink failed. The open conversation was ended and the recorder stopped.
    case journalFailed
    /// A piece ended after `seconds` journaled seconds.
    case pieceEnded(seconds: Int)
    /// A conversation ended; `seconds` from its first to its last journaled second.
    case conversationEnded(seconds: Int)
}

/// Records Always-on (add-always-on D6) from a `.standing` hub client. Each whole second goes through the
/// `EnergyGate`; while the gate or a piece is open, the seconds go in order to the speech service's `alwaysOn`
/// session, whose speech flags drive a `ConversationCutter`, and only what the cutter answers reaches the sink. So a
/// quiet room makes no detector call and no sink call, nothing is journaled until it is known to belong to a piece,
/// and silence after speech waits in memory (at most 30 s) until speech returns or the piece ends. A flag covers 4,096
/// samples counted from the session's first sample and belongs to the second that holds its middle sample. The gate's
/// pre-roll still in memory opens each session, so the detector hears the onset; a piece's end closes the session.
///
/// Each second is anchored to the host time of its first sample (its chunk's `hostTime` plus its offset in the
/// chunk), so mutes and cuts follow the hub's clock, not a sample count; a chunk more than 100 ms off where the last
/// one ended starts a new run, as a discontinuity does. Each second is held back from the gate, the detector and the
/// sink until the input is `holdback` (1 s) past the end of its last chunk, so a key-down, Pause or Off that reaches
/// the actor within that time applies before any of it is sent or written. Inside a second, host times map through
/// the chunks (`AlwaysOnClock`), so a gap or a small backward step between chunks moves nothing. A key-down or own
/// sound that comes later still zeroes what was written, through the owner's `AlwaysOnRewrites`, also after this
/// recorder stopped (D6.8).
///
/// A dictation zeroes the input from its `keyDown` to its `settled`, in what goes to the detector and the sink, and
/// is written as a `dictation` span; Halo's own sound is zeroed the same way without a span, to its stop plus the
/// output latency and 100 ms (D6.9). Pause, Off and quit end the open conversation at once with `stop(at:)`. A failed
/// detector or sink ends it and stops the recorder, which is used once: the owner makes a new one to record again.
public actor AlwaysOnRecorder {
    public struct Dependencies: Sendable {
        public var source: any MeetingMicSource
        public var detector: any AlwaysOnDetector
        public var sink: any AlwaysOnSink
        public var timebase: MachTimebase
        /// Begins the App Nap activity while recording and returns its end.
        public var beginActivity: @Sendable () -> @Sendable () -> Void
        /// The owner's late zeroing, shared by every recorder it makes (D6.8).
        public var rewrites: AlwaysOnRewrites
        /// The output device's latency in seconds, read when Halo's own sound stops (D6.9).
        public var outputLatency: @Sendable () -> Double

        /// `rewrites` is required: a recorder with its own could not zero its seconds for a signal that reaches the
        /// owner or a later recorder. `outputLatency` should read a cached value off the recorder's actor, such as
        /// `OutputRouteObserver.outputLatency`; the default reads Core Audio at each own-sound stop.
        public init(
            source: any MeetingMicSource, detector: any AlwaysOnDetector, sink: any AlwaysOnSink,
            timebase: MachTimebase,
            beginActivity: @escaping @Sendable () -> @Sendable () -> Void = AlwaysOnRecorder.liveActivity,
            rewrites: AlwaysOnRewrites,
            outputLatency: @escaping @Sendable () -> Double = OutputRoute.outputLatencySeconds
        ) {
            self.source = source
            self.detector = detector
            self.sink = sink
            self.timebase = timebase
            self.beginActivity = beginActivity
            self.rewrites = rewrites
            self.outputLatency = outputLatency
        }
    }

    static let sampleRate = 16_000
    /// Samples per speech flag (`VoiceGate.windowSamples` in the service).
    static let flagWindow = 4_096
    /// A reply this many seconds late counts as a lost service.
    static let replyLimit = 30
    /// How long past its end, on the input's host times, a second waits before the gate, the detector or the sink
    /// sees it. The newest chunk's host time never runs ahead of now, so this is at least as long in wall time.
    static let holdback = 1.0
    /// A chunk that starts this far from where the last one ended is a new run.
    static let jumpLimit = 0.1
    /// How far back, in seconds of host time behind the newest written second, a late key-down or own sound can still
    /// zero what was written.
    static let rewriteWindow = AlwaysOnRewrites.rewriteWindow
    /// Added to the output latency after Halo's own sound stops, for the room's echo (D6.9).
    static let ownSoundPadding = 0.1
    /// The output latency a stop's padding counts, at most.
    static let outputLatencyLimit = 1.0
    /// The most a recorder pads an own-sound stop: the latency limit plus the room's 100 ms (1.1 s).
    static let ownSoundPaddingLimit = outputLatencyLimit + ownSoundPadding
    /// Closes that came before their opens, kept at most.
    static let earlyCloseLimit = 8

    /// Holds App Nap off without keeping the Mac awake (D6). The returned end runs once.
    public static let liveActivity: @Sendable () -> @Sendable () -> Void = {
        let token = ActivityToken(
            ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep, reason: "Always-on records speech"))
        return { token.end() }
    }

    /// The activity token is not `Sendable`, so it lives in a `Mutex`.
    private final class ActivityToken: Sendable {
        private let value: Mutex<(any NSObjectProtocol)?>

        init(_ value: sending any NSObjectProtocol) { self.value = Mutex(value) }

        func end() {
            value.withLock { token in
                if let current = token { ProcessInfo.processInfo.endActivity(current) }
                token = nil
            }
        }
    }

    private enum Phase { case idle, starting, running, finished }

    private struct Second {
        /// Its index in the run.
        var index: Int
        var samples: [Float]
        /// Ranges inside the second that a dictation zeroed.
        var dictation: [Range<Int>]
        /// Ranges inside the second that any mute zeroed; the gate leaves them out of its floor.
        var muted: [Range<Int>] = []
        /// The host time of its first sample.
        var host: UInt64
        /// The offset and host time of each chunk start inside it, the first at 0; a host time maps through the
        /// anchor of the chunk that holds it. Empty means only `host` at 0.
        var anchors: [AlwaysOnClock.Mark] = []
        /// A speech flag whose middle sample is in this second came.
        var heard = false
        /// Known once every flag whose middle is in it came, or false when it was not sent.
        var speech: Bool?
    }

    private struct Session {
        let generation: Int
        /// The first second sent.
        let start: Int
        var last: Int
        /// Flags received.
        var windows = 0
        /// Sent seconds whose reply has not come, oldest first.
        var pending: [Int] = []
        /// The first second whose speech is not decided yet.
        var undecided: Int
    }

    private struct Conversation {
        /// Its number for the sink, from 0.
        let number: Int
        let start: Int
        var pieceStart = 0
        /// The last second written to the sink.
        var written: Int
        /// An open dictation span, in samples from the conversation's start.
        var span: Range<Int>?
        /// The offset and chunk anchors of each second in `span`, to cut it at a late settle.
        var spanSeconds: [(offset: Int, marks: [AlwaysOnClock.Mark])] = []
    }

    private enum MuteKind { case dictation, ownSound }

    private struct Mute {
        var kind: MuteKind
        var start: UInt64
        var end: UInt64?
    }

    private enum DetectorOp {
        case open(Int)
        case send(Int, [Float])
        case close(Int)
        case barrier(CheckedContinuation<Void, Never>)
    }

    private enum SinkOp {
        case beginConversation(UInt64)
        case beginPiece(Int)
        case append([Float])
        case dictation(Int, Int)
        case zero(conversation: Int, from: Int, to: Int)
        case lateDictation(conversation: Int, from: Int, to: Int)
        case endPiece
        case endConversation
        case barrier(CheckedContinuation<Void, Never>)
    }

    public nonisolated let events: AsyncStream<AlwaysOnRecorderEvent>
    private let eventContinuation: AsyncStream<AlwaysOnRecorderEvent>.Continuation
    private let dependencies: Dependencies
    private var phase = Phase.idle
    private var endActivity: (@Sendable () -> Void)?
    private var consumeTask: Task<Void, Never>?
    private var stopInputTask: Task<Void, Never>?
    private var detectorTask: Task<Void, Never>?
    private var detectorOps: AsyncStream<DetectorOp>.Continuation?
    private var sinkTask: Task<Void, Never>?
    private var sinkOps: AsyncStream<SinkOp>.Continuation?
    private let clock: AlwaysOnClock
    /// This recorder's number in `rewrites`, once it runs.
    private var writer: Int?

    // One run: the stream from the start or from a discontinuity.
    private var hasRun = false
    /// The run sample and host time of each chunk's first sample still needed to anchor a second.
    private var anchors: [(sample: Int, host: UInt64)] = []
    /// The host time just past the newest chunk.
    private var streamEnd: UInt64 = 0
    private var partial: [Float] = []
    private var nextSecond = 0
    /// Whole seconds waiting out the holdback, mutes not applied yet.
    private var held: [(index: Int, second: Second)] = []
    /// The host time past the last second released to the gate.
    private var releasedEnd: UInt64?
    private var gate = EnergyGate()
    private var cutter = ConversationCutter()
    private var buffer: [Int: Second] = [:]
    private var nextFeed = 0
    private var session: Session?
    private var generation = 0
    /// A piece ended: the session closes once every reply came, and a new one opens if the gate is still open.
    private var rotateSession = false
    private var conversation: Conversation?
    private var conversationsBegun = 0

    private var mutes: [Mute] = []
    private var activeDictations: Set<UUID> = []
    /// The key-down that opened the current dictation mute; its settle ends the mute and its late spans.
    private var dictationKey: UUID?
    /// Settles that came before their key-down (D6.10), newest last.
    private var earlySettles: [(id: UUID, at: UInt64)] = []
    /// The own-sound mutes last derived from the owner's signals (`AlwaysOnRewrites.ownSounds`): Halo's own sound
    /// plays at an instant when the latest signal at or before it is a start, whatever order or path they came by
    /// (D6.10).
    private var ownSoundRuns: [Mute] = []
    /// The owner keeps this many own-sound signals; past it the earliest is forgotten. A mute is open only while the
    /// latest signal is a start, so forgetting the earliest never leaves one open; a signal older than every kept one
    /// is then ignored (D6.10).
    static let ownSoundSignalLimit = 32

    public init(_ dependencies: Dependencies) {
        self.dependencies = dependencies
        clock = AlwaysOnClock(timebase: dependencies.timebase)
        (events, eventContinuation) = AsyncStream.makeStream(of: AlwaysOnRecorderEvent.self)
    }

    /// What was reported on `events`, for tests.
    private(set) var reported: [AlwaysOnRecorderEvent] = []

    /// Seconds held in memory, for tests.
    var bufferedSeconds: Int { buffer.count }

    /// Written seconds kept to zero them after a late signal, for tests.
    var rememberedSeconds: Int { dependencies.rewrites.rememberedSeconds }

    /// Seconds of silence waiting after the open piece's last journaled second, for tests.
    var waitingSeconds: Int {
        guard cutter.pieceOpen, let journaled = cutter.lastJournaled else { return 0 }
        return max(0, nextFeed - 1 - journaled)
    }

    /// Adds the standing demand and starts reading. Throws when the microphone cannot start.
    public func start() async throws {
        guard phase == .idle else { return }
        phase = .starting
        let source = dependencies.source
        do {
            try await MainActor.run { try source.startInput() }
        } catch {
            phase = .idle
            throw error
        }
        // A stop that came while the input started wins.
        guard phase == .starting else {
            await MainActor.run { source.stopInput() }
            return
        }
        phase = .running
        endActivity = dependencies.beginActivity()
        startDetector()
        startSink()
        if let sinkTask {
            writer = dependencies.rewrites.register(recorder: self, sink: dependencies.sink, drained: sinkTask)
        }
        seedOwnSounds()
        let chunks = source.timedChunks()
        consumeTask = Task { [weak self] in
            for await chunk in chunks {
                guard let self else { return }
                await self.ingest(chunk)
            }
        }
    }

    /// Ends recording at `hostTime` (Pause, Off, quit): journals the open piece's last seconds up to that instant
    /// when they follow its speech without a wait, ends the conversation, drops what waits, removes the demand, and
    /// returns when every write has finished. The flush and the end come before the first suspension, so a signal
    /// that comes while the input stops finds the flushed seconds in `rewrites`. Nothing later than `hostTime` is
    /// written, except zeros that fill the last whole second. Seconds still in the holdback are written only with
    /// `signalsDelivered`: the owner states that every dictation and own-sound signal from before `hostTime` already
    /// reached the recorder (one serial path for signals and the stop, task 5.12); otherwise a key-down still on its
    /// way could not zero them.
    public func stop(at hostTime: UInt64, signalsDelivered: Bool = false) async {
        guard phase == .running else {
            if phase != .finished {
                phase = .finished
                eventContinuation.finish()
            }
            await sinkTask?.value
            return
        }
        phase = .finished
        consumeTask?.cancel()
        flushOpenPiece(cut: hostTime, includingHeld: signalsDelivered)
        finish()
        let source = dependencies.source
        await MainActor.run { source.stopInput() }
        await sinkTask?.value
    }

    /// Mutes the input for a dictation, from its key-down until it settled (D6). `hostTime` is when the owner saw
    /// `signal`: a key-down's mute starts at the earlier of it and the key-down's own instant, and a settled
    /// dictation's mute ends at it. A settle that comes before its key-down is kept, so the mute it ends still ends
    /// (D6.10). After the recorder stopped, the signal goes to the owner's `rewrites`, which gives it to a newer
    /// recorder that runs, or else zeroes what this recorder wrote.
    public func dictation(_ signal: DictationSignal, at hostTime: UInt64) {
        if !accept(signal, at: hostTime) { dependencies.rewrites.dictation(signal, at: hostTime) }
    }

    /// Applies a dictation signal unless the recorder finished; false when it did.
    func accept(_ signal: DictationSignal, at hostTime: UInt64) -> Bool {
        guard phase != .finished else { return false }
        switch signal {
        case .keyDown(let id, let uptimeNanoseconds):
            let start = min(clock.ticks(uptimeNanoseconds: uptimeNanoseconds), hostTime)
            if let early = earlySettles.firstIndex(where: { $0.id == id }) {
                let end = max(earlySettles.remove(at: early).at, start)
                mutes.append(Mute(kind: .dictation, start: start, end: end))
                zeroLate(from: start, to: end, kind: .dictation, key: id)
                return true
            }
            guard activeDictations.insert(id).inserted else { return true }
            guard activeDictations.count == 1 else {
                // Overlapping dictations share one mute; a key-down from earlier, on another path, moves its start.
                if let open = mutes.lastIndex(where: { $0.kind == .dictation && $0.end == nil }),
                    start < mutes[open].start
                {
                    let later = mutes[open].start
                    mutes[open].start = start
                    zeroLate(from: start, to: later, kind: .dictation, key: nil)
                }
                return true
            }
            dictationKey = id
            mutes.append(Mute(kind: .dictation, start: start))
            zeroLate(from: start, to: nil, kind: .dictation, key: id)
        case .settled(let id, _, _, _, _):
            guard activeDictations.remove(id) != nil else {
                earlySettles.append((id, hostTime))
                if earlySettles.count > Self.earlyCloseLimit { earlySettles.removeFirst() }
                // Its key-down may have reached an earlier recorder or the owner late: its span ends here.
                send(dependencies.rewrites.settled(key: id, at: hostTime, caller: phase == .running ? writer : nil))
                return true
            }
            guard activeDictations.isEmpty else { return true }
            close(.dictation, at: hostTime)
            cutSpans(at: hostTime)
            if let key = dictationKey {
                dictationKey = nil
                send(dependencies.rewrites.settled(key: key, at: hostTime, caller: writer))
            }
        }
        return true
    }

    /// Mutes the input while Halo plays sound on the speakers (D6), with no span, from the instant playback started
    /// to the instant it stopped plus the output latency and 100 ms (D6.9). A stop that comes before its start is
    /// kept and ends the mute its start opens (D6.10). Before the recorder runs or after it stopped, the signal goes
    /// to the owner's `rewrites`, which has the running recorder derive its mutes again.
    public func ownSound(playing: Bool, at hostTime: UInt64) {
        if !acceptOwnSound(playing: playing, at: hostTime) {
            dependencies.rewrites.ownSound(playing: playing, at: hostTime)
        }
    }

    /// Applies an own-sound signal while the recorder runs; false before it runs or after it finished.
    func acceptOwnSound(playing: Bool, at hostTime: UInt64) -> Bool {
        guard phase == .running else { return false }
        let end = playing ? nil : hostTime &+ clock.ticks(seconds: ownSoundStopPadding())
        applyOwnSounds(dependencies.rewrites.ownSounds(adding: .init(instant: hostTime, playing: playing, end: end)))
        return true
    }

    /// Derives the own-sound mutes again from the owner's signals, after `AlwaysOnRewrites` took one on a stale path
    /// or from the owner while this recorder runs; false once it finished.
    func refreshOwnSounds() -> Bool {
        guard phase != .finished else { return false }
        applyOwnSounds(dependencies.rewrites.ownSounds(adding: nil))
        return true
    }

    private func applyOwnSounds(_ signals: [AlwaysOnRewrites.OwnSoundSignal]) {
        let runs = self.runs(of: signals)
        let previous = ownSoundRuns
        ownSoundRuns = runs
        mutes.removeAll { $0.kind == .ownSound }
        mutes.append(contentsOf: runs)
        // A new signal ends a run no later than before, so only a run with a new start zeroes written seconds. A route
        // change can lengthen the padding of a stop `AlwaysOnRewrites` took; seconds written in the added tail stay.
        for run in runs where !previous.contains(where: { $0.start == run.start }) {
            zeroLate(from: run.start, to: run.end, kind: .ownSound, key: nil)
        }
    }

    /// The runs of the signals any recorder or the owner saw, so a recorder that starts while a sound plays mutes it
    /// from its first second; it has written nothing, so nothing is zeroed late.
    private func seedOwnSounds() {
        ownSoundRuns = runs(of: dependencies.rewrites.ownSounds(adding: nil))
        mutes.removeAll { $0.kind == .ownSound }
        mutes.append(contentsOf: ownSoundRuns)
    }

    /// The output latency, at most 1 s, plus the room's 100 ms (D6.9).
    private func ownSoundStopPadding() -> Double {
        max(0, min(dependencies.outputLatency(), Self.outputLatencyLimit)) + Self.ownSoundPadding
    }

    private func runs(of signals: [AlwaysOnRewrites.OwnSoundSignal]) -> [Mute] {
        // A run opens at a start with none open and ends at the next stop; a stop with none open ends nothing. A stop
        // the owner took while no recorder ran has no end yet and is padded here.
        var runs: [Mute] = []
        var open: UInt64?
        for signal in signals {
            if signal.playing {
                if open == nil { open = signal.instant }
            } else if let start = open {
                let end = signal.end ?? signal.instant &+ clock.ticks(seconds: ownSoundStopPadding())
                runs.append(Mute(kind: .ownSound, start: start, end: max(end, start)))
                open = nil
            }
        }
        if let open { runs.append(Mute(kind: .ownSound, start: open)) }
        return runs
    }

    /// Waits until every reply and every write asked for so far was handled, and, for at most 10 s, every late zero
    /// of a stopped recorder, so a zero that never lands fails a test's check instead of hanging it. Tests only.
    func settled() async {
        if let detectorOps {
            await withCheckedContinuation { detectorOps.yield(.barrier($0)) }
        }
        if let sinkOps {
            await withCheckedContinuation { sinkOps.yield(.barrier($0)) }
        } else {
            await sinkTask?.value
        }
        await stopInputTask?.value
        _ = await dependencies.rewrites.drain(timeout: .seconds(10))
    }

    // MARK: Input

    func ingest(_ chunk: TimedChunk) {
        guard phase == .running else { return }
        if !hasRun || chunk.discontinuity || jumped(chunk) {
            newRun(at: chunk.hostTime, deviceChanged: chunk.deviceChanged)
        }
        guard phase == .running else { return }
        anchors.append((nextSecond * Self.sampleRate + partial.count, chunk.hostTime))
        partial += chunk.samples
        streamEnd = chunk.hostTime &+ clock.ticks(samples: chunk.samples.count)
        while partial.count >= Self.sampleRate {
            let samples = Array(partial.prefix(Self.sampleRate))
            partial.removeFirst(Self.sampleRate)
            let index = nextSecond
            nextSecond += 1
            held.append((index, placed(index, samples: samples)))
        }
        release(through: streamEnd)
    }

    /// True when `chunk` starts more than `jumpLimit` from where the last one ended.
    private func jumped(_ chunk: TimedChunk) -> Bool {
        guard hasRun else { return false }
        return abs(clock.samples(from: streamEnd, to: chunk.hostTime)) > Int(Self.jumpLimit * Double(Self.sampleRate))
    }

    /// A discontinuity: the open conversation ends, since it never spans a hole, and everything starts again. Held
    /// seconds whose holdback ended by `hostTime` go through first; the rest are dropped. The gate keeps its floor,
    /// except after a device change, when it learns the new room (D6.7).
    private func newRun(at hostTime: UInt64, deviceChanged: Bool) {
        if hasRun {
            release(through: hostTime)
            held = []
            closeSession()
            feed()
            apply(cutter.end())
        }
        hasRun = true
        rotateSession = false
        anchors = []
        streamEnd = hostTime
        partial = []
        nextSecond = 0
        // The floor carries over, so a run that starts in speech does not take the speech for its floor; a new
        // device's room is learned again.
        gate = deviceChanged ? EnergyGate() : gate.restarted()
        cutter = ConversationCutter()
        buffer = [:]
        nextFeed = 0
    }

    /// Releases, in order, each held second whose end, on its own chunks' host times, plus the holdback is at or
    /// before `limit`, with its mutes.
    private func release(through limit: UInt64) {
        let wait = clock.ticks(seconds: Self.holdback)
        while phase == .running, let first = held.first, end(of: first.second) &+ wait <= limit {
            held.removeFirst()
            var second = first.second
            applyMutes(to: &second)
            releasedEnd = end(of: second)
            process(first.index, second)
        }
        pruneMutes()
    }

    private func process(_ index: Int, _ second: Second) {
        if rotateSession, session?.pending.isEmpty ?? true {
            rotateSession = false
            closeSession()
        }
        let keepFrom = gate.process(second.samples, muted: second.muted).lazy.compactMap { event -> Int64? in
            if case .opened(let keepFrom) = event { keepFrom } else { nil }
        }.first
        buffer[index] = second
        let waitingForReplies = !(session?.pending.isEmpty ?? true)
        if gate.isOpen || keepFrom != nil || cutter.pieceOpen || waitingForReplies {
            if session == nil {
                // The gate's pre-roll still in memory goes first, so the detector hears the onset; those seconds
                // were already answered as silence, and their flags only warm the detector.
                let first = keepFrom.map { Int($0) / Self.sampleRate } ?? index
                let from = (min(first, index)...index).first { buffer[$0] != nil } ?? index
                openSession(at: from, deciding: index)
                for context in from..<index { send(context) }
            }
            send(index)
        } else {
            closeSession()
            buffer[index]?.speech = false
        }
        if let oldest = session?.pending.first, index - oldest >= Self.replyLimit {
            fail(.speechUnavailable)
            return
        }
        feed()
        trim()
    }

    // MARK: Detector

    /// A session whose first sample is second `index`'s; flags decide seconds from `deciding` on.
    private func openSession(at index: Int, deciding: Int) {
        generation += 1
        session = Session(generation: generation, start: index, last: index - 1, undecided: deciding)
        detectorOps?.yield(.open(generation))
    }

    private func send(_ index: Int) {
        guard var current = session, let second = buffer[index] else { return }
        current.last = index
        current.pending.append(index)
        session = current
        detectorOps?.yield(.send(current.generation, second.samples))
    }

    /// Closes the session; seconds still waiting for flags take what arrived.
    private func closeSession() {
        guard let current = session else { return }
        if current.undecided <= current.last {
            for index in current.undecided...current.last { decide(index) }
        }
        session = nil
        detectorOps?.yield(.close(current.generation))
    }

    private func received(_ flags: [Bool], generation: Int) {
        guard phase == .running, var current = session, current.generation == generation else { return }
        guard !flags.isEmpty else {
            fail(.speechUnavailable)
            return
        }
        // A flag belongs to the second that holds its middle sample, the one with most of its window.
        for flag in flags {
            let window = current.windows
            current.windows += 1
            guard flag else { continue }
            buffer[current.start + Self.second(ofFlag: window)]?.heard = true
        }
        if !current.pending.isEmpty { current.pending.removeFirst() }
        while current.undecided <= current.last,
            current.undecided - current.start < Self.decidedSeconds(afterFlags: current.windows)
        {
            decide(current.undecided)
            current.undecided += 1
        }
        session = current
        feed()
        trim()
    }

    /// Settles second `index` by the flags it has.
    private func decide(_ index: Int) {
        guard var second = buffer[index], second.speech == nil else { return }
        second.speech = second.heard
        buffer[index] = second
    }

    /// The session sample in the middle of flag window `window`.
    static func middle(of window: Int) -> Int { window * flagWindow + flagWindow / 2 }

    /// The session second flag `window` belongs to: the one that holds its middle sample.
    static func second(ofFlag window: Int) -> Int { middle(of: window) / sampleRate }

    /// How many of the session's seconds are decided once `count` flags came: a second is decided when the next
    /// flag's middle (flag `count`'s) is past its end, so no later flag can belong to it.
    static func decidedSeconds(afterFlags count: Int) -> Int { middle(of: count) / sampleRate }

    private func detectorFailed(generation: Int) {
        guard phase == .running, session?.generation == generation else { return }
        fail(.speechUnavailable)
    }

    private func startDetector() {
        let (ops, continuation) = AsyncStream.makeStream(of: DetectorOp.self)
        detectorOps = continuation
        let detector = dependencies.detector
        detectorTask = Task { [weak self] in
            var sessions: [Int: UUID] = [:]
            var failed: Set<Int> = []
            for await op in ops {
                switch op {
                case .open(let generation):
                    do {
                        sessions[generation] = try await detector.open()
                    } catch {
                        failed.insert(generation)
                        await self?.detectorFailed(generation: generation)
                    }
                case .send(let generation, let samples):
                    guard let id = sessions[generation], !failed.contains(generation) else { continue }
                    do {
                        let flags = try await detector.flags(samples, session: id)
                        await self?.received(flags, generation: generation)
                    } catch {
                        failed.insert(generation)
                        await self?.detectorFailed(generation: generation)
                    }
                case .close(let generation):
                    if let id = sessions.removeValue(forKey: generation) { await detector.close(id) }
                case .barrier(let continuation):
                    continuation.resume()
                }
            }
            for id in sessions.values { await detector.close(id) }
        }
    }

    // MARK: Cutter and sink

    private func feed() {
        while phase == .running, let second = buffer[nextFeed], let speech = second.speech {
            let answers = cutter.feed(second: nextFeed, hasSpeech: speech)
            nextFeed += 1
            apply(answers)
        }
    }

    private func apply(_ answers: [ConversationCutter.Answer]) {
        for answer in answers {
            switch answer {
            case .beginPiece(let at):
                if conversation == nil {
                    conversation = Conversation(number: conversationsBegun, start: at, written: at - 1)
                    conversationsBegun += 1
                    sinkOps?.yield(.beginConversation(host(ofSecond: at)))
                }
                guard var open = conversation else { continue }
                open.pieceStart = at
                open.written = at - 1
                conversation = open
                sinkOps?.yield(.beginPiece((at - open.start) * Self.sampleRate))
            case .journal(let through):
                guard var open = conversation, through > open.written else { continue }
                var samples: [Float] = []
                samples.reserveCapacity((through - open.written) * Self.sampleRate)
                for index in (open.written + 1)...through {
                    var second =
                        buffer[index] ?? Second(index: index, samples: [], dictation: [], host: host(ofSecond: index))
                    // A mute whose signal came after the second was released is applied now, as far as it is known.
                    applyMutes(to: &second)
                    let offset = (index - open.start) * Self.sampleRate
                    var whole = second.samples
                    if whole.count < Self.sampleRate {
                        whole += [Float](repeating: 0, count: Self.sampleRate - whole.count)
                    }
                    samples += whole
                    note(second, at: offset, in: &open)
                    remember(second, at: offset, in: open)
                }
                open.written = through
                conversation = open
                sinkOps?.yield(.append(samples))
                pruneMutes()
            case .endPiece:
                guard var open = conversation else { continue }
                flushSpan(&open)
                conversation = open
                sinkOps?.yield(.endPiece)
                rotateSession = true
                report(.pieceEnded(seconds: open.written - open.pieceStart + 1))
            case .endConversation:
                guard let open = conversation else { continue }
                conversation = nil
                sinkOps?.yield(.endConversation)
                report(.conversationEnded(seconds: open.written - open.start + 1))
            }
        }
    }

    /// Extends the open dictation span or starts a new one for each zeroed range of a journaled second.
    private func note(_ second: Second, at offset: Int, in open: inout Conversation) {
        let ranges = second.dictation
        guard !ranges.isEmpty else {
            flushSpan(&open)
            return
        }
        for range in ranges {
            let span = (offset + range.lowerBound)..<(offset + range.upperBound)
            if let current = open.span, current.upperBound >= span.lowerBound {
                open.span = current.lowerBound..<max(current.upperBound, span.upperBound)
            } else {
                flushSpan(&open)
                open.span = span
            }
        }
        open.spanSeconds.append((offset, marks(of: second)))
        if let last = ranges.last, last.upperBound < Self.sampleRate { flushSpan(&open) }
    }

    private func flushSpan(_ open: inout Conversation) {
        open.spanSeconds = []
        guard let span = open.span else { return }
        open.span = nil
        sinkOps?.yield(.dictation(span.lowerBound, span.upperBound))
    }

    /// The dictation mute ended at `hostTime`, after seconds were zeroed under it while it was open, which happens
    /// when the settle comes more than the holdback late: they stay zero, but the open span and the released
    /// seconds' dictation ranges end at `hostTime`, so a span never runs past the settle. A span already sent (a
    /// piece that ended first) keeps its end.
    private func cutSpans(at hostTime: UInt64) {
        if var open = conversation, let span = open.span {
            for second in open.spanSeconds {
                let past = clock.pastLast(before: hostTime, in: second.marks, count: Self.sampleRate)
                guard past < Self.sampleRate else { continue }
                let cut = second.offset + past
                open.span = cut > span.lowerBound ? span.lowerBound..<min(span.upperBound, cut) : nil
                if open.span == nil { open.spanSeconds = [] }
                conversation = open
                break
            }
        }
        for (index, var second) in buffer where !second.dictation.isEmpty {
            let past = clock.pastLast(before: hostTime, in: marks(of: second), count: second.samples.count)
            second.dictation = second.dictation.compactMap { range in
                range.lowerBound < past ? range.lowerBound..<min(range.upperBound, past) : nil
            }
            buffer[index] = second
        }
    }

    /// Drops what no answer can need: before the open piece's next second, or, with no piece open, all but the
    /// `lead` seconds before the next second to feed.
    private func trim() {
        let after = (cutter.lastJournaled ?? -1) + 1
        let keepFrom = cutter.pieceOpen ? after : max(nextFeed - ConversationCutter.lead, after)
        buffer = buffer.filter { $0.key >= keepFrom }
    }

    /// At `stop(at:)`: while the open piece is still in its speech or tail, its seconds not yet answered (their flags
    /// were not back, or, `includingHeld`, they were still held) are journaled up to `cut` with their mutes, and zeros
    /// after it, but never past the last speech second plus `tail` (D6.6, D15): what may be silence is dropped. Silence
    /// that waits is past that cap, so it is dropped too.
    private func flushOpenPiece(cut: UInt64, includingHeld: Bool) {
        guard cutter.pieceOpen, var open = conversation else { return }
        let last = cutter.lastSpeech + ConversationCutter.tail
        var samples: [Float] = []
        var index = nextFeed
        while index <= last {
            var second: Second
            if let released = buffer[index] {
                second = released
            } else if includingHeld, let waiting = held.first(where: { $0.index == index }) {
                second = waiting.second
            } else if includingHeld, index == nextSecond, !partial.isEmpty {
                second = placed(index, samples: partial + [Float](repeating: 0, count: Self.sampleRate - partial.count))
            } else {
                break
            }
            applyMutes(to: &second)
            let keep = clock.first(atOrAfter: cut, in: marks(of: second), count: Self.sampleRate)
            guard keep > 0 else { break }
            if second.samples.count < Self.sampleRate {
                second.samples += [Float](repeating: 0, count: Self.sampleRate - second.samples.count)
            }
            if keep < Self.sampleRate {
                for sample in keep..<Self.sampleRate { second.samples[sample] = 0 }
                second.dictation = second.dictation.compactMap { range in
                    range.lowerBound < keep ? range.lowerBound..<min(range.upperBound, keep) : nil
                }
            }
            samples += second.samples
            note(second, at: (index - open.start) * Self.sampleRate, in: &open)
            remember(second, at: (index - open.start) * Self.sampleRate, in: open)
            open.written = index
            index += 1
        }
        conversation = open
        if !samples.isEmpty { sinkOps?.yield(.append(samples)) }
    }

    private func startSink() {
        let (ops, continuation) = AsyncStream.makeStream(of: SinkOp.self)
        sinkOps = continuation
        let sink = dependencies.sink
        sinkTask = Task { [weak self] in
            var writing = true
            for await op in ops {
                do {
                    switch op {
                    case .beginConversation(let hostTime): if writing { try await sink.beginConversation(at: hostTime) }
                    case .beginPiece(let offset): if writing { try await sink.beginPiece(at: offset) }
                    case .append(let samples): if writing { try await sink.append(samples) }
                    case .dictation(let start, let end): if writing { try await sink.dictation(from: start, to: end) }
                    // A late zero is tried after a failure too: what was written must not stay (D6.8).
                    case .zero(let number, let start, let end):
                        try await sink.zero(conversation: number, from: start, to: end)
                    case .lateDictation(let number, let start, let end):
                        try await sink.dictation(conversation: number, from: start, to: end)
                    // Ends are tried after a failure too, so the store seals and closes what it opened.
                    case .endPiece: try await sink.endPiece()
                    case .endConversation: try await sink.endConversation()
                    case .barrier(let continuation): continuation.resume()
                    }
                } catch {
                    if writing { await self?.sinkFailed() }
                    writing = false
                }
            }
        }
    }

    private func sinkFailed() {
        guard phase == .running else { return }
        fail(.journalFailed)
    }

    // MARK: Ending

    /// The detector or the sink failed: end the conversation, stop the input and the recorder, and report it once.
    private func fail(_ event: AlwaysOnRecorderEvent) {
        guard phase == .running else { return }
        phase = .finished
        let source = dependencies.source
        stopInputTask = Task { @MainActor in source.stopInput() }
        consumeTask?.cancel()
        finish(reporting: event)
    }

    /// Ends the open conversation, closes the session and both loops, and ends the activity. A detector call that
    /// never returns is not waited for.
    private func finish(reporting event: AlwaysOnRecorderEvent? = nil) {
        apply(cutter.end())
        if let event { report(event) }
        closeSession()
        buffer = [:]
        held = []
        partial = []
        mutes = []
        detectorOps?.finish()
        detectorOps = nil
        sinkOps?.finish()
        sinkOps = nil
        endActivity?()
        endActivity = nil
        if let writer { dependencies.rewrites.retire(writer: writer) }
        eventContinuation.finish()
    }

    private func report(_ event: AlwaysOnRecorderEvent) {
        reported.append(event)
        eventContinuation.yield(event)
    }

    // MARK: Time

    private func close(_ kind: MuteKind, at hostTime: UInt64) {
        guard let index = mutes.lastIndex(where: { $0.kind == kind && $0.end == nil }) else { return }
        mutes[index].end = max(hostTime, mutes[index].start)
    }

    /// Zeroes every muted sample of `second` and records the ranges a dictation zeroed and the ranges any mute
    /// zeroed. Mutes that ended within it are done.
    private func applyMutes(to second: inout Second) {
        let count = second.samples.count
        let marks = marks(of: second)
        var dictation = second.dictation
        var muted = second.muted
        for mute in mutes {
            // The earliest sample any chunk maps at or after the start, the latest before the end (D6.7).
            let lower = clock.first(atOrAfter: mute.start, in: marks, count: count)
            let upper = mute.end.map { clock.pastLast(before: $0, in: marks, count: count) } ?? count
            guard lower < upper else { continue }
            for sample in lower..<upper { second.samples[sample] = 0 }
            muted.append(lower..<upper)
            if mute.kind == .dictation { dictation.append(lower..<upper) }
        }
        second.dictation = Self.merged(dictation)
        second.muted = Self.merged(muted)
    }

    /// Drops the ended mutes that no second still in memory can need: those that ended before the oldest released
    /// second not yet written (or the oldest held one), less the jump limit for a backward step.
    private func pruneMutes() {
        guard let oldest = buffer.values.map(\.host).min() ?? held.first?.second.host ?? releasedEnd else { return }
        let margin = clock.ticks(seconds: Self.jumpLimit)
        guard oldest > margin else { return }
        mutes.removeAll { mute in mute.end.map { $0 <= oldest - margin } ?? false }
    }

    /// Second `index` of the run with `samples`, anchored to the chunks that hold them.
    private func placed(_ index: Int, samples: [Float]) -> Second {
        let start = index * Self.sampleRate
        let host = host(ofSample: start)
        var marks: [AlwaysOnClock.Mark] = [(0, host)]
        for anchor in anchors where anchor.sample > start && anchor.sample < start + Self.sampleRate {
            marks.append((anchor.sample - start, anchor.host))
        }
        return Second(index: index, samples: samples, dictation: [], host: host, anchors: marks)
    }

    private func marks(of second: Second) -> [AlwaysOnClock.Mark] {
        second.anchors.isEmpty ? [(0, second.host)] : second.anchors
    }

    /// The host time just past `second`'s last sample, on its chunks' host times.
    private func end(of second: Second) -> UInt64 { clock.end(of: marks(of: second), count: Self.sampleRate) }

    /// Keeps a written second's place in the owner's `rewrites`, so a late signal can still zero it (D6.8).
    private func remember(_ second: Second, at offset: Int, in open: Conversation) {
        guard let writer else { return }
        dependencies.rewrites.remember(
            writer: writer, conversation: open.number, offset: offset, marks: marks(of: second))
    }

    /// A key-down or own sound whose mute starts before seconds already written: the owner's `rewrites` zeroes them
    /// from `start` (to `end` when known), returning this recorder's own zeroes to send in order with its writes.
    /// Released seconds not yet written take the mute when they are written; held seconds and the partial second
    /// when they are released. One whose instant is before the end of a released second is logged with how late it
    /// was, whether a written second held it, and whether written audio older than the window did (`beyond`).
    private func zeroLate(from start: UInt64, to end: UInt64?, kind: MuteKind, key: UUID?) {
        let result = dependencies.rewrites.late(
            from: start, to: end, cause: kind == .dictation ? .dictation : .ownSound, key: key,
            caller: phase == .running ? writer : nil)
        send(result.rewrites)
        guard hasRun, phase == .running, let releasedEnd, start < releasedEnd else { return }
        let late = clock.milliseconds(from: start, to: releasedEnd)
        switch kind {
        case .dictation:
            HaloLog.app.notice(
                "alwaysOn keyDown late ms=\(late, privacy: .public) written=\(result.written ? 1 : 0, privacy: .public) beyond=\(result.beyond ? 1 : 0, privacy: .public)"
            )
        case .ownSound:
            HaloLog.app.notice(
                "alwaysOn ownSound late ms=\(late, privacy: .public) written=\(result.written ? 1 : 0, privacy: .public) beyond=\(result.beyond ? 1 : 0, privacy: .public)"
            )
        }
    }

    /// Sends this recorder's own late zeroes and spans, in order with its writes.
    private func send(_ rewrites: [AlwaysOnRewrites.Rewrite]) {
        for rewrite in rewrites {
            switch rewrite {
            case .zero(let number, let start, let end):
                sinkOps?.yield(.zero(conversation: number, from: start, to: end))
            case .dictation(let number, let start, let end):
                sinkOps?.yield(.lateDictation(conversation: number, from: start, to: end))
            }
        }
    }

    /// Sorted ranges with overlapping and touching ones joined.
    static func merged(_ ranges: [Range<Int>]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = result.last, last.upperBound >= range.lowerBound {
                result[result.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                result.append(range)
            }
        }
        return result
    }

    /// The host time of run sample `sample`, from the chunk that holds it. Anchors before that chunk are dropped, so
    /// samples are asked for in order.
    private func host(ofSample sample: Int) -> UInt64 {
        while anchors.count > 1, anchors[1].sample <= sample { anchors.removeFirst() }
        guard let anchor = anchors.first else { return streamEnd }
        return anchor.host &+ clock.ticks(samples: sample - anchor.sample)
    }

    /// The host time of second `index`'s first sample: its own anchor when it is in memory, else counted from the
    /// nearest second that is.
    private func host(ofSecond index: Int) -> UInt64 {
        if let second = buffer[index] { return second.host }
        guard let nearest = buffer.keys.min(by: { abs($0 - index) < abs($1 - index) }), let base = buffer[nearest]
        else { return streamEnd }
        let distance = clock.ticks(samples: abs(index - nearest) * Self.sampleRate)
        return index >= nearest ? base.host &+ distance : base.host &- distance
    }
}
