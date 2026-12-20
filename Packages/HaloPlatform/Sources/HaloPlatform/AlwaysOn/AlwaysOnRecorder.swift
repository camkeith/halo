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
    /// The store seals those frames again with zeros and, if words were already made from them, removes those words
    /// as Redact does. With `dictation` the range is also a `dictation` span.
    func zero(conversation number: Int, from start: Int, to end: Int, dictation: Bool) async throws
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
/// sink until the input is `holdback` (1 s) past its end, so a key-down, Pause or Off that reaches the actor within
/// that time applies before any of it is sent or written. Inside a second, host times map through the anchor of the
/// chunk that holds them, so a gap between chunks moves nothing. A key-down or own sound that comes later still
/// zeroes what was written in the last `rewriteWindow` (5 minutes) through the sink's `zero` (D6.8).
///
/// A dictation zeroes the input from its `keyDown` to its `settled`, in what goes to the detector and the sink, and
/// is written as a `dictation` span; Halo's own sound is zeroed the same way without a span. Pause, Off and quit end
/// the open conversation at once with `stop(at:)`. A failed detector or sink ends it and stops the recorder, which
/// is used once: the owner makes a new one to record again.
public actor AlwaysOnRecorder {
    public struct Dependencies: Sendable {
        public var source: any MeetingMicSource
        public var detector: any AlwaysOnDetector
        public var sink: any AlwaysOnSink
        public var timebase: MachTimebase
        /// Begins the App Nap activity while recording and returns its end.
        public var beginActivity: @Sendable () -> @Sendable () -> Void

        public init(
            source: any MeetingMicSource, detector: any AlwaysOnDetector, sink: any AlwaysOnSink,
            timebase: MachTimebase,
            beginActivity: @escaping @Sendable () -> @Sendable () -> Void = AlwaysOnRecorder.liveActivity
        ) {
            self.source = source
            self.detector = detector
            self.sink = sink
            self.timebase = timebase
            self.beginActivity = beginActivity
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
    static let rewriteWindow = 300.0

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
        var anchors: [(offset: Int, host: UInt64)] = []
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
        case zero(Int, Int, Int, Bool)
        case endPiece
        case endConversation
        case barrier(CheckedContinuation<Void, Never>)
    }

    /// A second written to the sink, kept to zero it if a signal comes late: no samples.
    private struct Written {
        let conversation: Int
        /// Its first sample, from its conversation's start.
        let offset: Int
        let second: Second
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
    /// The host time past the last second written to the sink.
    private var writtenEnd: UInt64?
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
    /// Seconds written in the last `rewriteWindow`, oldest first.
    private var written: [Written] = []
    /// The host time past the newest second dropped from `written`.
    private var forgottenEnd: UInt64?

    private var mutes: [Mute] = []
    private var activeDictations: Set<UUID> = []

    public init(_ dependencies: Dependencies) {
        self.dependencies = dependencies
        (events, eventContinuation) = AsyncStream.makeStream(of: AlwaysOnRecorderEvent.self)
    }

    /// What was reported on `events`, for tests.
    private(set) var reported: [AlwaysOnRecorderEvent] = []

    /// Seconds held in memory, for tests.
    var bufferedSeconds: Int { buffer.count }

    /// Written seconds kept to zero them after a late signal, for tests.
    var rememberedSeconds: Int { written.count }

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
        let chunks = source.timedChunks()
        consumeTask = Task { [weak self] in
            for await chunk in chunks {
                guard let self else { return }
                await self.ingest(chunk)
            }
        }
    }

    /// Ends recording at `hostTime` (Pause, Off, quit): removes the demand, journals the open piece's last seconds up
    /// to that instant when they follow its speech without a wait, ends the conversation, drops what waits, and
    /// returns when every write has finished. Nothing later than `hostTime` is written, except zeros that fill the
    /// last whole second. Seconds still in the holdback are written only with `signalsDelivered`: the owner states
    /// that every dictation and own-sound signal from before `hostTime` already reached the recorder (one serial path
    /// for signals and the stop, task 5.12); otherwise a key-down still on its way could not zero them.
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
        let source = dependencies.source
        await MainActor.run { source.stopInput() }
        consumeTask?.cancel()
        flushOpenPiece(cut: hostTime, includingHeld: signalsDelivered)
        finish()
        await sinkTask?.value
    }

    /// Mutes the input for a dictation, from its key-down until it settled (D6). `hostTime` is when the owner saw
    /// `signal`: a key-down's mute starts at the earlier of it and the key-down's own instant, and a settled
    /// dictation's mute ends at it.
    public func dictation(_ signal: DictationSignal, at hostTime: UInt64) {
        switch signal {
        case .keyDown(let id, let uptimeNanoseconds):
            guard activeDictations.insert(id).inserted, activeDictations.count == 1 else { return }
            let start = min(ticks(uptimeNanoseconds: uptimeNanoseconds), hostTime)
            mutes.append(Mute(kind: .dictation, start: start))
            zeroLate(from: start, kind: .dictation)
        case .settled(let id, _, _, _, _):
            guard activeDictations.remove(id) != nil, activeDictations.isEmpty else { return }
            close(.dictation, at: hostTime)
        }
    }

    /// Mutes the input while Halo plays sound on the speakers (D6), with no span, from the instant playback started
    /// to the instant it stopped.
    public func ownSound(playing: Bool, at hostTime: UInt64) {
        if playing {
            guard !mutes.contains(where: { $0.kind == .ownSound && $0.end == nil }) else { return }
            mutes.append(Mute(kind: .ownSound, start: hostTime))
            zeroLate(from: hostTime, kind: .ownSound)
        } else {
            close(.ownSound, at: hostTime)
        }
    }

    /// Waits until every reply and every write asked for so far was handled. Tests only.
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
    }

    // MARK: Input

    func ingest(_ chunk: TimedChunk) {
        guard phase == .running else { return }
        if !hasRun || chunk.discontinuity || jumped(chunk) { newRun(at: chunk.hostTime) }
        guard phase == .running else { return }
        anchors.append((nextSecond * Self.sampleRate + partial.count, chunk.hostTime))
        partial += chunk.samples
        streamEnd = chunk.hostTime &+ ticks(samples: chunk.samples.count)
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
        return abs(offset(of: chunk.hostTime, from: streamEnd)) > Int(Self.jumpLimit * Double(Self.sampleRate))
    }

    /// A discontinuity: the open conversation ends, since it never spans a hole, and everything starts again. Held
    /// seconds whose holdback ended by `hostTime` go through first; the rest are dropped.
    private func newRun(at hostTime: UInt64) {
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
        // The floor carries over, so a run that starts in speech does not take the speech for its floor.
        gate = gate.restarted()
        cutter = ConversationCutter()
        buffer = [:]
        nextFeed = 0
    }

    /// Releases, in order, each held second whose end plus the holdback is at or before `limit`, with its mutes.
    private func release(through limit: UInt64) {
        let wait = ticks(samples: Self.sampleRate + Int(Self.holdback * Double(Self.sampleRate)))
        while phase == .running, let first = held.first, first.second.host &+ wait <= limit {
            held.removeFirst()
            var second = first.second
            applyMutes(to: &second)
            releasedEnd = end(of: second)
            process(first.index, second)
        }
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
                    let second =
                        buffer[index] ?? Second(index: index, samples: [], dictation: [], host: host(ofSecond: index))
                    let offset = (index - open.start) * Self.sampleRate
                    var whole = second.samples
                    if whole.count < Self.sampleRate {
                        whole += [Float](repeating: 0, count: Self.sampleRate - whole.count)
                    }
                    samples += whole
                    note(second.dictation, at: offset, in: &open)
                    remember(second, at: offset, in: open)
                }
                open.written = through
                conversation = open
                sinkOps?.yield(.append(samples))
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
    private func note(_ ranges: [Range<Int>], at offset: Int, in open: inout Conversation) {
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
        if let last = ranges.last, last.upperBound < Self.sampleRate { flushSpan(&open) }
    }

    private func flushSpan(_ open: inout Conversation) {
        guard let span = open.span else { return }
        open.span = nil
        sinkOps?.yield(.dictation(span.lowerBound, span.upperBound))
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
                applyMutes(to: &second)
            } else if includingHeld, index == nextSecond, !partial.isEmpty {
                second = placed(index, samples: partial + [Float](repeating: 0, count: Self.sampleRate - partial.count))
                applyMutes(to: &second)
            } else {
                break
            }
            let keep = min(Self.sampleRate, offset(of: cut, in: second))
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
            note(second.dictation, at: (index - open.start) * Self.sampleRate, in: &open)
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
                    case .zero(let number, let start, let end, let dictation):
                        if writing {
                            try await sink.zero(conversation: number, from: start, to: end, dictation: dictation)
                        }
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
        var dictation: [Range<Int>] = []
        var muted: [Range<Int>] = []
        for mute in mutes {
            let lower = max(0, offset(of: mute.start, in: second))
            let upper = min(count, mute.end.map { offset(of: $0, in: second) } ?? count)
            guard lower < upper else { continue }
            for sample in lower..<upper { second.samples[sample] = 0 }
            muted.append(lower..<upper)
            if mute.kind == .dictation { dictation.append(lower..<upper) }
        }
        let end = end(of: second)
        mutes.removeAll { mute in mute.end.map { $0 <= end } ?? false }
        second.dictation = Self.merged(dictation)
        second.muted = Self.merged(muted)
    }

    /// Second `index` of the run with `samples`, anchored to the chunks that hold them.
    private func placed(_ index: Int, samples: [Float]) -> Second {
        let start = index * Self.sampleRate
        let host = host(ofSample: start)
        var marks: [(offset: Int, host: UInt64)] = [(0, host)]
        for anchor in anchors where anchor.sample > start && anchor.sample < start + Self.sampleRate {
            marks.append((anchor.sample - start, anchor.host))
        }
        return Second(index: index, samples: samples, dictation: [], host: host, anchors: marks)
    }

    private func marks(of second: Second) -> [(offset: Int, host: UInt64)] {
        second.anchors.isEmpty ? [(0, second.host)] : second.anchors
    }

    /// The host time just past `second`'s last sample, from the anchor of its last chunk.
    private func end(of second: Second) -> UInt64 {
        let last = marks(of: second).last ?? (0, second.host)
        return last.host &+ ticks(samples: Self.sampleRate - last.offset)
    }

    /// The sample of `second` at `hostTime` (negative before it), through the anchor of the chunk that holds it. A
    /// host time in a gap before a chunk maps to that chunk's first sample.
    private func offset(of hostTime: UInt64, in second: Second) -> Int {
        let marks = marks(of: second)
        var index = marks.count - 1
        while index > 0, Int64(bitPattern: hostTime &- marks[index].host) < 0 { index -= 1 }
        let value = marks[index].offset + offset(of: hostTime, from: marks[index].host)
        return index + 1 < marks.count ? min(value, marks[index + 1].offset) : value
    }

    /// Keeps a written second's place, so a late signal can still zero it, for `rewriteWindow`.
    private func remember(_ second: Second, at offset: Int, in open: Conversation) {
        var bare = second
        bare.samples = []
        bare.dictation = []
        bare.muted = []
        written.append(Written(conversation: open.number, offset: offset, second: bare))
        let newest = end(of: second)
        writtenEnd = newest
        let window = ticks(samples: Int(Self.rewriteWindow * Double(Self.sampleRate)))
        while let oldest = written.first, end(of: oldest.second) &+ window < newest {
            forgottenEnd = end(of: oldest.second)
            written.removeFirst()
        }
    }

    /// A key-down or own sound whose instant is before the end of a second already released (sent to the detector,
    /// and perhaps written): the released seconds not yet written are zeroed from it to their end, so the sink never
    /// gets them, and the written ones of the last `rewriteWindow` are zeroed through the sink's `zero`. Held seconds
    /// and the partial second take the mute when they are released. A late one is logged with how late it was,
    /// whether a written second held it, and whether written audio older than the window did (`beyond`).
    private func zeroLate(from start: UInt64, kind: MuteKind) {
        guard hasRun, phase == .running, let releasedEnd, start < releasedEnd else { return }
        let late = dependencies.timebase.nanoseconds(releasedEnd &- start) / 1_000_000
        let wasWritten = writtenEnd.map { start < $0 } ?? false
        let beyond = forgottenEnd.map { start < $0 } ?? false
        switch kind {
        case .dictation:
            HaloLog.app.notice(
                "alwaysOn keyDown late ms=\(late, privacy: .public) written=\(wasWritten ? 1 : 0, privacy: .public) beyond=\(beyond ? 1 : 0, privacy: .public)"
            )
        case .ownSound:
            HaloLog.app.notice(
                "alwaysOn ownSound late ms=\(late, privacy: .public) written=\(wasWritten ? 1 : 0, privacy: .public) beyond=\(beyond ? 1 : 0, privacy: .public)"
            )
        }
        let isDictation = kind == .dictation
        var ranges: [(conversation: Int, range: Range<Int>)] = []
        for entry in written where start < end(of: entry.second) {
            let lower = entry.offset + max(0, offset(of: start, in: entry.second))
            let upper = entry.offset + Self.sampleRate
            guard lower < upper else { continue }
            if let last = ranges.last, last.conversation == entry.conversation, last.range.upperBound >= lower {
                ranges[ranges.count - 1].range = last.range.lowerBound..<max(last.range.upperBound, upper)
            } else {
                ranges.append((entry.conversation, lower..<upper))
            }
        }
        for zeroed in ranges {
            sinkOps?.yield(.zero(zeroed.conversation, zeroed.range.lowerBound, zeroed.range.upperBound, isDictation))
        }
        let writtenSecond = conversation?.written ?? Int.min
        for key in buffer.keys.sorted() where key > writtenSecond {
            guard var second = buffer[key] else { continue }
            let lower = max(0, offset(of: start, in: second))
            guard lower < second.samples.count else { continue }
            for sample in lower..<second.samples.count { second.samples[sample] = 0 }
            if isDictation { second.dictation = Self.merged(second.dictation + [lower..<Self.sampleRate]) }
            buffer[key] = second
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
        return anchor.host &+ ticks(samples: sample - anchor.sample)
    }

    /// The host time of second `index`'s first sample: its own anchor when it is in memory, else counted from the
    /// nearest second that is.
    private func host(ofSecond index: Int) -> UInt64 {
        if let second = buffer[index] { return second.host }
        guard let nearest = buffer.keys.min(by: { abs($0 - index) < abs($1 - index) }), let base = buffer[nearest]
        else { return streamEnd }
        let distance = ticks(samples: abs(index - nearest) * Self.sampleRate)
        return index >= nearest ? base.host &+ distance : base.host &- distance
    }

    /// Mach ticks for `count` samples (at least 0).
    private func ticks(samples count: Int) -> UInt64 {
        let timebase = dependencies.timebase
        let nanoseconds = Double(max(count, 0)) / Double(Self.sampleRate) * 1e9
        return UInt64((nanoseconds * Double(timebase.denom) / Double(max(timebase.numer, 1))).rounded())
    }

    /// Samples from host time `origin` to `hostTime`, negative before it.
    private func offset(of hostTime: UInt64, from origin: UInt64) -> Int {
        let ticks = Double(Int64(bitPattern: hostTime &- origin))
        let timebase = dependencies.timebase
        let seconds = ticks * Double(timebase.numer) / Double(max(timebase.denom, 1)) / 1e9
        return Int((seconds * Double(Self.sampleRate)).rounded())
    }

    /// Uptime nanoseconds (`DispatchTime`) as mach host ticks through the timebase.
    private func ticks(uptimeNanoseconds: UInt64) -> UInt64 {
        let numer = UInt64(max(dependencies.timebase.numer, 1))
        let denom = UInt64(max(dependencies.timebase.denom, 1))
        return uptimeNanoseconds / numer * denom + uptimeNanoseconds % numer * denom / numer
    }
}
