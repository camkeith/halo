import AppKit
import Foundation
import HaloCore
import Testing

@testable import HaloPlatform

/// add-voice-commands round 2: every write into another app is one job on the inserter's `InsertionQueue`. A dictation
/// with nothing ahead takes it at once; one behind a voice command's write or Paste Last waits its turn, then reads its
/// target again (D7).
@MainActor
struct DictationInsertionQueueTests {
    private let history = DictationControllerTests.HistoryTexts()
    private let rig: DictationRig
    private var controller: DictationController { rig.controller }
    private var queue: InsertionQueue { rig.inserter.queue }
    private let composer = DictationControllerInProcessTests.FakeComposer()

    init() {
        rig = DictationRig(history: history.sink)
    }

    private func dictate() async {
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(await eventually { rig.clock.sleepers == 3 })
        rig.advance(.milliseconds(300))
        rig.fnUp()
    }

    /// Holds the queue as a voice command's write does, until the test lets go.
    private func holdTheQueue() {
        #expect(queue.tryEnter(.dictation))
    }

    @Test func withNothingAheadTheQueueIsTakenAtOnceAndNothingWaits() async {
        controller.startListening()
        await dictate()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        #expect(rig.world.snapshot.value.value == "Hi hello there")
        #expect(queue.waits == 0)
        #expect(await eventually { !queue.isBusy })
    }

    @Test func aDictationFinishedDuringACommandWriteInsertsAfterIt() async {
        controller.startListening()
        holdTheQueue()
        await dictate()
        #expect(await eventually { queue.queued == 1 })
        if case .finalizing = controller.state {} else { Issue.record("not finalizing: \(controller.state)") }
        #expect(rig.world.snapshot.value.value == "Hi ")
        // The command's text lands, then it lets go.
        rig.world.update { $0.value = TextState(value: "Hi Sure, Friday works.", caret: 22) }
        queue.leave()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        #expect(rig.world.snapshot.value.value == "Hi Sure, Friday works.hello there")
        #expect(queue.waits == 1)
        #expect(await eventually { !queue.isBusy })
    }

    /// Halo's quit waits for the queue: the push-to-talk dictation whose turn comes then is refused. It reads its
    /// target again (the password rule below) but is not cleaned again for the app now in front, and writes nothing
    /// (rounds 5 and 6).
    @Test func aDictationRefusedDuringAQuitIsNotCleanedAgain() async {
        rig.speech.setDefaultText("um hello there")
        controller.startListening()
        holdTheQueue()
        await dictate()
        #expect(await eventually { queue.queued == 1 })
        let calls = rig.cleanup.calls
        rig.frontmost = DictationRig.mail
        rig.ax.setFocus(focus(.native, token: 8, window: 200), pid: DictationRig.mail.pid)
        queue.refusesInsertions = true
        queue.leave()
        #expect(await eventually { !queue.isBusy })
        queue.refusesInsertions = false
        queue.quitCancelled()
        #expect(await eventually { controller.lastOutcome != nil })
        #expect(rig.cleanup.calls == calls, "cleaned again while refused")
        #expect(rig.world.snapshot.value.value == "Hi ")
        #expect(rig.world.snapshot.events.isEmpty)
    }

    /// The same refusal keeps the password rule: a field that turned secure during the wait refuses the words, so
    /// history and Paste Last never get them (round 6, blocker).
    @Test func aDictationRefusedDuringAQuitStillRefusesAPasswordField() async {
        controller.startListening()
        holdTheQueue()
        await dictate()
        #expect(await eventually { queue.queued == 1 })
        rig.ax.setFocus(focus(.native, secure: true), pid: DictationRig.notes.pid)
        queue.refusesInsertions = true
        queue.leave()
        #expect(await rig.waitFor { $0 == .failed(.notInserted(.secureField, appName: "Notes")) })
        queue.refusesInsertions = false
        #expect(rig.world.snapshot.value.value == "Hi ")
        #expect(await eventually { history.discarded.count == 1 })
        #expect(history.texts.isEmpty)
        #expect(controller.lastTranscript == nil)
    }

