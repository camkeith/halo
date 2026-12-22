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
            next: { _ in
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
            next: { _ in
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
            queue: queue, limit: .milliseconds(20), next: { _ in .terminateNow }, reply: { replies.append($0) })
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
            next: { _ in
                asked += 1
                return .terminateLater
            }, reply: { replies.append($0) })
        queue.leave()
        #expect(await eventually { asked == 1 })
        for _ in 0..<20 { await Task.yield() }
        #expect(replies.isEmpty)
    }

    /// A job refused during the wait waits for the quit's answer, not for the queue to open again for the quit
    /// questions: a quit that goes on after a later answer (unsaved notes, Ask) leaves it waiting, so its notice,
    /// panel or toast never shows while Halo saves or asks (notes audit 1, B1).
    @Test func aRefusedJobStaysQuietWhenTheQuitGoesOnLater() async {
        let queue = InsertionQueue()
        let quit = QuitProbe(queue: queue) { _ in .terminateLater }
        var settled = false
        _ = refusedJob(queue) { settled = true }
        #expect(await eventually { quit.asked })
        #expect(!queue.refusesInsertions, "the queue opens again for the quit questions")
        for _ in 0..<50 { await Task.yield() }
        #expect(!settled && queue.waitingForQuit == 1, "settled before the quit's answer")
        quit.answer?(true)
        for _ in 0..<50 { await Task.yield() }
        #expect(!settled && queue.waitingForQuit == 1, "settled although the quit goes on")
        #expect(quit.replies == [true])
        queue.quitCancelled()  // only to end the job; Halo ends here
    }

    /// A later cancel lets the refused job settle, before AppKit hears the answer.
    @Test func aLaterCancelLetsTheRefusedJobSettle() async {
        let queue = InsertionQueue()
        let quit = QuitProbe(queue: queue) { _ in .terminateLater }
        var settled = false
        var settledBeforeReply: Bool?
        quit.onReply = { settledBeforeReply = queue.waitingForQuit == 0 }
        let job = refusedJob(queue) { settled = true }
        #expect(await eventually { quit.asked })
        quit.answer?(false)
        await job.value
        #expect(settled)
        #expect(settledBeforeReply == true)
        #expect(quit.replies == [false])
    }

    /// The quit questions cancel at once: the refused job settles, and the Task replies for them.
    @Test func anImmediateCancelLetsTheRefusedJobSettle() async {
        let queue = InsertionQueue()
        let quit = QuitProbe(queue: queue) { _ in .terminateCancel }
        let job = refusedJob(queue) {}
        await job.value
        #expect(quit.replies == [false])
        #expect(queue.waitingForQuit == 0)
    }

    /// A quit that goes on at once leaves the refused job waiting; `applicationWillTerminate` follows.
    @Test func anImmediateQuitLeavesTheRefusedJobWaiting() async {
        let queue = InsertionQueue()
        let quit = QuitProbe(queue: queue) { _ in .terminateNow }
        var settled = false
        _ = refusedJob(queue) { settled = true }
        #expect(await eventually { quit.replies == [true] })
        for _ in 0..<50 { await Task.yield() }
        #expect(!settled && queue.waitingForQuit == 1)
        queue.quitCancelled()  // only to end the job; Halo ends here
    }

    /// Ask's Wait and its save-failed Cancel both answer through the quit's answer, so the refused job settles;
    /// Ask's Quit leaves it waiting (notes audit 1).
    @Test(arguments: [AskPath.wait, .saveFailedCancel, .quit])
    func askAnswersThroughTheQuitAnswer(path: AskPath) async {
        let queue = InsertionQueue()
        let work = StubAskWork(writing: path != .saveFailedCancel, saves: path != .saveFailedCancel)
        let ask = AskQuit(
            runner: work,
            present: { _ in path == .quit ? .alertSecondButtonReturn : .alertFirstButtonReturn },
            systemIsQuitting: { false })
        let quit = QuitProbe(queue: queue) { QuitAfterInsertions.questions(ask: ask, notes: nil, answer: $0) }
        var settled = false
        _ = refusedJob(queue) { settled = true }
        #expect(await eventually { !quit.replies.isEmpty })
        if path == .quit {
            #expect(quit.replies == [true])
            for _ in 0..<50 { await Task.yield() }
            #expect(!settled && queue.waitingForQuit == 1)
            queue.quitCancelled()  // only to end the job; Halo ends here
        } else {
            #expect(quit.replies == [false])
            #expect(await eventually { settled })
        }
    }

    /// A calendar delete inside its Undo wait is written before the quit is answered (add-calendar-editing D9), and
    /// only once Ask has let the quit go on.
    @Test(arguments: [AskPath.wait, .quit])
    func aWaitingCalendarDeleteIsWrittenOnlyWhenTheQuitGoesOn(path: AskPath) async throws {
        let calendar = CalendarWriterFixture([
            FakeCalendar.event(FakeCalendar.fields("a", start: FakeCalendar.date(8, 9)))
        ])
        await calendar.writer.delete(try await calendar.first())
        let termination = CalendarTermination(writer: calendar.writer)
        let queue = InsertionQueue()
        let ask = AskQuit(
            runner: StubAskWork(writing: true, saves: true),
            present: { _ in path == .quit ? .alertSecondButtonReturn : .alertFirstButtonReturn },
            systemIsQuitting: { false })
        let quit = QuitProbe(queue: queue) {
            QuitAfterInsertions.questions(ask: ask, calendar: termination, notes: nil, answer: $0)
        }
        var titlesAtReply: [String]?
        quit.onReply = { titlesAtReply = calendar.titles }
        _ = refusedJob(queue) {}
        #expect(await eventually { !quit.replies.isEmpty })
        #expect(quit.replies == [path == .quit])
        #expect(titlesAtReply == (path == .quit ? [] : ["Event"]))
        #expect(calendar.writer.hasWaitingDeletes == (path == .wait))
        queue.quitCancelled()  // only to end the job; Halo ends here
        calendar.gate.fire()
    }

    enum AskPath { case wait, saveFailedCancel, quit }
}

