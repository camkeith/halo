import Foundation
import HaloUI
import Synchronization
import Testing

/// The notice queue's rules (improve-notch-island D16, report 17 §5.3, task 5.3), on an injected clock.
@Suite struct NoticeQueueTests {
    private typealias C = NoticeCatalog

    /// A queue at rest since time 0, with the quiet gate long past.
    private func restingQueue(
        _ change: (inout NoticeQueue.Conditions) -> Void = { _ in }, tipShown: Bool = false,
        holds: @escaping @Sendable (HaloNotice) -> Bool = { _ in true }
    ) -> NoticeQueue {
        var conditions = NoticeQueue.Conditions()
        change(&conditions)
        return NoticeQueue(conditions: conditions, tipShown: tipShown, now: 0, holds: holds)
    }

    private func with(
        _ queue: NoticeQueue, _ change: (inout NoticeQueue.Conditions) -> Void
    ) -> NoticeQueue.Conditions {
        var conditions = queue.conditions
        change(&conditions)
        return conditions
    }

    // MARK: The hotkey and dictation

    @Test func operationResultsWaitForDeliveryAndAnnounceOnlyOnce() {
        var queue = restingQueue { $0.presenting = true }
        queue.post(C.library(.revertUnavailable(.undo, .expired, partial: false)), at: 10)
        let newest = C.library(.revertUnavailable(.undo, .erased, partial: false))
        queue.post(newest, at: 11)
        queue.hotkeyDown(at: 12)
        queue.update(with(queue) { $0.presenting = false }, at: 13)
        #expect(queue.visible == nil)
        #expect(queue.takeAnnouncements().isEmpty)
        queue.update(with(queue) { $0.dictationActive = false }, at: 14)
        #expect(queue.visible?.notice == newest)
        #expect(queue.takeAnnouncements() == [newest.announce])
        queue.update(with(queue) { $0.locked = true }, at: 15)
        queue.update(with(queue) { $0.locked = false }, at: 16)
        #expect(queue.visible?.notice == newest)
        #expect(queue.takeAnnouncements().isEmpty)
        queue.close(at: 17)
        #expect(queue.statusFigure(at: 17) == nil)
    }

    @Test func theHotkeyRetractsAP1ToTheMenuLineAsUnseen() {
        var queue = restingQueue()
        queue.post(C.d1(app: "Figma"), at: 10)
        #expect(queue.visible?.notice.row == .d1)
        queue.hotkeyDown(at: 11)
        #expect(queue.visible == nil)
        #expect(queue.menuLine(at: 11)?.row == .d1)
        #expect(queue.statusFigure(at: 11)?.row == .d1)
        #expect(queue.menuLine(at: 11 + 119)?.row == .d1)
        #expect(queue.menuLine(at: 11 + 121) == nil)
        #expect(queue.statusFigure(at: 11 + 121) == nil)
        // A dropped P1 never comes back on its own.
        queue.update(with(queue) { $0.dictationActive = false }, at: 20)
        queue.tick(at: 30)
        #expect(queue.visible == nil)
    }

    /// D12: a click on the open dial's status figure shows its notice expanded in place; an unseen P1 then counts
    /// as seen, and an unresolved P2 shows although the dial is open.
    @Test func theStatusFigureClickShowsItsNoticeInPlace() {
        var queue = restingQueue()
        queue.post(C.d1(app: "Figma"), at: 10)
        queue.hotkeyDown(at: 11)
        queue.update(
            with(queue) {
                $0.dictationActive = false
                $0.dialOpen = true
            }, at: 20)
        #expect(queue.statusFigure(at: 20)?.row == .d1)
        queue.showStatusFigure(at: 20)
        #expect(queue.visible?.notice.row == .d1)
        #expect(queue.visible?.form == .expanded)
        queue.close(at: 21)
        #expect(queue.statusFigure(at: 21) == nil)

        var p2 = restingQueue()
        p2.post(C.h3(), at: 10)
        p2.hotkeyDown(at: 11)
        p2.update(
            with(p2) {
                $0.dictationActive = false
                $0.dialOpen = true
            }, at: 20)
        p2.tick(at: 25)
        #expect(p2.visible == nil)
        p2.showStatusFigure(at: 25)
        #expect(p2.visible?.notice.row == .h3)
        #expect(p2.visible?.form == .expanded)
    }

    @Test func theHotkeyRequeuesAP2ThatStillHolds() {
        var queue = restingQueue()
        queue.post(C.h3(), at: 10)
        #expect(queue.visible?.notice.row == .h3)
        queue.hotkeyDown(at: 11)
        #expect(queue.visible == nil)
        queue.update(with(queue) { $0.dictationActive = false }, at: 15)
        queue.tick(at: 15 + 1.4)
        #expect(queue.visible == nil)
        queue.tick(at: 15 + 1.5)
        #expect(queue.visible?.notice.row == .h3)
        #expect(queue.visible?.form == .compact)
    }