    /// A refused dictation is not moved into Halo's own composer either, though in-process writes are not refused:
    /// the focus moved there during the wait, and the dictation writes nothing. Its words wait for Paste Last, and it
    /// settles, with its notice, only if the quit is cancelled: not when the queue opens again for the quit questions
    /// (round 7, audit; notes audit 1).
    @Test func aRefusedDictationIsNotMovedIntoTheComposer() async {
        composer.focused = false
        controller.inProcessTarget = composer.provider
        controller.startListening()
        holdTheQueue()
        await dictate()
        #expect(await eventually { queue.queued == 1 })
        composer.focused = true
        queue.refusesInsertions = true
        queue.leave()
        #expect(await eventually { !queue.isBusy })
        queue.refusesInsertions = false
        for _ in 0..<50 { await Task.yield() }
        #expect(controller.lastOutcome == nil, "settled before the quit's answer")
        #expect(queue.waitingForQuit == 1)
        queue.quitCancelled()
        #expect(await rig.waitFor { $0 == .failed(.notInserted(.quitting, appName: "Notes")) })
        #expect(composer.words.isEmpty, "written into the composer during the quit: \(composer.words)")
        #expect(controller.lastTranscript?.text == "hello there")
        #expect(rig.world.snapshot.value.value == "Hi ")
        #expect(rig.world.snapshot.events.isEmpty)
    }

    /// Control for the test above: without the quit the same move puts the words in the composer (add-ask D13).
    @Test func withoutTheQuitTheComposerTakesTheWordsAfterTheWait() async {
        composer.focused = false
        controller.inProcessTarget = composer.provider
        controller.startListening()
        holdTheQueue()
        await dictate()
        #expect(await eventually { queue.queued == 1 })
        composer.focused = true
        queue.leave()
        #expect(await eventually { composer.words == ["hello there"] })
    }

    /// Nor is it cleaned again for the composer (round 7, audit, mutant N1).
    @Test func aRefusedDictationIsNotCleanedAgainForTheComposer() async {
        rig.speech.setDefaultText("um hello there")
        rig.cleanup.answer(.text("Hello there."))
        composer.focused = false
        controller.inProcessTarget = composer.provider
        controller.startListening()
        holdTheQueue()
        await dictate()
        #expect(await eventually { queue.queued == 1 })
        let calls = rig.cleanup.calls
        composer.focused = true
        queue.refusesInsertions = true
        queue.leave()
        #expect(await eventually { !queue.isBusy })
        queue.refusesInsertions = false
        queue.quitCancelled()
        #expect(await eventually { controller.lastOutcome != nil })
        #expect(rig.cleanup.calls == calls, "cleaned again for the composer while refused")
        #expect(composer.words.isEmpty)
    }

