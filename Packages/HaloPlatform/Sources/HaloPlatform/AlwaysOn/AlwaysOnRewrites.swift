import Foundation
import HaloCore
import Synchronization

/// Where a second's samples sit on the host clock (add-always-on D6.7): the offset and host time of each chunk start
/// inside it, the first at 0. Each sample takes its host time from the anchor of its own chunk, so a gap or a small
/// backward step between chunks moves nothing.
struct AlwaysOnClock: Sendable {
    typealias Mark = (offset: Int, host: UInt64)

    static let sampleRate = 16_000
    let timebase: MachTimebase

    /// The first sample, in a second of `count` samples, whose host time is at or after `instant`; `count` when none
    /// is. With a backward step two chunks can claim the same host time, and the earlier sample wins, so a mute or
    /// a cut never starts late.
    func first(atOrAfter instant: UInt64, in marks: [Mark], count: Int) -> Int {
        var best = count
        for (index, mark) in marks.enumerated() {
            let next = index + 1 < marks.count ? marks[index + 1].offset : count
            guard mark.offset < next else { continue }
            // A candidate at or past `next` is in no sample of this chunk, so it needs no clamp.
            let candidate = max(mark.offset + samples(from: mark.host, to: instant), mark.offset)
            if candidate < next { best = min(best, candidate) }
        }
        return best
    }

    /// One past the last sample whose host time is before `instant`; 0 when none is. The latest sample wins, so a
    /// mute never ends early.
    func pastLast(before instant: UInt64, in marks: [Mark], count: Int) -> Int {
        var best = 0
        for (index, mark) in marks.enumerated() {
            let next = index + 1 < marks.count ? marks[index + 1].offset : count
            guard mark.offset < next else { continue }
            let candidate = min(max(mark.offset + samples(from: mark.host, to: instant), mark.offset), next)
            if candidate > mark.offset { best = max(best, candidate) }
        }
        return best
    }

    /// The host time just past the last sample of any chunk of the second.
    func end(of marks: [Mark], count: Int) -> UInt64 {
        var latest: UInt64 = 0
        for (index, mark) in marks.enumerated() {
            let next = index + 1 < marks.count ? marks[index + 1].offset : count
            latest = max(latest, mark.host &+ ticks(samples: next - mark.offset))
        }
        return latest
    }

    /// Mach ticks for `count` samples (at least 0).
    func ticks(samples count: Int) -> UInt64 {
        let nanoseconds = Double(max(count, 0)) / Double(Self.sampleRate) * 1e9
        return UInt64((nanoseconds * Double(timebase.denom) / Double(max(timebase.numer, 1))).rounded())
    }

    /// Mach ticks for `seconds` (at least 0).
    func ticks(seconds: Double) -> UInt64 { ticks(samples: Int((seconds * Double(Self.sampleRate)).rounded())) }

    /// Samples from host time `origin` to `hostTime`, negative before it.
    func samples(from origin: UInt64, to hostTime: UInt64) -> Int {
        let ticks = Double(Int64(bitPattern: hostTime &- origin))
        let seconds = ticks * Double(timebase.numer) / Double(max(timebase.denom, 1)) / 1e9
        return Int((seconds * Double(Self.sampleRate)).rounded())
    }

    /// Uptime nanoseconds (`DispatchTime`) as mach host ticks through the timebase.
    func ticks(uptimeNanoseconds: UInt64) -> UInt64 {
        let numer = UInt64(max(timebase.numer, 1))
        let denom = UInt64(max(timebase.denom, 1))
        return uptimeNanoseconds / numer * denom + uptimeNanoseconds % numer * denom / numer
    }

    /// Milliseconds from `earlier` to `later`, 0 when `later` is not after it.
    func milliseconds(from earlier: UInt64, to later: UInt64) -> UInt64 {
        later > earlier ? timebase.nanoseconds(later - earlier) / 1_000_000 : 0
    }
}

/// Late zeroing that outlives a recorder (add-always-on D6.8). The owner (the Always-on controller) makes one and
/// gives it to every recorder it makes. Each recorder registers its sink and remembers each second it writes, with no
/// samples; a key-down or Halo's own sound whose signal comes after those seconds were written zeroes them through
/// the sink's `zero`, for `rewriteWindow` (5 minutes) of writing after them, whether that recorder still runs or
/// stopped (Off, Pause, quit, a failure) and whether the signal reaches a newer recorder after Resume or the owner
/// with no recorder. A signal that reaches the owner's entry points or a stopped recorder while another recorder
/// runs is forwarded to the running one, in order, so it mutes what that recorder has not written yet too. A running
/// recorder sends the zeroing of its own seconds itself, in order with its writes; the seconds of a stopped recorder
/// are zeroed here, on that recorder's own queue, after its last write. A late key-down's zeroed range becomes a
/// `dictation` span only up to the instant its dictation settled.
public final class AlwaysOnRewrites: Sendable {
    enum Cause: Sendable { case dictation, ownSound }

