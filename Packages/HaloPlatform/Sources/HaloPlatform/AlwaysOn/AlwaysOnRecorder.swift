import Foundation
import HaloCore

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
        /// Mach host time now.
        public var now: @Sendable () -> UInt64
        /// Begins the App Nap activity while recording and returns its end.
        public var beginActivity: @Sendable () -> @Sendable () -> Void

        public init(
            source: any MeetingMicSource, detector: any AlwaysOnDetector, sink: any AlwaysOnSink,
            timebase: MachTimebase, now: @escaping @Sendable () -> UInt64,
            beginActivity: @escaping @Sendable () -> @Sendable () -> Void = AlwaysOnRecorder.liveActivity
        ) {
            self.source = source
            self.detector = detector
            self.sink = sink
            self.timebase = timebase
            self.now = now
            self.beginActivity = beginActivity
        }
    }

    static let sampleRate = 16_000
    /// Samples per speech flag (`VoiceGate.windowSamples` in the service).
    static let flagWindow = 4_096
    /// A reply this many seconds late counts as a lost service.
    static let replyLimit = 30

    /// Holds App Nap off without keeping the Mac awake (D6).
    public static let liveActivity: @Sendable () -> @Sendable () -> Void = {
        let token = ActivityToken(
            ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep, reason: "Always-on records speech"))
        return { ProcessInfo.processInfo.endActivity(token.value) }
    }

    private final class ActivityToken: @unchecked Sendable {
        let value: any NSObjectProtocol
        init(_ value: any NSObjectProtocol) { self.value = value }
    }

    private enum Phase { case idle, starting, running, finished }

    private struct Second {
        var samples: [Float]
        /// Ranges inside the second that a dictation zeroed.
        var dictation: [Range<Int>]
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

    // One run: the stream from the start or from a discontinuity.
    private var hasRun = false
    private var baseHost: UInt64 = 0
    private var partial: [Float] = []
    private var nextSecond = 0
    private var gate = EnergyGate()
    private var cutter = ConversationCutter()
    private var buffer: [Int: Second] = [:]
    private var nextFeed = 0
    private var session: Session?
    private var generation = 0
    /// A piece ended: the session closes once every reply came, and a new one opens if the gate is still open.
    private var rotateSession = false
    private var conversation: Conversation?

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
    /// last whole second.
    public func stop(at hostTime: UInt64) async {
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
        flushOpenPiece(through: index(at: hostTime))
        finish()
        await sinkTask?.value
    }

    /// Mutes the input for a dictation, from its key-down until it settled (D6).
    public func dictation(_ signal: DictationSignal) {
        switch signal {
        case .keyDown(let id, let uptimeNanoseconds):
            guard activeDictations.insert(id).inserted, activeDictations.count == 1 else { return }
            let start = ticks(uptimeNanoseconds: uptimeNanoseconds)
            mutes.append(Mute(kind: .dictation, start: start))
            zeroHeldSeconds(from: start)
        case .settled(let id, _, _, _, _):
            guard activeDictations.remove(id) != nil, activeDictations.isEmpty else { return }
            close(.dictation)
        }
    }

    /// Mutes the input while Halo plays sound on the speakers (D6), with no span.
    public func ownSound(playing: Bool) {
        if playing {
            guard !mutes.contains(where: { $0.kind == .ownSound && $0.end == nil }) else { return }
            mutes.append(Mute(kind: .ownSound, start: dependencies.now()))
        } else {
            close(.ownSound)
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
        if !hasRun || chunk.discontinuity { newRun(at: chunk.hostTime) }
        partial += chunk.samples
        while partial.count >= Self.sampleRate, phase == .running {
            var samples = Array(partial.prefix(Self.sampleRate))
            partial.removeFirst(Self.sampleRate)
            let second = nextSecond
            nextSecond += 1
            let dictation = applyMutes(to: &samples, from: second * Self.sampleRate)
            process(second, Second(samples: samples, dictation: dictation))
        }
    }

    /// A discontinuity: the open conversation ends, since it never spans a hole, and everything starts again.
    private func newRun(at hostTime: UInt64) {
        if hasRun {
            closeSession()
            feed()
            apply(cutter.end())
        }
        hasRun = true
        rotateSession = false
        baseHost = hostTime
        partial = []
        nextSecond = 0
        gate = EnergyGate()
        cutter = ConversationCutter()
        buffer = [:]
        nextFeed = 0
    }

    private func process(_ index: Int, _ second: Second) {
        if rotateSession, session?.pending.isEmpty ?? true {
            rotateSession = false
            closeSession()
        }
        let keepFrom = gate.process(second.samples).lazy.compactMap { event -> Int64? in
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
            buffer[current.start + Self.middle(of: window) / Self.sampleRate]?.heard = true
        }
        if !current.pending.isEmpty { current.pending.removeFirst() }
        // A second is decided once the next flag's middle is past its end.
        while current.undecided <= current.last,
            Self.middle(of: current.windows) >= (current.undecided - current.start + 1) * Self.sampleRate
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
                    conversation = Conversation(start: at, written: at - 1)
                    sinkOps?.yield(.beginConversation(hostTime(at: at * Self.sampleRate)))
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
                    let second = buffer[index] ?? Second(samples: [], dictation: [])
                    let offset = (index - open.start) * Self.sampleRate
                    var whole = second.samples
                    if whole.count < Self.sampleRate {
                        whole += [Float](repeating: 0, count: Self.sampleRate - whole.count)
                    }
                    samples += whole
                    note(second.dictation, at: offset, in: &open)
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

    /// At `stop(at:)`: while the open piece is still in its speech or tail with nothing waiting, its seconds not yet
    /// answered (their flags were not back) are journaled up to `cut`, with zeros after it.
    private func flushOpenPiece(through cut: Int) {
        guard cutter.pieceOpen, cutter.lastJournaled == cutter.lastFed, var open = conversation else { return }
        var samples: [Float] = []
        var index = nextFeed
        while index * Self.sampleRate < cut {
            var whole: [Float]
            var dictation: [Range<Int>]
            if let second = buffer[index] {
                whole = second.samples
                dictation = second.dictation
            } else if index == nextSecond, !partial.isEmpty {
                whole = partial + [Float](repeating: 0, count: Self.sampleRate - partial.count)
                dictation = applyMutes(to: &whole, from: index * Self.sampleRate)
            } else {
                break
            }
            let keep = cut - index * Self.sampleRate
            if keep < Self.sampleRate {
                for sample in keep..<Self.sampleRate { whole[sample] = 0 }
                dictation = dictation.compactMap { range in
                    range.lowerBound < keep ? range.lowerBound..<min(range.upperBound, keep) : nil
                }
            }
            samples += whole
            note(dictation, at: (index - open.start) * Self.sampleRate, in: &open)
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

    private func close(_ kind: MuteKind) {
        guard let index = mutes.lastIndex(where: { $0.kind == kind && $0.end == nil }) else { return }
        mutes[index].end = dependencies.now()
    }

    /// Zeroes every muted sample of `samples`, which start at run sample `first`, and returns the ranges a dictation
    /// zeroed. Mutes that ended within these samples are done.
    private func applyMutes(to samples: inout [Float], from first: Int) -> [Range<Int>] {
        let end = first + samples.count
        var dictation: [Range<Int>] = []
        for mute in mutes {
            let lower = max(first, index(at: mute.start))
            let upper = min(end, mute.end.map { index(at: $0) } ?? end)
            guard lower < upper else { continue }
            for sample in lower..<upper { samples[sample - first] = 0 }
            if mute.kind == .dictation { dictation.append((lower - first)..<(upper - first)) }
        }
        mutes.removeAll { mute in mute.end.map { index(at: $0) <= end } ?? false }
        return dictation.sorted { $0.lowerBound < $1.lowerBound }
    }

    /// A key-down that arrives after its second was assembled: the seconds still in memory and not yet written are
    /// zeroed from it to their end, so the sink never gets them; only those few milliseconds may have reached the
    /// detector. A second already written stays as it was.
    private func zeroHeldSeconds(from start: UInt64) {
        guard hasRun, phase == .running else { return }
        let from = index(at: start)
        let written = conversation?.written ?? Int.min
        for key in buffer.keys.sorted() where key > written {
            let first = key * Self.sampleRate
            guard first + Self.sampleRate > from, var second = buffer[key] else { continue }
            let lower = max(from, first) - first
            for sample in lower..<second.samples.count { second.samples[sample] = 0 }
            second.dictation = Self.merged(second.dictation + [lower..<Self.sampleRate])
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

    /// The run sample of `hostTime` (negative before the run).
    private func index(at hostTime: UInt64) -> Int {
        let ticks = Double(Int64(bitPattern: hostTime &- baseHost))
        let timebase = dependencies.timebase
        let seconds = ticks * Double(timebase.numer) / Double(max(timebase.denom, 1)) / 1e9
        return Int((seconds * Double(Self.sampleRate)).rounded())
    }

    /// The host time of run sample `index`.
    private func hostTime(at index: Int) -> UInt64 {
        let timebase = dependencies.timebase
        let nanoseconds = Double(index) / Double(Self.sampleRate) * 1e9
        return baseHost &+ UInt64((nanoseconds * Double(timebase.denom) / Double(max(timebase.numer, 1))).rounded())
    }

    /// Uptime nanoseconds (`DispatchTime`) as mach host ticks through the timebase.
    private func ticks(uptimeNanoseconds: UInt64) -> UInt64 {
        let numer = UInt64(max(dependencies.timebase.numer, 1))
        let denom = UInt64(max(dependencies.timebase.denom, 1))
        return uptimeNanoseconds / numer * denom + uptimeNanoseconds % numer * denom / numer
    }
}
