import AppKit
import HaloPlatform
import Testing

@testable import Halo

/// Halo's quit waits for an insertion's clipboard restore (add-voice-commands slice 2, round 3 blocker 1).
@MainActor
struct QuitAfterInsertionsTests {
    @Test func aFreeQueueAnswersAtOnce() {
        var asked = 0
        let queue = InsertionQueue()
        let reply = QuitAfterInsertions.reply(
            queue: queue,
            next: {
                asked += 1
                return .terminateNow
            }, reply: { _ in Issue.record("replied") })
        #expect(reply == .terminateNow)
        #expect(!queue.refusesInsertions)
        #expect(asked == 1)
    }

    /// A busy queue defers the quit; the quit questions run once the job leaves, and their answer is the reply.
    @Test func aBusyQueueDefersTheQuitUntilItDrains() async {
        let queue = InsertionQueue()
        #expect(queue.tryEnter(.undo))
        var asked = 0
        var replies: [Bool] = []
        let reply = QuitAfterInsertions.reply(
            queue: queue,
            next: {
                asked += 1
                return .terminateCancel
            }, reply: { replies.append($0) })
        #expect(reply == .terminateLater)
        for _ in 0..<20 { await Task.yield() }
        #expect(asked == 0, "asked to quit while the restore was pending")
        // Nothing new starts writing during the wait; the queue opens again before the quit questions, which may
        // cancel the quit (round 4).
        #expect(queue.refusesInsertions)
        queue.leave()
        #expect(await eventually { replies == [false] })
        #expect(asked == 1)
        #expect(!queue.refusesInsertions)
    }

    /// A job that never leaves: the quit goes on at the cap.
    @Test func theQuitGoesOnAtTheCap() async {
        let queue = InsertionQueue()
        #expect(queue.tryEnter(.replace))
        var replies: [Bool] = []
        let reply = QuitAfterInsertions.reply(
            queue: queue, limit: .milliseconds(20), next: { .terminateNow }, reply: { replies.append($0) })
        #expect(reply == .terminateLater)
        #expect(await eventually { replies == [true] })
        queue.leave()
    }

    /// The quit questions answer later themselves (unsaved notes): no second reply.
    @Test func aLaterAnswerIsNotRepliedTwice() async {
        let queue = InsertionQueue()
        #expect(queue.tryEnter(.dictation))
        var asked = 0
        var replies: [Bool] = []
        _ = QuitAfterInsertions.reply(
            queue: queue,
            next: {
                asked += 1
                return .terminateLater
            }, reply: { replies.append($0) })
        queue.leave()
        #expect(await eventually { asked == 1 })
        for _ in 0..<20 { await Task.yield() }
        #expect(replies.isEmpty)
    }
}