    /// What a running recorder sends its own sink.
    enum Rewrite: Sendable, Equatable {
        case zero(conversation: Int, from: Int, to: Int)
        case dictation(conversation: Int, from: Int, to: Int)
    }

    fileprivate enum Op: Sendable {
        case zero(conversation: Int, from: Int, to: Int)
        case dictation(conversation: Int, from: Int, to: Int)
        case barrier(CheckedContinuation<Void, Never>)
    }

    private enum Signal: Sendable {
        case dictation(DictationSignal, at: UInt64)
        case ownSound(playing: Bool, at: UInt64)
        case barrier(CheckedContinuation<Void, Never>)
    }

    /// A recorder's sink queue: its ops wait for the recorder's last write, and each writer has its own, so a writer
    /// that still runs never holds another's zero back.
    struct Writer: Sendable {
        fileprivate let ops: AsyncStream<Op>.Continuation
        /// Its recorder has not finished.
        var live: Bool
    }

    /// The running recorder, held weakly so a recorder dropped without a stop is not kept.
    struct Running: Sendable {
        let writer: Int
        weak var recorder: AlwaysOnRecorder?
    }

    /// A written second.
    struct Entry: Sendable {
        let writer: Int
        let conversation: Int
        /// Its first sample, from its conversation's start.
        let offset: Int
        let marks: [AlwaysOnClock.Mark]
        let end: UInt64
    }

    /// The zeroed part of a written second that becomes a `dictation` span once its dictation settles.
    struct Pending: Sendable {
        let key: UUID
        let entry: Entry
        /// Its first zeroed sample in the second.
        let lower: Int
    }

    struct State {
        var writers: [Int: Writer] = [:]
        var nextWriter = 0
        var running: Running?
        /// Written seconds within the window, oldest first.
        var entries: [Entry] = []
        var newestEnd: UInt64?
        /// The host time past the newest second dropped from `entries`.
        var forgottenEnd: UInt64?
        var pending: [Pending] = []
        /// Own-sound signals any recorder or the owner saw, sorted by instant, at most
        /// `AlwaysOnRecorder.ownSoundSignalLimit`.
        var ownSounds: [OwnSoundSignal] = []
    }

    /// An own-sound start or stop at its instant. A stop a recorder took carries its padded end; one taken here
    /// (forwarded from a stopped recorder, or given to the owner) has none, and the recorder that derives its runs
    /// pads it (D6.10).
    struct OwnSoundSignal: Sendable {
        let instant: UInt64
        let playing: Bool
        let end: UInt64?
    }

    /// Adds an own-sound signal and returns the kept ones in instant order, a start before a stop at one instant.
    func ownSounds(adding signal: OwnSoundSignal?) -> [OwnSoundSignal] {
        state.withLock { state in
            if let signal { Self.insert(signal, into: &state) }
            return state.ownSounds
        }
    }

    private static func insert(_ signal: OwnSoundSignal, into state: inout State) {
        let index =
            state.ownSounds.firstIndex { signal.playing ? $0.instant >= signal.instant : $0.instant > signal.instant }
            ?? state.ownSounds.count
        state.ownSounds.insert(signal, at: index)
        if state.ownSounds.count > AlwaysOnRecorder.ownSoundSignalLimit { state.ownSounds.removeFirst() }
    }

    /// How far back, in seconds of host time behind the newest written second, a late signal still zeroes.
    static let rewriteWindow = 300.0

    let clock: AlwaysOnClock
    private let state = Mutex(State())
    private let signals: AsyncStream<Signal>.Continuation

    public init(timebase: MachTimebase = .live) {
        clock = AlwaysOnClock(timebase: timebase)
        let (stream, continuation) = AsyncStream.makeStream(of: Signal.self)
        signals = continuation
        Task { [weak self] in
            for await signal in stream {
                switch signal {
                case .dictation(let signal, let hostTime):
                    await self?.deliver(.dictation(signal), at: hostTime)
                case .ownSound(let playing, let hostTime):
                    await self?.deliver(.ownSound(playing: playing), at: hostTime)
                case .barrier(let continuation):
                    continuation.resume()
                }
            }
        }
    }

