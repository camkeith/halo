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
    /// when it answers at once; `next()`'s own answer when the queue is free.
    static func reply(
        queue: InsertionQueue?, limit: Duration = limit, next: @escaping @MainActor () -> NSApplication.TerminateReply,
        reply: @escaping @MainActor (Bool) -> Void
    ) -> NSApplication.TerminateReply {
        guard let queue, queue.isBusy else { return next() }
        // Nothing new starts writing while the quit waits; the quit questions may still cancel it, so the queue opens
        // again before they are asked.
        queue.refusesInsertions = true
        Task { @MainActor in
            _ = await queue.waitUntilFree(limit: limit)
            queue.refusesInsertions = false
            switch next() {
            case .terminateNow: reply(true)
            case .terminateCancel: reply(false)
            case .terminateLater: break
            @unknown default: reply(true)
            }
        }
        return .terminateLater
    }
}
