import AppKit
import HaloPlatform

/// Halo quitting while an insertion holds the queue (add-voice-commands slice 2, round 3 blocker 1): AppKit hands out
/// Halo's promised clipboard text as Halo exits, so a quit inside a paste's restore window would leave Undo's original
/// or a dictation's words on the clipboard. The quit waits for the queue to drain (every wait in an insertion is
/// bounded, about 1.3 s in all) and at most `limit`; `applicationWillTerminate` then settles a restore still pending.
@MainActor
enum QuitAfterInsertions {
    /// The hard cap on the wait, above the longest insertion's bounded waits.
    static let limit: Duration = .seconds(3)

    /// `.terminateLater` while `queue` is busy, then `next()` once it drained or the cap passed, replying for `next`
    /// when it answers at once; `next()`'s own answer when the queue is free. Every answer to the quit passes through
    /// here: `next` replies later through the `QuitAnswer` it is given, never to AppKit directly, so a cancelled quit,
    /// at once or later, lets the jobs refused during the wait settle (`InsertionQueue.quitCancelled()`), and a quit
    /// that goes on leaves them waiting until Halo ends (notes audit 1, B1).
    ///
    /// `last` stops Always-on, for at most 2 s, once nothing can cancel the quit any more: asked before the questions, it
    /// would never record again in a run that goes on (add-always-on D6.8, Quit). It answers at once, or calls the
    /// closure it is given when it is done.
    static func reply(
        queue: InsertionQueue?, limit: Duration = limit,
        next: @escaping @MainActor (QuitAnswer) -> NSApplication.TerminateReply,
        last: @escaping @MainActor (@escaping @MainActor () -> Void) -> NSApplication.TerminateReply = { _ in
            .terminateNow
        },
        reply: @escaping @MainActor (Bool) -> Void
    ) -> NSApplication.TerminateReply {
        let now = drainThenAsk(queue: queue, limit: limit, next: next) { quit in
            guard quit else { return reply(false) }
            if last({ reply(true) }) == .terminateNow { reply(true) }
        }
        return now == .terminateNow ? last { reply(true) } : now
    }

    private static func drainThenAsk(
        queue: InsertionQueue?, limit: Duration,
        next: @escaping @MainActor (QuitAnswer) -> NSApplication.TerminateReply,
        reply: @escaping @MainActor (Bool) -> Void
    ) -> NSApplication.TerminateReply {
        let answer = QuitAnswer(queue: queue, reply: reply)
        guard let queue, queue.isBusy else { return ask(next, answer) }
        // Nothing new starts writing while the quit waits; the quit questions may still cancel it, so the queue opens
        // again before they are asked.
        queue.refusesInsertions = true
        Task { @MainActor in
            _ = await queue.waitUntilFree(limit: limit)
            queue.refusesInsertions = false
            switch ask(next, answer) {
            case .terminateNow: reply(true)
            case .terminateCancel: reply(false)
            case .terminateLater: break
            @unknown default: reply(true)
            }
        }
        return .terminateLater
    }

    /// `next`'s answer; a cancel at once lets the refused jobs settle as a later one does.
    private static func ask(
        _ next: @MainActor (QuitAnswer) -> NSApplication.TerminateReply, _ answer: QuitAnswer
    ) -> NSApplication.TerminateReply {
        let now = next(answer)
        if now == .terminateCancel { answer.cancelled() }
        return now
    }

    /// The quit questions: Ask's running reply first (add-ask D57), then note writes (add-notes-editor D7). Each
    /// answers later through `answer`, every cancel included (Ask's Wait, Ask's save-failed Cancel and the notes
    /// failure's Cancel).
    static func questions(ask: AskQuit?, notes: NoteTermination?, answer: QuitAnswer) -> NSApplication.TerminateReply {
        if let ask {
            let reply = ask.request { quit in
                guard quit, let notes else { return answer(quit) }
                _ = notes.request { answer($0) }
            }
            if reply != .terminateNow { return reply }
        }
        guard let notes else { return .terminateNow }
        return notes.request { answer($0) }
    }
}

/// A later answer to Halo's quit. Cancelling lets the jobs the quit refused settle before AppKit hears it.
@MainActor final class QuitAnswer {
    private let queue: InsertionQueue?
    private let reply: @MainActor (Bool) -> Void

    init(queue: InsertionQueue?, reply: @escaping @MainActor (Bool) -> Void) {
        self.queue = queue
        self.reply = reply
    }

    func callAsFunction(_ quit: Bool) {
        if !quit { cancelled() }
        reply(quit)
    }

    /// The quit was cancelled: the jobs it refused settle.
    func cancelled() { queue?.quitCancelled() }
}