    deinit {
        signals.finish()
        for writer in state.withLock({ Array($0.writers.values) }) { writer.ops.finish() }
    }

    // MARK: The owner

    /// A dictation signal that reached the owner, or a recorder after it stopped. While a recorder runs it goes to
    /// that recorder, in order with the other signals given here. With none running, a key-down zeroes what was
    /// written at or after its instant (`min` of the key-down's own instant and `hostTime`, as a recorder does), and
    /// its settle makes that a `dictation` span up to `hostTime`; a key-down that zeroes or would have zeroed
    /// something is logged with codes only.
    public func dictation(_ signal: DictationSignal, at hostTime: UInt64) {
        signals.yield(.dictation(signal, at: hostTime))
    }

    /// Halo's own sound, given here as `dictation(_:at:)` is: with no recorder running, a sound that started zeroes
    /// what was written at or after `hostTime`.
    public func ownSound(playing: Bool, at hostTime: UInt64) {
        signals.yield(.ownSound(playing: playing, at: hostTime))
    }

    /// Waits, at most `timeout`, until every signal given so far was handled and every zero and span they asked of a
    /// stopped recorder's sink returned; for quit, after the owner stopped the recorder. Returns false when the time
    /// ran out first: a zero still queued then is lost if the app exits before the store wrote its pending-zero
    /// marker (task 2.2), and recovery keeps that audio; the owner logs `alwaysOn drain timedOut=1` (D6.8, Quit).
    public func drain(timeout: Duration) async -> Bool {
        let once = ResumeOnce()
        return await withCheckedContinuation { continuation in
            once.set(continuation)
            let timer = Task {
                try? await Task.sleep(for: timeout)
                once.resume(false)
            }
            Task {
                await self.idle()
                timer.cancel()
                once.resume(true)
            }
        }
    }

    /// Resumes a continuation once, from whichever side comes first.
    private final class ResumeOnce: Sendable {
        private let continuation = Mutex<CheckedContinuation<Bool, Never>?>(nil)

        func set(_ value: CheckedContinuation<Bool, Never>) { continuation.withLock { $0 = value } }

        func resume(_ value: Bool) { continuation.withLock { $0.take() }?.resume(returning: value) }
    }

    /// Returns once every signal given so far was handled and every zero queued for a stopped recorder reached its
    /// sink. A queue whose recorder still runs is not waited for.
    func idle() async {
        await withCheckedContinuation { continuation in
            if case .terminated = signals.yield(.barrier(continuation)) { continuation.resume() }
        }
        for queue in state.withLock({ $0.writers.values.filter { !$0.live }.map(\.ops) }) {
            await withCheckedContinuation { continuation in
                if case .terminated = queue.yield(.barrier(continuation)) { continuation.resume() }
            }
        }
    }

    /// Written seconds remembered, for tests.
    var rememberedSeconds: Int { state.withLock { $0.entries.count } }

    private enum Given: Sendable {
        case dictation(DictationSignal)
        case ownSound(playing: Bool)
    }

    private func deliver(_ given: Given, at hostTime: UInt64) async {
        switch given {
        case .dictation(let signal): await deliverDictation(signal, at: hostTime)
        case .ownSound(let playing): await deliverOwnSound(playing: playing, at: hostTime)
        }
    }

    /// Gives a dictation signal to the running recorder, or handles it here when none runs. A recorder that finished
    /// while the signal was on its way says so, and the next one, if any, is tried.
    private func deliverDictation(_ signal: DictationSignal, at hostTime: UInt64) async {
        var tried: Int?
        while let running = state.withLock({ $0.running }), running.writer != tried, let recorder = running.recorder {
            tried = running.writer
            if await recorder.accept(signal, at: hostTime) { return }
        }
        switch signal {
        case .keyDown(let id, let uptimeNanoseconds):
            let start = min(clock.ticks(uptimeNanoseconds: uptimeNanoseconds), hostTime)
            let result = late(from: start, to: nil, cause: .dictation, key: id, caller: nil)
            if result.late {
                HaloLog.app.notice(
                    "alwaysOn keyDown after stop ms=\(self.clock.milliseconds(from: start, to: hostTime), privacy: .public) written=\(result.written ? 1 : 0, privacy: .public) beyond=\(result.beyond ? 1 : 0, privacy: .public)"
                )
            }
        case .settled(let id, _, _, _, _):
            _ = settled(key: id, at: hostTime, caller: nil)
        }
    }