/// Halo's quit as `AppDelegate` wires it, over a busy queue: the quit questions are `next`, and the answer it gets is
/// kept so a test can quit or cancel later.
@MainActor final class QuitProbe {
    private(set) var answer: QuitAnswer?
    private(set) var replies: [Bool] = []
    var asked: Bool { answer != nil }
    var onReply: () -> Void = {}

    /// Holds `queue` while the quit starts, as a dictation being written does; `refusedJob` lets it go. With
    /// `holding` false the queue is already held by the job under test.
    init(
        queue: InsertionQueue, holding: Bool = true,
        next: @escaping @MainActor (QuitAnswer) -> NSApplication.TerminateReply
    ) {
        if holding { #expect(queue.tryEnter(.dictation)) } else { #expect(queue.isBusy) }
        let reply = QuitAfterInsertions.reply(
            queue: queue,
            next: { [weak self] answer in
                self?.answer = answer
                return next(answer)
            },
            reply: { [weak self] in
                self?.onReply()
                self?.replies.append($0)
            })
        #expect(reply == .terminateLater)
        #expect(queue.refusesInsertions)
    }
}

/// A job whose turn comes during the quit's wait, as a dictation, Paste Last, Replace or Undo does: refused, it lets
/// the queue go and waits for the quit's answer. It frees the job `QuitProbe` holds once it is queued.
@MainActor func refusedJob(_ queue: InsertionQueue, settled: @escaping @MainActor () -> Void) -> Task<Void, Never> {
    let job = Task { @MainActor in
        await queue.enter(.dictation)
        let refused = queue.refusesInsertions
        queue.leave()
        if refused { await queue.waitForQuitCancel() }
        settled()
    }
    Task { @MainActor in
        while queue.queued == 0 { await Task.yield() }
        queue.leave()
    }
    return job
}

private actor StubAskWork: AskQuitWork {
    let writing: Bool
    let saves: Bool

    init(writing: Bool, saves: Bool) {
        self.writing = writing
        self.saves = saves
    }

    nonisolated func hasWorkBeforeQuit() -> Bool { true }
    func isWriting() -> Bool { writing }
    func drainForQuit() -> Bool { saves }
}