    @Test func theHotkeyEndsAP0() {
        var queue = restingQueue()
        queue.post(C.b1(), at: 10)
        #expect(queue.visible?.form == .expanded)
        queue.hotkeyDown(at: 12)
        #expect(queue.visible == nil)
        queue.update(with(queue) { $0.dictationActive = false }, at: 13)
        queue.tick(at: 30)
        #expect(queue.visible == nil)
    }

    @Test func duringCaptureOnlyAHotkeyBlockerShows() throws {
        var queue = restingQueue()
        queue.hotkeyDown(at: 10)
        queue.post(C.h1(), at: 10.1)
        queue.post(C.m2(modelID: "a", modelName: "A"), at: 10.2)
        queue.post(C.d12(), at: 10.3)
        let ordinary = C.b1()
        queue.post(ordinary, at: 10.4)
        #expect(queue.visible == nil)
        #expect(queue.takeAnnouncements().isEmpty)

        var machine = IslandMachine()
        let blocker = try #require(
            machine.handle(.hotkey(modelCold: false, microphoneReady: false, appName: nil)).notice)
        queue.post(blocker, at: 10.5)
        #expect(queue.visible?.notice.row == .b1)
        #expect(queue.visible?.form == .expanded)
        #expect(queue.takeAnnouncements() == [blocker.announce])
    }

    @Test func anOrdinaryP0WaitsUntilCaptureEnds() {
        var queue = restingQueue { $0.dictationActive = true }
        let notice = C.b2(device: "USB Mic")
        queue.post(notice, at: 10)
        queue.tick(at: 11)
        #expect(queue.visible == nil)
        #expect(queue.nextDeadline == nil)
        #expect(queue.menuLine(at: 11) == nil)
        #expect(queue.takeAnnouncements().isEmpty)

        queue.update(with(queue) { $0.dictationActive = false }, at: 12)
        #expect(queue.visible?.notice == notice)
        #expect(queue.visible?.form == .expanded)
        #expect(queue.takeAnnouncements() == [notice.announce])
    }

    @Test func aP1ShowsAtOnceAfterWritingAndP2WaitsForQuiet() {
        var queue = restingQueue()
        queue.hotkeyDown(at: 10)
        queue.post(C.h3(), at: 11)
        queue.update(with(queue) { $0.dictationActive = false }, at: 12)
        queue.post(C.d6(), at: 12)
        #expect(queue.visible?.notice.row == .d6)
        #expect(queue.visible?.form == .expanded)
        queue.tick(at: 18)
        #expect(queue.visible == nil)
        queue.tick(at: 18 + 1.49)
        #expect(queue.visible == nil)
        queue.tick(at: 18 + 1.5)
        #expect(queue.visible?.notice.row == .h3)
    }

    @Test func aP2PostedAtRestWaitsForQuietAfterTheDictationEnds() {
        var queue = restingQueue()
        queue.hotkeyDown(at: 10)
        queue.update(with(queue) { $0.dictationActive = false }, at: 12)
        queue.post(C.h2(), at: 12.5)
        #expect(queue.visible == nil)
        queue.tick(at: 13.5)
        #expect(queue.visible?.notice.row == .h2)
    }

    // MARK: Order and replacement

    @Test func ordersByTierThenAge() {
        var queue = restingQueue()
        queue.hotkeyDown(at: 1)
        queue.post(C.m2(modelID: "a", modelName: "A"), at: 2)
        queue.post(C.h5(), at: 3)
        queue.post(C.h3(), at: 4)
        queue.update(with(queue) { $0.dictationActive = false }, at: 5)
        queue.post(C.d3(), at: 5)
        #expect(queue.visible?.notice.row == .d3)
        queue.tick(at: 9)
        queue.tick(at: 10.5)
        #expect(queue.visible?.notice.row == .h5)
        queue.tick(at: 16.5)
        #expect(queue.visible?.notice.row == .h3)
        queue.tick(at: 22.5)
        #expect(queue.visible?.notice.row == .m2)
    }

    @Test(arguments: [false, true])
    func aPreemptedAttentionNoticeDoesNotAnnounceAgain(routeToMenu: Bool) {
        var queue = restingQueue()
        let attention = C.h3()
        let blocker = C.b1()
        queue.post(attention, at: 10)
        #expect(queue.visible?.notice == attention)
        #expect(queue.takeAnnouncements() == [attention.announce])

        queue.post(blocker, at: 11)
        #expect(queue.visible?.notice == blocker)
        #expect(queue.takeAnnouncements() == [blocker.announce])
        if routeToMenu {
            queue.update(with(queue) { $0.attentionNotices = false }, at: 12)
            #expect(queue.menuLine(at: 12) == attention)
        } else {
            queue.close(at: 12)
            #expect(queue.visible == nil)
            queue.tick(at: 13.5)
            #expect(queue.visible?.notice == attention)
            #expect(queue.visible?.form == .compact)
        }
        #expect(queue.takeAnnouncements().isEmpty)
    }

    @Test(arguments: [1, 2])
    func aRepostedAttentionNoticeAnnouncesOnlyIfChanged(count: Int) {
        var queue = restingQueue()
        let original = C.l1(count: 1)
        let replacement = C.l1(count: count)
        let blocker = C.b1()
        queue.post(original, at: 10)
        #expect(queue.takeAnnouncements() == [original.announce])
        queue.post(blocker, at: 11)
        #expect(queue.takeAnnouncements() == [blocker.announce])
        queue.post(replacement, at: 12)
        #expect(queue.takeAnnouncements().isEmpty)

        queue.close(at: 13)
        queue.tick(at: 14.5)
        #expect(queue.visible?.notice == replacement)
        #expect(queue.takeAnnouncements() == (count == 1 ? [] : [replacement.announce]))
    }

    @Test func theNewestReplacesInPlaceWithinAKey() {
        var queue = restingQueue()
        queue.post(C.d6(), at: 10)
        let first = queue.visible
        queue.post(C.d1(app: "Mail"), at: 11)
        #expect(queue.visible?.notice.row == .d1)
        #expect(queue.visible?.shownAt == first?.shownAt)
        #expect(queue.visible?.deadline == 17)

        // In the queue, too: the replacement keeps its place.
        queue.hotkeyDown(at: 20)
        queue.post(C.h5(), at: 21)
        queue.post(C.l1(count: 1), at: 22)
        queue.post(C.h5(), at: 23)
        queue.post(C.l1(count: 3), at: 24)
        queue.update(with(queue) { $0.dictationActive = false }, at: 25)
        queue.tick(at: 26.5)
        #expect(queue.visible?.notice.row == .h5)
        queue.tick(at: 32.5)
        #expect(queue.visible?.notice.title == "Recovered 3 dictations.")
    }

    @Test func aStaleNoticeIsDroppedSilently() {
        let downloaded = Atomic<Bool>(false)
        var queue = restingQueue(holds: { notice in
            notice.row != .m3 || !downloaded.load(ordering: .relaxed)
        })
        queue.hotkeyDown(at: 1)
        queue.post(C.m3(modelID: "a", modelName: "A", failureSentence: "Couldn't reach huggingface.co."), at: 2)
        downloaded.store(true, ordering: .relaxed)
        queue.update(with(queue) { $0.dictationActive = false }, at: 3)
        queue.tick(at: 10)
        #expect(queue.visible == nil)
        _ = queue.takeAnnouncements()

        // A ready model under the same key replaces a queued failure, and `resolve` clears one.
        var other = restingQueue()
        other.hotkeyDown(at: 1)
        other.post(C.m3(modelID: "b", modelName: "B", failureSentence: "No."), at: 2)
        other.post(C.m2(modelID: "b", modelName: "B"), at: 3)
        other.post(C.h1(), at: 4)
        other.resolve(key: "health.microphone", at: 4.5)
        other.update(with(other) { $0.dictationActive = false }, at: 5)
        other.tick(at: 7)
        #expect(other.visible?.notice.row == .m2)
        #expect(other.statusFigure(at: 7) == nil)
    }

    // MARK: Deadlines

    @Test func heardNothingKeepsAMenuDeadlineAfterTheSurfaceCloses() {
        var queue = restingQueue()
        let notice = C.d12()
        queue.post(notice, at: 10)
        queue.tick(at: 16)
        #expect(queue.visible == nil)
        #expect(queue.menuLine(at: 135.999) == notice)
        #expect(queue.statusFigure(at: 135.999) == notice)
        #expect(queue.nextDeadline == 136)

        queue.tick(at: 136)
        #expect(queue.menuLine(at: 136) == nil)
        #expect(queue.statusFigure(at: 136) == nil)
        #expect(queue.nextDeadline == nil)
    }

    @Test(arguments: [\NoticeQueue.Conditions.dialOpen, \.fullScreen, \.locked, \.dictationActive])
    func aStateBlockedNoticeDoesNotArmATimer(gate: WritableKeyPath<NoticeQueue.Conditions, Bool> & Sendable) {
        var queue = restingQueue { $0[keyPath: gate] = true }
        let notice = C.h3()
        queue.post(notice, at: 1)
        #expect(queue.nextDeadline == nil)

        queue.tick(at: 10)
        #expect(queue.visible == nil)
        #expect(queue.nextDeadline == nil)
        #expect(queue.takeAnnouncements().isEmpty)

        queue.update(with(queue) { $0[keyPath: gate] = false }, at: 11)
        if gate == \NoticeQueue.Conditions.dictationActive {
            #expect(queue.visible == nil)
            #expect(queue.nextDeadline == 12.5)
            queue.tick(at: 12.5)
        }
        #expect(queue.visible?.notice == notice)
        #expect(queue.nextDeadline == queue.visible?.deadline)
        queue.tick(at: 13)
        #expect(queue.takeAnnouncements() == [notice.announce])
    }

    @Test func anEqualTierWaitsForTheVisibleNoticeToExpire() {
        var queue = restingQueue()
        queue.post(C.h1(), at: 10)
        queue.post(C.h3(), at: 11)
        #expect(queue.nextDeadline == 16)
        queue.tick(at: 16)
        #expect(queue.visible?.notice.row == .h3)
        #expect(queue.nextDeadline == 22)
    }

    @Test func aLowerTierDoesNotArmATimerBehindAnUntimedNotice() {
        var queue = restingQueue { $0.keepOnScreen = .untilClosed }
        queue.post(C.d6(), at: 10)
        queue.post(C.h3(), at: 11)
        #expect(queue.nextDeadline == nil)
        queue.close(at: 12)
        #expect(queue.nextDeadline == 13.5)
        queue.tick(at: 13.5)
        #expect(queue.visible?.notice.row == .h3)
    }

    @Test(arguments: [20.0, 69.0])
    func aRateLimitedNoticeWaitsForBothThresholds(dictationEndsAt: TimeInterval) {
        var queue = restingQueue()
        queue.post(C.m2(modelID: "a", modelName: "A"), at: 10)
        queue.tick(at: 14)
        queue.hotkeyDown(at: 15)
        let notice = C.m2(modelID: "b", modelName: "B")
        queue.post(notice, at: 16)
        queue.update(with(queue) { $0.dictationActive = false }, at: dictationEndsAt)
        let eligibleAt = max(70, dictationEndsAt + 1.5)
        #expect(queue.nextDeadline == eligibleAt)
        queue.tick(at: eligibleAt - 0.25)
        #expect(queue.visible == nil)
        #expect(queue.nextDeadline == eligibleAt)
        queue.tick(at: eligibleAt)
        #expect(queue.visible?.notice == notice)
        #expect(queue.nextDeadline == eligibleAt + notice.life)
    }

    // MARK: Rate limits

    @Test func oneP3PerMinute() {
        var queue = restingQueue()
        queue.post(C.m2(modelID: "a", modelName: "A"), at: 10)
        #expect(queue.visible?.notice.row == .m2)
        queue.post(C.m2(modelID: "b", modelName: "B"), at: 11)
        queue.tick(at: 14)
        #expect(queue.visible == nil)
        queue.tick(at: 69.9)
        #expect(queue.visible == nil)
        queue.tick(at: 70)
        #expect(queue.visible?.notice.title == "B is ready.")
    }

    @Test func theSameP2KeyOncePerLaunchOrWake() {
        var queue = restingQueue()
        queue.post(C.h3(), at: 10)
        queue.tick(at: 16)
        #expect(queue.visible == nil)
        queue.post(C.h3(), at: 30)
        #expect(queue.visible == nil)
        // A changed state shows again.
        let changed = C.m3(modelID: "a", modelName: "A", failureSentence: "First.")
        queue.post(changed, at: 40)
        queue.tick(at: 46)
        queue.post(C.m3(modelID: "a", modelName: "A", failureSentence: "Second."), at: 50)
        #expect(queue.visible?.notice.detail == "Second.")
        queue.tick(at: 56)
        // After a wake it may show once more.
        queue.wake()
        queue.post(C.h3(), at: 60)
        #expect(queue.visible?.notice.row == .h3)
    }

    @Test func anIdleShowDoesNotCountAndTheReturnRepostDoes() {
        var queue = restingQueue()
        let attention = C.h1()
        queue.post(attention, at: 10)
        #expect(queue.takeAnnouncements() == [attention.announce])
        #expect(queue.needsIdlePolling)
        queue.tick(at: 16, idleSeconds: 100)
        #expect(queue.visible == nil)
        #expect(queue.needsIdlePolling)
        queue.tick(at: 17, idleSeconds: 101)
        #expect(queue.visible == nil)
        #expect(queue.takeAnnouncements().isEmpty)
        queue.tick(at: 40, idleSeconds: 0.4)
        #expect(queue.visible?.notice == attention)
        #expect(queue.takeAnnouncements() == [attention.announce])
        queue.tick(at: 46, idleSeconds: 0)
        #expect(queue.visible == nil)
        #expect(!queue.needsIdlePolling)
        #expect(queue.takeAnnouncements().isEmpty)
        queue.post(C.h1(), at: 60)
        #expect(queue.visible == nil)
    }

    /// A feature toast that closed while the user was away keeps its token until the return, so its buttons still work
    /// when it shows again (add-notch-meetings D11).
    @Test func aFeatureToastMissedWhileAwayKeepsItsActions() {
        var queue = restingQueue()
        let id = UUID()
        let ready = C.feature(
            id: id, key: "meeting.summary", title: "Meeting summary ready", detail: nil, tier: .p2,
            actionVerb: "Open")
        queue.post(ready, at: 10)
        queue.tick(at: 16, idleSeconds: 100)
        #expect(queue.visible == nil)
        #expect(queue.containsFeatureNotice(id))
        queue.tick(at: 40, idleSeconds: 0.4)
        #expect(queue.visible?.notice == ready)
        queue.tick(at: 46, idleSeconds: 0)
        #expect(!queue.containsFeatureNotice(id), "seen once by the user, it is done")
        // Retired while it waits for the user: it never shows again.
        queue.post(C.feature(id: id, key: "meeting.summary", title: "Again", detail: nil, tier: .p2), at: 60)
        queue.tick(at: 66, idleSeconds: 100)
        queue.resolve(key: ready.key, at: 67)
        queue.tick(at: 90, idleSeconds: 0.4)
        #expect(queue.visible == nil)
        #expect(!queue.containsFeatureNotice(id))
    }

    @Test func unlockRepostsAP2MissedWhileIdle() {
        var queue = restingQueue()
        queue.post(C.h2(), at: 10)
        queue.tick(at: 16, idleSeconds: 50)
        queue.update(with(queue) { $0.locked = true }, at: 20)
        queue.update(with(queue) { $0.locked = false }, at: 300)
        queue.tick(at: 300)
        #expect(queue.visible?.notice.row == .h2)
    }

    // MARK: Suppression

    @Test(arguments: [false, true])
    func visibleSleepInterruptionAnnouncesOnceAcrossLock(drainedBeforeLock: Bool) {
        var queue = restingQueue()
        let interrupted = C.d8()
        queue.post(interrupted, at: 10)
        #expect(queue.visible?.notice == interrupted)
        if drainedBeforeLock { #expect(queue.takeAnnouncements() == [interrupted.announce]) }

        queue.update(with(queue) { $0.locked = true }, at: 11)
        #expect(queue.visible == nil)
        queue.update(with(queue) { $0.locked = false }, at: 20)
        #expect(queue.visible?.notice == interrupted)
        #expect(queue.visible?.notice.action?.effect == .pasteLast)
        #expect(queue.takeAnnouncements() == (drainedBeforeLock ? [] : [interrupted.announce]))
    }

    @Test func lockDropsP1ExceptInterruptedBySleep() {
        var queue = restingQueue()
        queue.post(C.d6(), at: 10)
        queue.update(with(queue) { $0.locked = true }, at: 11)
        #expect(queue.visible == nil)
        queue.post(C.d1(app: "Mail"), at: 12)
        #expect(queue.menuLine(at: 12)?.row == .d1)
        queue.post(C.d8(), at: 13)
        queue.post(C.b1(), at: 14)
        #expect(queue.visible == nil)
        #expect(queue.takeAnnouncements().count == 1)
        queue.update(with(queue) { $0.locked = false }, at: 100)
        #expect(queue.visible?.notice.row == .d8)
        queue.tick(at: 106)
        queue.tick(at: 200)
        #expect(queue.visible == nil)
    }

    @Test(arguments: [false, true])
    func lockDiscardsPreLockP1WithoutPublishingIt(queued: Bool) {
        var queue = restingQueue()
        if queued { queue.post(C.b1(), at: 9) }
        queue.post(C.d9(), at: 10)
        #expect(queue.visible?.notice.row == (queued ? .b1 : .d9))
        _ = queue.takeAnnouncements()

        queue.update(with(queue) { $0.locked = true }, at: 11)
        #expect(queue.visible == nil)
        #expect(queue.menuLine(at: 11) == nil)
        #expect(queue.statusFigure(at: 11) == nil)

        let interrupted = C.d8()
        queue.post(interrupted, at: 12)
        #expect(queue.visible == nil)
        #expect(queue.takeAnnouncements().isEmpty)
        queue.update(with(queue) { $0.locked = false }, at: 20)
        #expect(queue.visible?.notice == interrupted)
        #expect(queue.takeAnnouncements() == [interrupted.announce])
        #expect(queue.menuLine(at: 20) == nil)
        #expect(queue.statusFigure(at: 20) == nil)
        queue.tick(at: 27)
        #expect(queue.visible == nil)
        #expect(queue.takeAnnouncements().isEmpty)
    }

    @Test func presentingDrawsNothingButTheMenuLineAndVoiceOverStillHear() {
        var queue = restingQueue { $0.presenting = true }
        for notice in [C.b1(), C.d12(), C.h3(), C.m2(modelID: "a", modelName: "A")] {
            _ = queue.takeAnnouncements()
            queue.post(notice, at: 10)
            #expect(queue.visible == nil)
            #expect(queue.menuLine(at: 10) == notice)
            #expect(queue.takeAnnouncements() == [notice.announce])
        }
        #expect(queue.awareNotice == nil)
        #expect(queue.statusFigure(at: 10)?.row == .h3)
    }

    @Test func presentingTakesDownAVisibleNotice() {
        var queue = restingQueue()
        queue.post(C.b1(), at: 10)
        queue.update(with(queue) { $0.presenting = true }, at: 11)
        #expect(queue.visible == nil)
    }

    @Test func hiddenShowsOnlyP0() {
        var queue = restingQueue { $0.hidden = true }
        queue.post(C.d1(app: "Mail"), at: 10)
        #expect(queue.visible == nil)
        #expect(queue.menuLine(at: 10)?.row == .d1)
        queue.post(C.h1(), at: 11)
        #expect(queue.visible == nil)
        queue.post(C.b1(), at: 12)
        #expect(queue.visible?.notice.row == .b1)
    }

    @Test func fullScreenShowsP0AndP1Only() {
        var queue = restingQueue { $0.fullScreen = true }
        queue.post(C.h3(), at: 10)
        queue.post(C.m2(modelID: "a", modelName: "A"), at: 10)
        #expect(queue.visible == nil)
        queue.post(C.d2(), at: 11)
        #expect(queue.visible?.notice.row == .d2)
        queue.tick(at: 17)
        queue.tick(at: 30)
        #expect(queue.visible == nil)
        queue.update(with(queue) { $0.fullScreen = false }, at: 31)
        #expect(queue.visible?.notice.row == .h3)
    }

    @Test func aHaloWindowShowingTheFactSuppressesIt() {
        var queue = restingQueue { $0.shownByHaloWindow = [NoticeCatalog.modelKey("a")] }
        queue.post(C.m2(modelID: "a", modelName: "A"), at: 10)
        #expect(queue.visible == nil)
        #expect(queue.takeAnnouncements().isEmpty)
        #expect(queue.menuLine(at: 10) == nil)
    }

    @Test func tierSwitchesOffRouteToTheMenuLineAndStatusFigure() {
        var queue = restingQueue {
            $0.attentionNotices = false
            $0.backgroundNotices = false
        }
        queue.post(C.h2(), at: 10)
        #expect(queue.visible == nil)
        #expect(queue.menuLine(at: 10)?.row == .h2)
        #expect(queue.statusFigure(at: 10)?.row == .h2)
        queue.post(C.m6(count: 2), at: 11)
        #expect(queue.visible == nil)
        #expect(queue.menuLine(at: 11)?.row == .m6)
        // P0 and P1 cannot be switched off.
        queue.post(C.d12(), at: 12)
        #expect(queue.visible?.notice.row == .d12)
    }

    @Test func aSwitchedOffAttentionNoticeOnlyOpensFromItsStatusFigure() {
        let notice = C.h3()
        var queue = restingQueue { $0.attentionNotices = false }
        queue.post(notice, at: 10)
        queue.tick(at: 15)
        queue.expand(at: 15)
        #expect(queue.visible == nil)
        #expect(queue.awareNotice == nil)
        #expect(queue.menuLine(at: 15) == notice)

        queue.update(with(queue) { $0.dialOpen = true }, at: 16)
        #expect(queue.statusFigure(at: 16) == notice)
        queue.showStatusFigure(at: 16)
        queue.update(queue.conditions, at: 16)
        #expect(queue.visible?.notice == notice)
        #expect(queue.visible?.form == .expanded)
        #expect(queue.conditions.dialOpen)
        #expect(!queue.conditions.attentionNotices)

        queue.close(at: 17)
        queue.update(with(queue) { $0.dialOpen = false }, at: 18)
        queue.tick(at: 30)
        #expect(queue.visible == nil)
    }

    @Test(arguments: ["locked", "presenting", "hidden", "fullScreen", "dictationActive", "shownByHaloWindow"])
    func openingFromTheStatusFigureDoesNotBypassSuppression(_ blocker: String) {
        let notice = C.h3()
        var queue = restingQueue { $0.attentionNotices = false }
        queue.post(notice, at: 10)
        let blocked = with(queue) {
            $0.dialOpen = true
            $0.locked = blocker == "locked"
            $0.presenting = blocker == "presenting"
            $0.hidden = blocker == "hidden"
            $0.fullScreen = blocker == "fullScreen"
            $0.dictationActive = blocker == "dictationActive"
            $0.shownByHaloWindow = blocker == "shownByHaloWindow" ? [notice.key] : []
        }
        queue.update(blocked, at: 11)
        queue.showStatusFigure(at: 11)
        #expect(queue.visible == nil)

        queue.update(.init(), at: 12)
        queue.showStatusFigure(at: 12)
        #expect(queue.visible?.notice == notice)
        queue.update(blocked, at: 13)
        #expect(queue.visible == nil)
    }

    @Test func anOpenDialIsReplacedByP0AndP1Only() {
        var queue = restingQueue { $0.dialOpen = true }
        queue.post(C.h3(), at: 10)
        queue.post(C.m2(modelID: "a", modelName: "A"), at: 10)
        #expect(queue.visible == nil)
        #expect(queue.statusFigure(at: 10)?.row == .h3)
        queue.post(C.b5(), at: 11)
        #expect(queue.visible?.notice.row == .b5)
        #expect(queue.visible?.form == .expanded)
    }

    // MARK: Lives

    @Test func everyCatalogRowShowsForItsLifeAndKeepsItsHome() {
        for notice in NoticeFixtures.everyNotice() {
            var queue = restingQueue { $0.hidden = notice.row == .c1 }
            queue.post(notice, at: 100)
            #expect(queue.visible?.notice == notice, "\(notice.row)")
            #expect(queue.visible?.deadline == 100 + notice.life, "\(notice.row)")
            let hasNoHome = [.c2, .t1, .personal, .operationResult].contains(notice.row)
            #expect((notice.home == .none) == hasNoHome, "\(notice.row)")
        }
    }

    @Test(arguments: [NoticeQueue.KeepOnScreen.standard, .longer, .untilClosed])
    func hideConfirmationDoesNotWaitBehindABlockerOrReturnAfterExpiry(keep: NoticeQueue.KeepOnScreen) {
        var queue = restingQueue {
            $0.hidden = true
            $0.keepOnScreen = keep
        }
        let confirmation = C.c1(untilRelaunch: false)
        queue.post(C.b1(), at: 10)
        queue.post(confirmation, at: 11)
        #expect(queue.visible?.notice.row == .b1)
        queue.close(at: 12)
        #expect(queue.visible == nil)

        queue.post(confirmation, at: 20)
        let end: TimeInterval = keep == .longer ? 32 : 26
        #expect(queue.visible?.deadline == end)
        queue.tick(at: end)
        #expect(queue.visible == nil)
        queue.update(with(queue) { $0.hidden = false }, at: end + 1)
        queue.showStatusFigure(at: end + 1)
        #expect(queue.visible == nil && queue.menuLine(at: end + 1) == nil)
    }

    @Test func longerDoublesLives() {
        var queue = restingQueue { $0.keepOnScreen = .longer }
        queue.post(C.b1(), at: 10)
        #expect(queue.visible?.deadline == 26)
        queue.close(at: 11)
        queue.post(C.d3(), at: 20)
        #expect(queue.visible?.deadline == 28)
    }

    @Test func untilIClosedThemRemovesP0AndP1Timers() {
        var queue = restingQueue { $0.keepOnScreen = .untilClosed }
        queue.post(C.d1(app: "Mail"), at: 10)
        #expect(queue.visible?.deadline == nil)
        queue.tick(at: 1000)
        #expect(queue.visible?.notice.row == .d1)
        queue.hotkeyDown(at: 1001)
        #expect(queue.visible == nil)
        queue.update(with(queue) { $0.dictationActive = false }, at: 1002)

        // A compact P2 keeps its life; once the user expands it, it stays until closed.
        queue.post(C.h3(), at: 1010)
        #expect(queue.visible?.deadline == 1016)
        queue.expand(at: 1012)
        #expect(queue.visible?.form == .expanded)
        #expect(queue.visible?.deadline == nil)
        queue.tick(at: 5000)
        #expect(queue.visible?.notice.row == .h3)
        queue.close(at: 5001)
        #expect(queue.visible == nil)
    }

    @Test func hoverPausesAndResumesWithAtLeastOneSecond() {
        var queue = restingQueue()
        queue.post(C.d6(), at: 10)
        queue.setHovering(true, at: 15.8)
        queue.tick(at: 30)
        #expect(queue.visible?.notice.row == .d6)
        queue.setHovering(false, at: 30)
        #expect(queue.visible?.deadline == 31)
        queue.post(C.d1(app: "Mail"), at: 32)
        queue.setHovering(true, at: 33)
        queue.setHovering(false, at: 40)
        #expect(queue.visible?.deadline == 45)
    }

    // MARK: Surfaces and special rows

    @Test func oneSurfacePerNotice() {
        var queue = restingQueue()
        queue.post(C.d12(), at: 10)
        #expect(queue.visible?.surface == .notch)
        queue.update(with(queue) { $0.surface = .floatingBar }, at: 11)
        #expect(queue.visible?.surface == .notch)
        queue.tick(at: 17)
        queue.post(C.d12(), at: 20)
        #expect(queue.visible?.surface == .floatingBar)
    }

    @Test func theConfirmationBypassesTheP3LimitAndNeverExpands() {
        var queue = restingQueue()
        queue.post(C.m2(modelID: "a", modelName: "A"), at: 10)
        queue.tick(at: 14)
        queue.post(C.c2(), at: 15)
        #expect(queue.visible?.notice.row == .c2)
        #expect(queue.visible?.deadline == 16.5)
        queue.expand(at: 15.5)
        #expect(queue.visible?.form == .compact)
        queue.tick(at: 16.5)
        queue.post(C.m2(modelID: "b", modelName: "B"), at: 17)
        #expect(queue.visible == nil)
    }

    @Test func theTipShowsAtMostOnceAndNeverWhilePresentingHiddenOrFullScreen() {
        for change in [
            { (c: inout NoticeQueue.Conditions) in c.presenting = true },
            { (c: inout NoticeQueue.Conditions) in c.hidden = true },
            { (c: inout NoticeQueue.Conditions) in c.fullScreen = true },
        ] {
            var queue = restingQueue(change)
            queue.post(C.t1(chord: "\u{2303}\u{21E7}\u{2318}N"), at: 10)
            #expect(queue.visible == nil)
            #expect(queue.menuLine(at: 10) == nil)
            #expect(!queue.tipShown)
        }
        var queue = restingQueue()
        queue.post(C.t1(chord: "\u{2303}\u{21E7}\u{2318}N"), at: 10)
        #expect(queue.visible?.notice.row == .t1)
        #expect(queue.visible?.form == .expanded)
        #expect(queue.tipShown)
        queue.tick(at: 14)
        queue.post(C.t1(chord: "\u{2303}\u{21E7}\u{2318}N"), at: 20)
        #expect(queue.visible == nil)
        var remembered = restingQueue(tipShown: true)
        remembered.post(C.t1(chord: "\u{2303}\u{21E7}\u{2318}N"), at: 10)
        #expect(remembered.visible == nil)
    }

    @Test func aP2NeverExpandsWithoutIntent() {
        var generator = NoticeWalkGenerator(seed: 0x5EED)
        var queue = restingQueue()
        var time: TimeInterval = 0
        let p2 = [C.h1(), C.h2(), C.h3(), C.h4(), C.h5(), C.l1(count: 2)]
        var sawCompactP2 = false
        for _ in 0..<10_000 {
            time += Double(generator.next() % 4000) / 1000
            switch generator.next() % 9 {
            case 0: queue.post(p2[Int(generator.next() % UInt64(p2.count))], at: time)
            case 1: queue.post(C.d12(), at: time)
            case 2: queue.hotkeyDown(at: time)
            case 3: queue.update(with(queue) { $0.dictationActive = false }, at: time)
            case 4: queue.setHovering(generator.next() % 2 == 0, at: time)
            case 5: queue.update(with(queue) { $0.fullScreen.toggle() }, at: time)
            case 6: queue.wake()
            case 7: queue.update(with(queue) { $0.dialOpen.toggle() }, at: time)
            default: queue.tick(at: time, idleSeconds: Double(generator.next() % 30))
            }
            if let shown = queue.visible, shown.notice.tier >= .p2 {
                #expect(shown.form == .compact)
                if shown.notice.tier == .p2 && shown.form == .compact { sawCompactP2 = true }
            }
        }
        #expect(sawCompactP2, "the seeded walk must exercise a visible compact P2")
    }

    @Test func awareShowsTheUnresolvedP2() {
        var queue = restingQueue()
        #expect(queue.awareNotice == nil)
        queue.post(C.h2(), at: 10)
        queue.tick(at: 16)
        #expect(queue.visible == nil)
        #expect(queue.awareNotice?.row == .h2)
        queue.expand(at: 20)
        #expect(queue.visible?.notice.row == .h2)
        #expect(queue.visible?.form == .expanded)
        queue.close(at: 21)
        queue.resolve(key: "health.fn", at: 22)
        #expect(queue.awareNotice == nil)
    }
}

/// SplitMix64, so the random walk is the same on every run.
private struct NoticeWalkGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