    /// Adds an own-sound signal to the kept ones, a stop too, and has the running recorder derive its mutes again;
    /// one that registers later seeds from them. With none running, or one that finished, a start zeroes the stopped
    /// recorders' written seconds from its instant to the first kept stop at or after it, plus that stop's padded end
    /// or the most a recorder pads (1.1 s), or to the end of what was written when no such stop is kept (D6.10).
    private func deliverOwnSound(playing: Bool, at hostTime: UInt64) async {
        let (running, end) = state.withLock { state -> (AlwaysOnRecorder?, UInt64?) in
            Self.insert(OwnSoundSignal(instant: hostTime, playing: playing, end: nil), into: &state)
            // A start's run ends at the first kept stop at or after it, padded by the most a recorder pads (1.1 s).
            let stop = playing ? state.ownSounds.first { !$0.playing && $0.instant >= hostTime } : nil
            let pad = clock.ticks(seconds: AlwaysOnRecorder.ownSoundPaddingLimit)
            return (state.running?.recorder, stop.map { $0.end ?? $0.instant &+ pad })
        }
        // The running recorder's own late zero covers the stopped recorders' seconds too.
        if let running, await running.refreshOwnSounds() { return }
        guard playing else { return }
        let result = late(from: hostTime, to: end, cause: .ownSound, key: nil, caller: nil)
        if result.late {
            HaloLog.app.notice(
                "alwaysOn ownSound after stop written=\(result.written ? 1 : 0, privacy: .public) beyond=\(result.beyond ? 1 : 0, privacy: .public)"
            )
        }
    }

    // MARK: Recorders

    /// A running recorder's sink, whose writes end with `drained`; returns its writer number. Signals given here
    /// go to `recorder` until it is retired.
    func register(recorder: AlwaysOnRecorder, sink: any AlwaysOnSink, drained: Task<Void, Never>) -> Int {
        let (stream, continuation) = AsyncStream.makeStream(of: Op.self)
        Task {
            await drained.value
            for await op in stream {
                switch op {
                case .zero(let number, let start, let end):
                    do {
                        try await sink.zero(conversation: number, from: start, to: end)
                    } catch {
                        HaloLog.app.error("alwaysOn rewrite failed op=zero")
                    }
                case .dictation(let number, let start, let end):
                    do {
                        try await sink.dictation(conversation: number, from: start, to: end)
                    } catch {
                        HaloLog.app.error("alwaysOn rewrite failed op=dictation")
                    }
                case .barrier(let continuation):
                    continuation.resume()
                }
            }
        }
        return state.withLock { state in
            let number = state.nextWriter
            state.nextWriter += 1
            state.writers[number] = Writer(ops: continuation, live: true)
            state.running = Running(writer: number, recorder: recorder)
            return number
        }
    }

    /// Writer `writer`'s recorder finished: signals no longer go to it, and its queue goes once nothing it wrote is
    /// remembered.
    func retire(writer: Int) {
        state.withLock { state in
            state.writers[writer]?.live = false
            if state.running?.writer == writer { state.running = nil }
            if !state.entries.contains(where: { $0.writer == writer }) {
                state.writers.removeValue(forKey: writer)?.ops.finish()
            }
        }
    }

    /// Writer `writer` wrote a second at `offset` of its conversation `conversation`. Seconds whose end is more than
    /// the window behind the newest written second are forgotten.
    func remember(writer: Int, conversation: Int, offset: Int, marks: [AlwaysOnClock.Mark]) {
        let end = clock.end(of: marks, count: Self.sampleRate)
        let window = clock.ticks(seconds: Self.rewriteWindow)
        state.withLock { state in
            state.entries.append(
                Entry(writer: writer, conversation: conversation, offset: offset, marks: marks, end: end))
            let newest = max(state.newestEnd ?? end, end)
            state.newestEnd = newest
            var forgot = false
            while let oldest = state.entries.first, oldest.end &+ window < newest {
                state.forgottenEnd = max(state.forgottenEnd ?? oldest.end, oldest.end)
                state.entries.removeFirst()
                forgot = true
            }
            guard forgot else { return }
            state.pending.removeAll { $0.entry.end &+ window < newest }
            let kept = Set(state.entries.map(\.writer))
            for (number, gone) in state.writers where !gone.live && !kept.contains(number) {
                state.writers.removeValue(forKey: number)
                gone.ops.finish()
            }
        }
    }