    /// The refusal is read after the target read, where it is used: when the quit's 3 s cap lifts it during that
    /// read, the dictation is an ordinary one again. Hands-free, the focus rule holds the words for Paste Last
    /// (round 7, audit probe 7B).
    @Test func theCapLiftedDuringTheRereadKeepsTheHandsFreeFocusRule() async {
        controller.startListening()
        controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitForListening())
        #expect(await eventually { controller.target?.app == DictationRig.notes })
        holdTheQueue()
        controller.shortcutPressed(.toggleDictation)
        #expect(await eventually { queue.queued == 1 })
        rig.frontmost = DictationRig.mail
        let reads = rig.ax.targetReads
        rig.ax.hold()
        queue.refusesInsertions = true
        queue.leave()
        #expect(await eventually { rig.ax.targetReads > reads })
        queue.refusesInsertions = false
        rig.ax.release()
        #expect(await rig.waitFor { $0 == .failed(.notInserted(.focusChanged, appName: "Notes")) })
        #expect(rig.world.snapshot.value.value == "Hi ")
        #expect(controller.lastTranscript?.text == "hello there")
    }

    /// The same, push-to-talk: the words follow the focus and are cleaned again for the app now in front.
    @Test func theCapLiftedDuringTheRereadFollowsThePushToTalkFocus() async {
        rig.speech.setDefaultText("um hello there")
        controller.startListening()
        holdTheQueue()
        await dictate()
        #expect(await eventually { queue.queued == 1 })
        let calls = rig.cleanup.calls
        rig.frontmost = DictationRig.mail
        rig.ax.setFocus(focus(.native, token: 8, window: 200), pid: DictationRig.mail.pid)
        let reads = rig.ax.targetReads
        rig.ax.hold()
        queue.refusesInsertions = true
        queue.leave()
        #expect(await eventually { rig.ax.targetReads > reads })
        queue.refusesInsertions = false
        rig.ax.release()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Mail") })
        #expect(rig.cleanup.calls == calls + 1)
    }

    /// The other way round: a quit that begins during the target read refuses the dictation, which is then not
    /// cleaned again for the app now in front and writes nothing.
    @Test func aRefusalThatBeginsDuringTheRereadIsNotCleanedAgain() async {
        rig.speech.setDefaultText("um hello there")
        controller.startListening()
        holdTheQueue()
        await dictate()
        #expect(await eventually { queue.queued == 1 })
        let calls = rig.cleanup.calls
        rig.frontmost = DictationRig.mail
        rig.ax.setFocus(focus(.native, token: 8, window: 200), pid: DictationRig.mail.pid)
        let reads = rig.ax.targetReads
        rig.ax.hold()
        queue.leave()
        #expect(await eventually { rig.ax.targetReads > reads })
        queue.refusesInsertions = true
        rig.ax.release()
        #expect(await eventually { !queue.isBusy })
        queue.refusesInsertions = false
        queue.quitCancelled()
        #expect(await rig.waitFor { $0 == .failed(.notInserted(.quitting, appName: "Notes")) })
        #expect(rig.cleanup.calls == calls, "cleaned again while refused")
        #expect(rig.world.snapshot.value.value == "Hi ")
        #expect(rig.world.snapshot.events.isEmpty)
    }

    // MARK: After a cancelled quit Halo is in front (notes audit 2)

    /// A dictation for Notes waits its turn while a quit is cancelled, and the cancel leaves Halo in front with its
    /// composer focused: the words do not go into the composer and are not cleaned for it; they end
    /// `notInserted(.quitting)`, kept for Paste Last.
    @Test func aDictationThatWaitedThroughACancelledQuitStaysOutOfTheComposer() async {
        rig.speech.setDefaultText("um hello there")
        composer.focused = false
        controller.inProcessTarget = composer.provider
        controller.startListening()
        holdTheQueue()
        await dictate()
        #expect(await eventually { queue.queued == 1 })
        let calls = rig.cleanup.calls
        queue.quitCancelled()
        rig.frontmost = DictationRig.halo
        composer.focused = true
        queue.leave()
        #expect(await rig.waitFor { $0 == .failed(.notInserted(.quitting, appName: "Notes")) })
        #expect(composer.words.isEmpty, "written into the composer: \(composer.words)")
        #expect(rig.cleanup.calls == calls, "cleaned again for Halo")
        #expect(controller.lastTranscript?.rawText == "um hello there")
        #expect(rig.world.snapshot.value.value == "Hi ")
        #expect(rig.world.snapshot.events.isEmpty)
        #expect(await eventually { !queue.isBusy })
    }

    /// The same with one of Halo's own text views focused: no words in it and no paste chord to Halo.
    @Test func aDictationThatWaitedThroughACancelledQuitStaysOutOfHalosField() async {
        let view = NSTextView()
        controller.startListening()
        holdTheQueue()
        await dictate()
        #expect(await eventually { queue.queued == 1 })
        queue.quitCancelled()
        rig.frontmost = DictationRig.halo
        rig.ownTextView = view
        queue.leave()
        #expect(await rig.waitFor { $0 == .failed(.notInserted(.quitting, appName: "Notes")) })
        #expect(view.string.isEmpty)
        #expect(controller.lastTranscript?.text == "hello there")
        #expect(rig.world.snapshot.events.isEmpty)
        #expect(rig.world.snapshot.value.value == "Hi ")
    }

    /// A quit cancelled while the key is held: the dictation for Notes, released with Halo in front, stays out of it.
    @Test func aQuitCancelledDuringTheHoldKeepsTheWordsOutOfHalo() async {
        let view = NSTextView()
        controller.startListening()
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(await eventually { rig.clock.sleepers == 3 })
        rig.advance(.milliseconds(300))
        queue.quitCancelled()
        rig.frontmost = DictationRig.halo
        rig.ownTextView = view
        rig.fnUp()
        #expect(await rig.waitFor { $0 == .failed(.notInserted(.quitting, appName: "Notes")) })
        #expect(view.string.isEmpty)
        #expect(rig.world.snapshot.events.isEmpty)
        #expect(queue.waitingForQuit == 0, "waits for a quit already answered")
    }

    /// Control: after the cancel the person is back in Notes, so the words go there as usual.
    @Test func aDictationThatWaitedThroughACancelledQuitStillGoesToAnotherApp() async {
        controller.startListening()
        holdTheQueue()
        await dictate()
        #expect(await eventually { queue.queued == 1 })
        queue.quitCancelled()
        queue.leave()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        #expect(rig.world.snapshot.value.value == "Hi hello there")
    }

    /// Paste Last pressed in Notes waits its turn while a quit is cancelled, and Halo is in front with its own field
    /// focused: nothing goes into Halo and no chord is posted; the quitting notice says so.
    @Test func aPasteLastThatWaitedThroughACancelledQuitStaysOutOfHalo() async {
        controller.startListening()
        await dictate()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        #expect(await eventually { !queue.isBusy })
        let rejection = controller.pasteboardRejectionID
        let events = rig.world.snapshot.events.count
        let view = NSTextView()
        holdTheQueue()
        controller.pasteLast()
        #expect(await eventually { queue.queued == 1 })
        queue.quitCancelled()
        rig.frontmost = DictationRig.halo
        rig.ownTextView = view
        queue.leave()
        #expect(await eventually { controller.pendingPasteCount == 0 })
        #expect(controller.lastOutcome == .failed(.notInserted(.quitting, appName: "Notes")))
        #expect(controller.pasteboardRejectionID != rejection)
        #expect(view.string.isEmpty)
        #expect(rig.world.snapshot.events.count == events)
        #expect(rig.world.snapshot.value.value == "Hi hello there")
        #expect(await eventually { !queue.isBusy })
    }

    /// A second Paste Last meant for Notes waits for the first; once the quit is cancelled and a note of Halo's own
    /// has the focus, it is not written into that note either (audit 1 follow-up: the first check on its turn).
    @Test func aSecondPasteLastThatWaitedThroughACancelledQuitStaysOutOfHalosNote() async {
        controller.startListening()
        await dictate()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        #expect(await eventually { !queue.isBusy })
        let events = rig.world.snapshot.events.count
        let note = FakeOwnTarget()
        holdTheQueue()
        controller.pasteLast()
        controller.pasteLast()
        #expect(await eventually { queue.queued == 1 })
        queue.quitCancelled()
        rig.frontmost = DictationRig.halo
        rig.inserter.ownTarget = { note }
        queue.leave()
        #expect(await eventually { controller.pendingPasteCount == 0 && !queue.isBusy })
        #expect(note.inserted.isEmpty, "written into Halo's note: \(note.inserted)")
        #expect(rig.world.snapshot.events.count == events)
        #expect(rig.world.snapshot.value.value == "Hi hello there")
    }

    /// A quit is cancelled while the dictation waits for its context read, after every earlier check of who is in
    /// front: the last one before the write still keeps the words out of Halo (audit 1 follow-up).
    @Test func aQuitCancelledDuringTheContextReadKeepsTheWordsOutOfHalo() async {
        rig.ax.setCaretContext(CaretContext(before: "Hi ", after: "", elementToken: ""))
        rig.ax.holdContext()
        controller.startListening()
        await dictate()
        #expect(await eventually { rig.ax.contextReadsWaiting == 1 })
        #expect(await eventually { rig.ax.targetReads >= 2 })
        for _ in 0..<50 { await Task.yield() }
        queue.quitCancelled()
        rig.frontmost = DictationRig.halo
        rig.ax.releaseContext()
        #expect(await rig.waitFor { $0 == .failed(.notInserted(.quitting, appName: "Notes")) })
        #expect(rig.world.snapshot.events.isEmpty)
        #expect(rig.world.snapshot.value.value == "Hi ")
    }

    /// The same when the quit is cancelled during Paste Last's target read: checked again before the write.
    @Test func aQuitCancelledDuringPasteLastsReadKeepsItOutOfHalo() async {
        controller.startListening()
        await dictate()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        #expect(await eventually { !queue.isBusy })
        let events = rig.world.snapshot.events.count
        let reads = rig.ax.targetReads
        let view = NSTextView()
        rig.ax.hold()
        controller.pasteLast()
        #expect(await eventually { rig.ax.targetReads > reads })
        queue.quitCancelled()
        rig.frontmost = DictationRig.halo
        rig.ownTextView = view
        rig.ax.release()
        #expect(await eventually { controller.pendingPasteCount == 0 })
        #expect(controller.lastOutcome == .failed(.notInserted(.quitting, appName: "Notes")))
        #expect(view.string.isEmpty)
        #expect(rig.world.snapshot.events.count == events)
        #expect(rig.world.snapshot.value.value == "Hi hello there")
    }

    /// A second quit drains while a dictation that went through a cancelled first one is kept out of Halo: its
    /// notice waits for the second quit's answer, so a quit that goes on shows nothing (notes audit 3).
    @Test func aKeptOutDictationWaitsForASecondQuitsAnswer() async {
        let view = NSTextView()
        controller.startListening()
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(await eventually { rig.clock.sleepers == 3 })
        rig.advance(.milliseconds(300))
        queue.quitCancelled()
        rig.frontmost = DictationRig.halo
        rig.ownTextView = view
        holdTheQueue()
        queue.refusesInsertions = true
        rig.fnUp()
        #expect(await eventually { queue.waitingForQuit == 1 })
        for _ in 0..<50 { await Task.yield() }
        #expect(controller.lastOutcome == nil, "said so while the second quit drains")
        queue.refusesInsertions = false
        queue.leave()
        queue.quitCancelled()
        #expect(await rig.waitFor { $0 == .failed(.notInserted(.quitting, appName: "Notes")) })
        #expect(view.string.isEmpty)
        #expect(rig.world.snapshot.events.isEmpty)
    }

    /// The same for Paste Last: kept out of Halo while a second quit drains, it says so only once that quit is
    /// cancelled (notes audit 3).
    @Test func aKeptOutPasteLastWaitsForASecondQuitsAnswer() async {
        controller.startListening()
        await dictate()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        #expect(await eventually { !queue.isBusy })
        let rejection = controller.pasteboardRejectionID
        let outcome = controller.lastOutcome
        let view = NSTextView()
        holdTheQueue()
        controller.pasteLast()
        #expect(await eventually { queue.queued == 1 })
        queue.quitCancelled()
        rig.frontmost = DictationRig.halo
        rig.ownTextView = view
        queue.refusesInsertions = true
        queue.leave()
        #expect(await eventually { queue.waitingForQuit == 1 && !queue.isBusy })
        for _ in 0..<50 { await Task.yield() }
        #expect(controller.lastOutcome == outcome, "said so while the second quit drains")
        #expect(controller.pasteboardRejectionID == rejection)
        queue.refusesInsertions = false
        queue.quitCancelled()
        #expect(await eventually { controller.pendingPasteCount == 0 })
        #expect(controller.lastOutcome == .failed(.notInserted(.quitting, appName: "Notes")))
        #expect(controller.pasteboardRejectionID != rejection)
        #expect(view.string.isEmpty)
    }

    /// The words are deleted during Paste Last's target read: nothing is written and no notice shows, even when a
    /// cancelled quit would keep it out of Halo (notes audit 3, N4).
    @Test func wordsDeletedDuringPasteLastsReadShowNothing() async {
        controller.startListening()
        await dictate()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        #expect(await eventually { !queue.isBusy })
        let rejection = controller.pasteboardRejectionID
        let events = rig.world.snapshot.events.count
        let reads = rig.ax.targetReads
        let session = controller.lastTranscript?.sessionID
        #expect(session != nil)
        rig.ax.hold()
        controller.pasteLast()
        #expect(await eventually { rig.ax.targetReads > reads })
        controller.forgetDictations(Set([session].compactMap(\.self)))
        queue.quitCancelled()
        rig.frontmost = DictationRig.halo
        rig.ownTextView = NSTextView()
        rig.ax.release()
        #expect(await eventually { controller.pendingPasteCount == 0 })
        #expect(controller.lastOutcome != .failed(.notInserted(.quitting, appName: "Notes")))
        #expect(controller.pasteboardRejectionID == rejection)
        #expect(rig.world.snapshot.events.count == events)
        #expect(await eventually { !queue.isBusy })
    }

    /// A refused dictation keeps the dictations and Paste Last behind it waiting until the quit is cancelled; then
    /// they run, Paste Last writing the kept words (notes audit 1).
    @Test func aRefusedDictationHoldsLaterInsertionsUntilTheQuitIsCancelled() async {
        controller.startListening()
        holdTheQueue()
        await dictate()
        #expect(await eventually { queue.queued == 1 })
        queue.refusesInsertions = true
        queue.leave()
        #expect(await eventually { queue.waitingForQuit == 1 })
        queue.refusesInsertions = false
        controller.pasteLast()
        for _ in 0..<50 { await Task.yield() }
        #expect(rig.world.snapshot.value.value == "Hi ")
        #expect(controller.lastOutcome == nil)
        queue.quitCancelled()
        #expect(await rig.waitFor { $0 == .failed(.notInserted(.quitting, appName: "Notes")) })
        #expect(await eventually { rig.world.snapshot.value.value == "Hi hello there" })
        #expect(await eventually { controller.pendingPasteCount == 0 && !queue.isBusy })
    }

    /// Paste Last refused during the quit writes nothing and, like a dictation, says so only if the quit is
    /// cancelled (notes audit 1).
    @Test func aPasteLastRefusedDuringTheQuitSaysSoOnlyIfTheQuitIsCancelled() async {
        controller.startListening()
        await dictate()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        #expect(await eventually { !queue.isBusy })
        let outcome = controller.lastOutcome
        let rejection = controller.pasteboardRejectionID
        holdTheQueue()
        controller.pasteLast()
        #expect(await eventually { queue.queued == 1 })
        queue.refusesInsertions = true
        queue.leave()
        #expect(await eventually { queue.waitingForQuit == 1 && !queue.isBusy })
        queue.refusesInsertions = false
        for _ in 0..<50 { await Task.yield() }
        #expect(controller.lastOutcome == outcome, "said so before the quit's answer")
        #expect(controller.pasteboardRejectionID == rejection)
        #expect(rig.world.snapshot.value.value == "Hi hello there")
        queue.quitCancelled()
        #expect(await rig.waitFor { $0 == .failed(.notInserted(.quitting, appName: "Notes")) })
        // No session settles, so the App posts the notice from the rejection ID, as for a rejected clipboard.
        #expect(controller.pasteboardRejectionID != rejection)
        #expect(controller.lastOutcomeSessionID == nil)
        #expect(await eventually { controller.pendingPasteCount == 0 })
        #expect(rig.world.snapshot.value.value == "Hi hello there")
    }

    /// The queue goes straight to the dictation that waited: nothing can take it between the command letting go and
    /// the dictation's turn (mutant D5).
    @Test func theQueueGoesToTheWaitingDictationFirst() async {
        controller.startListening()
        holdTheQueue()
        await dictate()
        #expect(await eventually { queue.queued == 1 })
        queue.leave()
        #expect(!queue.tryEnter(.dictation))
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        // The dictation leaves once it is done, restore included.
        #expect(await eventually { !queue.isBusy })
    }

    /// A second job waiting while the dictation waits goes after it, in order.
    @Test func jobsQueuedBehindADictationGoInOrder() async {
        controller.startListening()
        holdTheQueue()
        await dictate()
        #expect(await eventually { queue.queued == 1 })
        var seen: String?
        let later = Task { @MainActor in
            await queue.enter(.replace)
            seen = rig.world.snapshot.value.value
            queue.leave()
        }
        #expect(await eventually { queue.queued == 2 })
        queue.leave()
        await later.value
        #expect(seen == "Hi hello there")
    }

    /// After the wait the target is read again (D7): a password field there refuses the words through the password
    /// rule, so history discards them and Last Transcript stays as it was (mutant D2).
    @Test func afterTheWaitAPasswordFieldRefusesTheWords() async {
        controller.startListening()
        holdTheQueue()
        await dictate()
        #expect(await eventually { queue.queued == 1 })
        rig.ax.setFocus(focus(.native, secure: true), pid: DictationRig.notes.pid)
        queue.leave()
        #expect(await rig.waitFor { $0 == .failed(.notInserted(.secureField, appName: "Notes")) })
        #expect(rig.world.snapshot.value.value == "Hi ")
        #expect(await eventually { history.discarded.count == 1 })
        #expect(history.texts.isEmpty)
        #expect(controller.lastTranscript == nil)
    }

    /// A hands-free dictation whose focus moves to another app while it waits is held for Paste Last, never written
    /// into the field it started in (mutant D3).
    @Test func aHandsFreeFocusMoveDuringTheWaitHoldsTheWords() async {
        controller.startListening()
        controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitForListening())
        #expect(await eventually { controller.target?.app == DictationRig.notes })
        holdTheQueue()
        controller.shortcutPressed(.toggleDictation)
        #expect(await eventually { queue.queued == 1 })
        rig.frontmost = DictationRig.mail
        queue.leave()
        #expect(await rig.waitFor { $0 == .failed(.notInserted(.focusChanged, appName: "Notes")) })
        #expect(rig.world.snapshot.value.value == "Hi ")
        #expect(controller.lastTranscript?.text == "hello there")
    }

    /// Push-to-talk follows the focus: when another app has it after the wait, the words are cleaned again for that
    /// app and written there.
    @Test func pushToTalkCleansAgainForTheAppInFrontAfterTheWait() async {
        rig.speech.setDefaultText("um hello there")
        controller.startListening()
        holdTheQueue()
        await dictate()
        #expect(await eventually { queue.queued == 1 })
        let calls = rig.cleanup.calls
        rig.frontmost = DictationRig.mail
        rig.ax.setFocus(focus(.native, token: 8, window: 200), pid: DictationRig.mail.pid)
        queue.leave()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Mail") })
        #expect(rig.cleanup.calls == calls + 1)
    }

    /// Paste Last is a job on the queue too: it waits for a voice command's write and its restore.
    @Test func pasteLastWaitsForACommandWrite() async {
        controller.startListening()
        await dictate()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        #expect(await eventually { !queue.isBusy })
        holdTheQueue()
        controller.pasteLast()
        #expect(await eventually { queue.queued == 1 })
        #expect(rig.world.snapshot.value.value == "Hi hello there")
        queue.leave()
        #expect(await eventually { rig.world.snapshot.value.value == "Hi hello therehello there" })
        #expect(await eventually { controller.pendingPasteCount == 0 && !queue.isBusy })
    }

    /// The focus moves to a password field while Paste Last waits its turn: Paste Last reads its target only when its
    /// turn comes, so it refuses there and writes nothing (mutant PL2).
    @Test func pasteLastReadsItsTargetOnlyOnItsTurn() async {
        controller.startListening()
        await dictate()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        #expect(await eventually { !queue.isBusy })
        holdTheQueue()
        controller.pasteLast()
        #expect(await eventually { queue.queued == 1 })
        rig.ax.setFocus(focus(.native, secure: true), pid: DictationRig.notes.pid)
        let posted = rig.world.snapshot.events.count
        queue.leave()
        #expect(await eventually { controller.pendingPasteCount == 0 && !queue.isBusy })
        #expect(rig.world.snapshot.value.value == "Hi hello there")
        #expect(rig.world.snapshot.events.count == posted, "Paste Last posted keys into a password field")
    }

    /// A voice command's write queued behind Paste Last starts only after Paste Last's clipboard was put back.
    @Test func aCommandWriteWaitsForPasteLastAndItsRestore() async {
        controller.startListening()
        await dictate()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        #expect(await eventually { !queue.isBusy })
        // A web field takes a paste, and it is slow to show it: Paste Last's restore waits its second.
        rig.ax.setFocus(focus(.web), pid: DictationRig.notes.pid)
        rig.world.update { $0.readable = false }
        // Both wait in line first: the fake clock lets Paste Last finish at once, before a command could join it.
        holdTheQueue()
        controller.pasteLast()
        #expect(await eventually { queue.queued == 1 })
        var clipAtTurn: Clip?
        let command = Task { @MainActor in
            await queue.enter(.replace)
            clipAtTurn = rig.world.snapshot.clip
            queue.leave()
        }
        #expect(await eventually { queue.queued == 2 })
        queue.leave()
        #expect(
            await eventually {
                rig.advance(.milliseconds(100))
                return controller.pendingPasteCount == 0
            })
        await command.value
        #expect(rig.world.snapshot.chordAt != nil)
        #expect(clipAtTurn == .restored)
    }
}
