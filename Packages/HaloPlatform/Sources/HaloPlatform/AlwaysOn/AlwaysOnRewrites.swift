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
            let candidate = min(max(mark.offset + samples(from: mark.host, to: instant), mark.offset), next)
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
/// with no recorder. A running recorder sends the zeroing of its own seconds itself, in order with its writes; the
/// seconds of a stopped recorder are zeroed here, in order, after that recorder's last write. A late key-down's
/// zeroed range becomes a `dictation` span only up to the instant its dictation settled.
public final class AlwaysOnRewrites: Sendable {
    enum Cause: Sendable { case dictation, ownSound }

    /// What a running recorder sends its own sink.
    enum Rewrite: Sendable, Equatable {
        case zero(conversation: Int, from: Int, to: Int)
        case dictation(conversation: Int, from: Int, to: Int)
    }

    struct Writer: Sendable {
        let sink: any AlwaysOnSink
        /// Ends after the recorder's last write.
        let drained: Task<Void, Never>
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

    private enum Op: Sendable {
        case zero(Writer, conversation: Int, from: Int, to: Int)
        case dictation(Writer, conversation: Int, from: Int, to: Int)
        case barrier(CheckedContinuation<Void, Never>)
    }

    struct State {
        var writers: [Int: Writer] = [:]
        var nextWriter = 0
        /// Written seconds within the window, oldest first.
        var entries: [Entry] = []
        var newestEnd: UInt64?
        /// The host time past the newest second dropped from `entries`.
        var forgottenEnd: UInt64?
        var pending: [Pending] = []
    }

    /// How far back, in seconds of host time behind the newest written second, a late signal still zeroes.
    static let rewriteWindow = 300.0

    let clock: AlwaysOnClock
    private let state = Mutex(State())
    private let ops: AsyncStream<Op>.Continuation

    public init(timebase: MachTimebase = .live) {
        clock = AlwaysOnClock(timebase: timebase)
        let (stream, continuation) = AsyncStream.makeStream(of: Op.self)
        ops = continuation
        Task {
            for await op in stream {
                switch op {
                case .zero(let writer, let number, let start, let end):
                    await writer.drained.value
                    do {
                        try await writer.sink.zero(conversation: number, from: start, to: end)
                    } catch {
                        HaloLog.app.error("alwaysOn rewrite failed op=zero")
                    }
                case .dictation(let writer, let number, let start, let end):
                    await writer.drained.value
                    do {
                        try await writer.sink.dictation(conversation: number, from: start, to: end)
                    } catch {
                        HaloLog.app.error("alwaysOn rewrite failed op=dictation")
                    }
                case .barrier(let continuation):
                    continuation.resume()
                }
            }
        }
    }

    deinit { ops.finish() }

    // MARK: The owner

    /// A dictation signal that reached the owner with no recorder running, or a recorder after it stopped: a
    /// key-down zeroes what was written at or after its instant (`min` of the key-down's own instant and
    /// `hostTime`, as a recorder does), and its settle makes that a `dictation` span up to `hostTime`. A key-down
    /// that zeroes or would have zeroed something is logged with codes only.
    public func dictation(_ signal: DictationSignal, at hostTime: UInt64) {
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

    /// Halo's own sound that started with no recorder running: what was written at or after `hostTime` is zeroed.
    public func ownSound(playing: Bool, at hostTime: UInt64) {
        guard playing else { return }
        let result = late(from: hostTime, to: nil, cause: .ownSound, key: nil, caller: nil)
        if result.late {
            HaloLog.app.notice(
                "alwaysOn ownSound after stop written=\(result.written ? 1 : 0, privacy: .public) beyond=\(result.beyond ? 1 : 0, privacy: .public)"
            )
        }
    }

    /// Returns once every zero asked for so far reached its sink. Tests only.
    func idle() async {
        await withCheckedContinuation { ops.yield(.barrier($0)) }
    }

    /// Written seconds remembered, for tests.
    var rememberedSeconds: Int { state.withLock { $0.entries.count } }

    // MARK: Recorders

    /// A recorder's sink, whose writes end with `drained`; returns its writer number.
    func register(sink: any AlwaysOnSink, drained: Task<Void, Never>) -> Int {
        state.withLock { state in
            let number = state.nextWriter
            state.nextWriter += 1
            state.writers[number] = Writer(sink: sink, drained: drained)
            return number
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
            state.writers = state.writers.filter { $0.key == writer || kept.contains($0.key) }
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

    /// The caller's own rewrite goes back to it; another writer's is queued after that writer's last write.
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
            ops.yield(.zero(writer, conversation: number, from: start, to: end))
        case .dictation(let number, let start, let end):
            ops.yield(.dictation(writer, conversation: number, from: start, to: end))
        }
    }
}