    /// A mute from `start` (to `end` when known) that came after seconds it covers were written: zeroes them. The
    /// ranges in `caller`'s own conversations are returned for it to send; the rest are sent here after their
    /// recorder's last write. A dictation's zeroed ranges become spans now when `end` is known, else when
    /// `settled(key:at:caller:)` comes. `late`: written audio reached past `start`; `written`: something was zeroed;
    /// `beyond`: forgotten audio did.
    func late(from start: UInt64, to end: UInt64?, cause: Cause, key: UUID?, caller: Int?) -> (
        rewrites: [Rewrite], late: Bool, written: Bool, beyond: Bool
    ) {
        state.withLock { state in
            var zeros: [(writer: Int, conversation: Int, range: Range<Int>)] = []
            for entry in state.entries where start < entry.end {
                let lower = clock.first(atOrAfter: start, in: entry.marks, count: Self.sampleRate)
                let upper =
                    end.map { clock.pastLast(before: $0, in: entry.marks, count: Self.sampleRate) }
                    ?? Self.sampleRate
                guard lower < upper else { continue }
                Self.add(&zeros, entry, lower..<upper)
                if cause == .dictation, end == nil, let key {
                    state.pending.append(Pending(key: key, entry: entry, lower: lower))
                }
            }
            var mine: [Rewrite] = []
            for zero in zeros {
                route(
                    zero,
                    as: .zero(conversation: zero.conversation, from: zero.range.lowerBound, to: zero.range.upperBound),
                    caller: caller, state: state, into: &mine)
                guard cause == .dictation, end != nil else { continue }
                route(
                    zero,
                    as: .dictation(
                        conversation: zero.conversation, from: zero.range.lowerBound, to: zero.range.upperBound),
                    caller: caller, state: state, into: &mine)
            }
            let late = state.newestEnd.map { start < $0 } ?? false
            let beyond = state.forgottenEnd.map { start < $0 } ?? false
            return (mine, late, !zeros.isEmpty, beyond)
        }
    }

    /// The dictation whose late key-down was `key` settled at `hostTime`: its zeroed ranges become `dictation` spans
    /// up to that instant. Returns the spans in `caller`'s own conversations.
    func settled(key: UUID, at hostTime: UInt64, caller: Int?) -> [Rewrite] {
        state.withLock { state in
            var spans: [(writer: Int, conversation: Int, range: Range<Int>)] = []
            for pending in state.pending where pending.key == key {
                let upper = clock.pastLast(before: hostTime, in: pending.entry.marks, count: Self.sampleRate)
                guard pending.lower < upper else { continue }
                Self.add(&spans, pending.entry, pending.lower..<upper)
            }
            state.pending.removeAll { $0.key == key }
            var mine: [Rewrite] = []
            for span in spans {
                route(
                    span,
                    as: .dictation(
                        conversation: span.conversation, from: span.range.lowerBound, to: span.range.upperBound),
                    caller: caller, state: state, into: &mine)
            }
            return mine
        }
    }

    private static let sampleRate = AlwaysOnClock.sampleRate

    /// Adds `range` of `entry`'s second to `ranges`, joined with the last one when it is the same conversation and
    /// touches it.
    private static func add(
        _ ranges: inout [(writer: Int, conversation: Int, range: Range<Int>)], _ entry: Entry, _ range: Range<Int>
    ) {
        let lower = entry.offset + range.lowerBound
        let upper = entry.offset + range.upperBound
        if let last = ranges.last, last.writer == entry.writer, last.conversation == entry.conversation,
            last.range.upperBound >= lower
        {
            ranges[ranges.count - 1].range = last.range.lowerBound..<max(last.range.upperBound, upper)
        } else {
            ranges.append((entry.writer, entry.conversation, lower..<upper))
        }
    }

    /// The caller's own rewrite goes back to it; another writer's is queued on that writer's queue, after its last
    /// write.
    private func route(
        _ target: (writer: Int, conversation: Int, range: Range<Int>), as rewrite: Rewrite, caller: Int?,
        state: State, into mine: inout [Rewrite]
    ) {
        if target.writer == caller {
            mine.append(rewrite)
            return
        }
        guard let writer = state.writers[target.writer] else { return }
        switch rewrite {
        case .zero(let number, let start, let end):
            writer.ops.yield(.zero(conversation: number, from: start, to: end))
        case .dictation(let number, let start, let end):
            writer.ops.yield(.dictation(conversation: number, from: start, to: end))
        }
    }
}
