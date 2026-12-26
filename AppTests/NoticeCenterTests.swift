import AppKit
import HaloCore
import HaloModels
import HaloPlatform
import HaloUI
import QuartzCore
import Testing

@testable import Halo

/// `NoticeCenter` and `NoticeMapping` (improve-notch-island D16, tasks 9.1 and 9.2): every action's effect through
/// fakes, the in-place Retry, one notice for both renderers, one announcement each, and the mapping tables.
@MainActor @Suite struct NoticeCenterTests {
    /// Every effect the center runs, in order, and the words a fake inserter pasted.
    @MainActor final class EffectLog {
        var calls: [String] = []
        var adopted: LastTranscript?
        var inserted: [String] = []
        var retryResult: LastTranscript?

        /// The effects that bring Halo forward (Show Halo only unhides the notch and the bar).
        static let activatesHalo: Set<String> = ["openModels", "openDictations"]

        var effects: NoticeCenter.Effects {
            var effects = NoticeCenter.Effects()
            effects.openPane = { [self] in calls.append("openPane \($0.rawValue)") }
            effects.openModels = { [self] in calls.append("openModels") }
            effects.openDictations = { [self] in calls.append("openDictations \($0 ?? "-")") }
            effects.restartSpeech = { [self] in calls.append("restartSpeech") }
            effects.downloadModel = { [self] in calls.append("downloadModel \($0)") }
            effects.quitAndReopen = { [self] in calls.append("quitAndReopen") }
            effects.chooseMicrophone = { [self] in calls.append("chooseMicrophone") }
            effects.pasteLast = { [self] session in
                calls.append("pasteLast")
                if let adopted, adopted.sessionID == session { inserted.append(adopted.text) }
            }
            effects.showHalo = { [self] in calls.append("showHalo") }
            effects.retry = { [self] _ in
                calls.append("retry")
                return retryResult.map { NoticeCenter.RetryResult(words: $0) }
            }
            effects.canFinishRetry = { _ in true }
            effects.adopt = { [self] in
                adopted = $0.words
                return true
            }
            effects.frontmostApp = { "Mail" }
            return effects
        }
    }

    @MainActor final class FakeNoticeBar: NoticeBarSink {
        var notices: [HaloNotice?] = []
        func setNotice(_ notice: NoticeQueue.Shown?) { notices.append(notice?.notice) }
    }

    @MainActor final class FakeToast: NoticeToastSink {
        var shown: NoticeQueue.Shown?

        func setNotice(_ notice: NoticeQueue.Shown?, center: NoticeCenter) { shown = notice }
    }

    @Test func recoveryToastDoesNotExpandTheNotchOrConsumeItsShortcut() throws {
        let log = EffectLog()
        let rig = NotchRig(effects: log.effects)
        let toast = FakeToast()
        rig.notices.toast = toast
        let restingShape = rig.host.committed

        rig.notices.recovered(count: 1, newestID: "recovered-item")
        let shown = try #require(toast.shown)
        #expect(shown.notice.row == .l1)
        #expect(rig.host.committed == restingShape)
        #expect(rig.status.noticeLine == nil)
        #expect(rig.announcements.texts == [shown.notice.announce.text])

        rig.host.showControls()
        #expect(rig.host.pinned)
        #expect(rig.host.committed != restingShape)
        #expect(toast.shown?.presentationID == shown.presentationID)
        #expect(rig.announcements.texts == [shown.notice.announce.text])

        rig.notices.actOnCard(shown.notice, presentationID: shown.presentationID, surface: shown.surface)
        rig.notices.actOnCard(shown.notice, presentationID: shown.presentationID, surface: shown.surface)
        #expect(log.calls == ["openDictations recovered-item"])
        #expect(toast.shown == nil)
    }

    @Test func deletingTheRecoveredItemRevokesOnlyItsToast() throws {
        let log = EffectLog()
        let rig = NotchRig(effects: log.effects, clock: { 10 })
        let toast = FakeToast()
        rig.notices.toast = toast
        let session = UUID()
        rig.notices.recovered(count: 1, newestID: DictationHistory.key(session))
        let shown = try #require(toast.shown)

        let otherSession = UUID()
        rig.notices.dictationEnded(.inserted(.verified), sessionID: otherSession, context: .init())
        rig.notices.dictationsDeleted([otherSession])
        #expect(toast.shown == shown)
        rig.notices.dictationsDeleted([session])
        #expect(toast.shown == nil)
        rig.notices.actOnCard(shown.notice, presentationID: shown.presentationID, surface: shown.surface)
        #expect(log.calls.isEmpty)
    }

    @Test(arguments: [false, true])
    func deletingTheKeptDictationWithdrawsItsRefusal(deleteWhilePresenting: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let helpers = DictationsModelTests()
        let session = try await helpers.dictate(fixture.store, "kept words", minutesAgo: 5)
        let other = try await helpers.dictate(fixture.store, "other words", minutesAgo: 1)
        let id = DictationHistory.key(session)
        let rig = NotchRig(clock: { 10 })
        let toast = FakeToast()
        rig.notices.toast = toast
        rig.update { $0.hide = .hiddenWhilePresenting }
        let model = await helpers.makeModel(
            FailingStore(fixture.store), speech: ScriptedSpeech([]).transcriber,
            postLibraryOutcome: { rig.notices.post(NoticeCatalog.library($0)) })
        #expect(await model.delete(id: id) == .failed)
        #expect(toast.shown == nil)

        let onCommit: DictationDeleteCommit = {
            AppDelegate.revokeDeletedDictations($0, recent: nil, notices: rig.notices)
        }
        rig.notices.dictationEnded(.inserted(.verified), sessionID: other, context: .init())
        try await fixture.store.deleteDictation(id: DictationHistory.key(other), onCommit: onCommit)
        let message = "Couldn't delete this dictation The dictation was kept."
        if !deleteWhilePresenting {
            rig.update { $0.hide = .shown }
            #expect(toast.shown?.notice.announce.text == message)
        }
        try await fixture.store.deleteDictation(id: id, onCommit: onCommit)
        rig.update { $0.hide = .shown }
        #expect(toast.shown?.notice.row == .c2)
        #expect(
            rig.announcements.texts
                == ["Halo hidden while presenting"] + (deleteWhilePresenting ? [] : [message]) + ["Halo showing again"])
    }

    @Test(arguments: [false, true])
    func pasteToastHasNoDuplicateMenuOrNotchAction(presenting: Bool) throws {
        let log = EffectLog()
        let rig = NotchRig(effects: log.effects, clock: { 10 })
        let toast = FakeToast()
        rig.notices.toast = toast
        if presenting { rig.update { $0.hide = .hiddenWhilePresenting } }

        let outcome = DictationOutcome.failed(.copiedInstead(.couldNotType, appName: "Notes"))
        rig.notices.dictationEnded(outcome, sessionID: Self.session, context: .init())
        if presenting {
            #expect(toast.shown == nil)
            rig.update { $0.hide = .shown }
        } else {
            let shown = try #require(toast.shown)
            rig.notices.actOnCard(shown.notice, presentationID: shown.presentationID, surface: shown.surface)
        }

        let held = try #require(rig.notices.queue.menuLine(at: 10))
        rig.notices.actOnMenuLine(held, openHome: false)
        #expect(log.calls == (presenting ? [] : ["pasteLast"]))
        #expect(rig.status.noticeLine == nil)

        rig.host.showControls()
        guard case .dial(let dial)? = rig.canvas.commits.last?.content.body else {
            Issue.record("the notch controls did not open")
            return
        }
        if case .notice? = dial.statusFigure { Issue.record("the dial displayed a duplicate notice") }
    }

    @Test func interactionCannotPauseAnExpiredToastOrRestoreItsAction() throws {
        final class Clock { var now: TimeInterval = 10 }
        let clock = Clock()
        let effects = EffectLog()
        let rig = NotchRig(effects: effects.effects, clock: { clock.now })
        let toast = FakeToast()
        rig.notices.toast = toast
        rig.notices.post(NoticeCatalog.b1())
        let shown = try #require(toast.shown)
        let deadline = try #require(shown.deadline)
        let id = shown.presentationID

        clock.now = deadline - 1
        rig.notices.setToastInteraction(true, presentationID: id)
        #expect(toast.shown?.deadline == nil)
        #expect(toast.shown?.pausedRemaining == 1)
        clock.now = deadline + 1
        rig.notices.setToastInteraction(false, presentationID: id)
        let resumedDeadline = try #require(toast.shown?.deadline)
        #expect(resumedDeadline > clock.now)

        // The injected clock can pass the deadline before the scheduled timer handles it.
        clock.now = resumedDeadline + 1
        rig.notices.setToastInteraction(true, presentationID: id)
        #expect(toast.shown?.deadline == resumedDeadline)
        rig.notices.actOnCard(shown.notice, presentationID: id, surface: shown.surface)
        #expect(effects.calls.isEmpty)
    }

    @Test func overdueToastAdvancesTheQueueWhenTheTimerStarts() async throws {
        let clock = TestClock()
        let start = clock.now
        let suite = "HaloTests.OverdueToast.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var announcements: [HaloNotice.Announcement] = []
        let center = NoticeCenter(
            .init(
                clock: {
                    let parts = start.duration(to: clock.now).components
                    return 10 + Double(parts.seconds) + Double(parts.attoseconds) / 1e18
                },
                announce: { announcements.append($0) }, idleSeconds: { 0 },
                sleep: { try await clock.sleep(for: $0) }, defaults: defaults))
        let toast = FakeToast()
        center.toast = toast
        let first = NoticeCatalog.b1()
        let next = NoticeCatalog.d12()
        defer {
            center.resolve(key: next.key)
            center.resolve(key: first.key)
        }
        center.post(first)
        center.post(next)
        try #require(toast.shown?.notice == first)

        // Move past the first expiry before the main actor can start the queued timer.
        clock.advance(by: .seconds(first.life + 1))
        try #require(await eventually { toast.shown?.notice == next })

        #expect(announcements == [first.announce, next.announce])
    }

    @Test(arguments: [false, true])
    func personalToastOnlyRunsItsLiveActionOnce(confirmation: Bool) throws {
        let rig = NotchRig(clock: { 10 })
        let toast = FakeToast()
        rig.notices.toast = toast
        let term = "Private project name"
        let kind: PersonalNotice.Kind =
            confirmation ? .teachHaloConfirm(text: term) : .learned(term: term, alias: "private alias")
        var actionCount = 0
        rig.notices.postPersonal(
            .init(kind) {
                #expect(toast.shown == nil)
                actionCount += 1
            })

        let shown = try #require(toast.shown)
        #expect(shown.notice.action?.verb == kind.actionTitle)
        #expect(rig.notices.personalNotice(for: shown.notice)?.notice == kind)
        #expect(!shown.notice.accessibilityTitle.contains(term))
        #expect(rig.announcements.texts == [shown.notice.announce.text])
        #expect(!shown.notice.announce.text.contains(term))

        rig.notices.actOnMenuLine(shown.notice, openHome: false)
        #expect(actionCount == 0)
        rig.notices.actOnCard(shown.notice, presentationID: shown.presentationID, surface: shown.surface)
        rig.notices.actOnCard(shown.notice, presentationID: shown.presentationID, surface: shown.surface)
        #expect(actionCount == 1)
        #expect(rig.notices.personalNotice(for: shown.notice) == nil)
        #expect(rig.notices.queue.menuLine(at: 10) == nil)
        #expect(rig.notices.queue.statusFigure(at: 10) == nil)
        #expect(rig.status.noticeLine == nil)
    }

    @Test func replacingAHoveredPersonalToastGivesTheNewActionItsFullLifetime() throws {
        final class Clock { var now: TimeInterval = 10 }
        let clock = Clock()
        let rig = NotchRig(clock: { clock.now })
        let toast = FakeToast()
        rig.notices.toast = toast
        rig.notices.postPersonal(.init(.teachHaloConfirm(text: "First selection")) {})
        let first = try #require(toast.shown)
        clock.now = try #require(first.deadline) - 0.25
        rig.notices.setToastInteraction(true, presentationID: first.presentationID)
        #expect(toast.shown?.pausedRemaining != nil)

        rig.notices.postPersonal(.init(.teachHaloConfirm(text: "Second selection")) {})
        let second = try #require(toast.shown)
        #expect(second.presentationID != first.presentationID)
        #expect(second.pausedRemaining == nil)
        #expect(second.deadline == clock.now + second.notice.life)
    }

    @Test func onlyTheLatestQueuedPersonalToastMountsAfterABlockerCloses() throws {
        let rig = NotchRig(clock: { 10 })
        let toast = FakeToast()
        rig.notices.toast = toast
        rig.notices.post(NoticeCatalog.b1())
        var added: [String] = []
        rig.notices.postPersonal(.init(.teachHaloConfirm(text: "Old selection")) { added.append("old") })
        rig.notices.postPersonal(.init(.teachHaloConfirm(text: "New selection")) { added.append("new") })
        #expect(toast.shown?.notice.row == .b1)

        rig.notices.close()
        let shown = try #require(toast.shown)
        #expect(rig.notices.personalNotice(for: shown.notice)?.notice == .teachHaloConfirm(text: "New selection"))
        rig.notices.actOnCard(shown.notice, presentationID: shown.presentationID, surface: shown.surface)
        #expect(added == ["new"])
    }

    // MARK: Toast cue (add-app-notification-toasts D9)

    @Test func toastCuesTheNotchOnceAndOnlyWhileItDrawsAShape() throws {
        let rig = NotchRig(clock: { 10 })
        let toast = FakeToast()
        rig.notices.toast = toast

        // At rest the notch draws nothing beside the housing, so there is nothing to cue.
        rig.notices.recovered(count: 1, newestID: "at-rest")
        #expect(toast.shown != nil)
        #expect(rig.canvas.toastCues.isEmpty)
        rig.notices.close()

        rig.host.showControls()
        let open = try #require(rig.host.committed)
        let target = rig.canvas.commits.last?.target
        rig.notices.postToast(.init(key: "test.first", title: "Answer ready"))
        let first = try #require(toast.shown)
        #expect(rig.canvas.toastCues == [false])
        // The cue changes no shape and adds no notice content to the notch.
        #expect(rig.host.committed == open)
        #expect(rig.canvas.commits.last?.target == target)
        #expect(
            rig.canvas.commits.last?.content.body
                == rig.canvas.commits.first(where: { $0.target == target })?.content.body)

        // Later frames of the same toast do not cue again.
        rig.update { $0.increaseContrast = true }
        #expect(toast.shown?.presentationID == first.presentationID)
        #expect(rig.canvas.toastCues == [false])

        // A replacement is a new toast: one more cue, in Increase Contrast's stroke.
        rig.notices.postToast(.init(key: "test.first", title: "Answer ready"))
        #expect(toast.shown?.presentationID != first.presentationID)
        #expect(rig.canvas.toastCues == [false, true])

        // Hide While Presenting draws no notch and no toast, so nothing cues.
        rig.notices.close()
        rig.update { $0.hide = .hiddenWhilePresenting }
        rig.notices.postToast(.init(key: "test.second", title: "Answer ready"))
        #expect(toast.shown == nil)
        #expect(rig.canvas.toastCues == [false, true])
    }

    // MARK: Feature toasts (the presenter API for Ask and meetings)

    @Test func featureToastRunsOneOfItsLiveActionsOnce() throws {
        let rig = NotchRig(clock: { 10 })
        let toast = FakeToast()
        rig.notices.toast = toast
        var ran: [String] = []
        #expect(
            rig.notices.postToast(
                .init(
                    key: "meeting.stop.1", title: "Recording stopped", detail: "Your Mac went to sleep.",
                    role: .warning, life: 30,
                    primary: .init("Resume") {
                        ran.append("resume")
                        return true
                    },
                    secondary: .init("Delete", hint: "Move this meeting to Trash.") {
                        ran.append("delete")
                        return true
                    })))
        let shown = try #require(toast.shown)
        #expect(shown.notice.key == "feature.meeting.stop.1")
        #expect(shown.notice.action?.verb == "Resume")
        #expect(shown.notice.life == 30)
        #expect(rig.notices.featureToast(for: shown.notice)?.secondary?.title == "Delete")
        #expect(rig.announcements.texts == ["Recording stopped Your Mac went to sleep."])

        // Menu and stale paths never reach a feature's action.
        rig.notices.act(on: shown.notice)
        rig.notices.actOnMenuLine(shown.notice, openHome: false)
        rig.notices.actOnFeature(shown.notice, secondary: true, presentationID: UUID(), surface: shown.surface)
        #expect(ran.isEmpty)

        rig.notices.actOnFeature(
            shown.notice, secondary: true, presentationID: shown.presentationID, surface: shown.surface)
        rig.notices.actOnCard(shown.notice, presentationID: shown.presentationID, surface: shown.surface)
        rig.notices.actOnFeature(
            shown.notice, secondary: true, presentationID: shown.presentationID, surface: shown.surface)
        #expect(ran == ["delete"])
        #expect(toast.shown == nil)
        #expect(rig.notices.featureToast(for: shown.notice) == nil)
        #expect(rig.status.noticeLine == nil)
    }

    @Test func refusedFeatureActionKeepsTheToastForAnotherTry() throws {
        let rig = NotchRig(clock: { 10 })
        let toast = FakeToast()
        rig.notices.toast = toast
        @MainActor final class Gate { var allowed = false }
        let gate = Gate()
        var opened = 0
        rig.notices.postToast(
            .init(
                key: "ask.answer.thread", title: "Answer ready",
                primary: .init("Open") {
                    guard gate.allowed else { return false }
                    opened += 1
                    return true
                }))
        let shown = try #require(toast.shown)
        rig.notices.actOnCard(shown.notice, presentationID: shown.presentationID, surface: shown.surface)
        #expect(opened == 0)
        #expect(toast.shown == shown)
        gate.allowed = true
        rig.notices.actOnCard(shown.notice, presentationID: shown.presentationID, surface: shown.surface)
        rig.notices.actOnCard(shown.notice, presentationID: shown.presentationID, surface: shown.surface)
        #expect(opened == 1)
        #expect(toast.shown == nil)
    }

    @Test func actionThatPostsItsSuccessorLeavesTheSuccessorShowing() throws {
        let rig = NotchRig(clock: { 10 })
        let toast = FakeToast()
        rig.notices.toast = toast
        rig.notices.postToast(
            .init(
                key: "meeting.stop.1", title: "Recording stopped",
                primary: .init("Resume") {
                    rig.notices.postToast(.init(key: "meeting.stop.1", title: "Couldn't resume"))
                    return true
                }))
        let shown = try #require(toast.shown)
        rig.notices.actOnCard(shown.notice, presentationID: shown.presentationID, surface: shown.surface)
        let successor = try #require(toast.shown)
        #expect(successor.presentationID != shown.presentationID)
        #expect(successor.notice.title == "Couldn't resume")
        #expect(successor.notice.action == nil)
    }

    enum FeatureToastChange: CaseIterable {
        case replaced, retired, expired, dismissed, presenting
    }

    @Test(arguments: FeatureToastChange.allCases)
    func staleFeatureToastCannotRunItsActions(change: FeatureToastChange) throws {
        final class Clock { var now: TimeInterval = 10 }
        let clock = Clock()
        let rig = NotchRig(clock: { clock.now })
        let toast = FakeToast()
        rig.notices.toast = toast
        var ran = 0
        let action = NoticeCenter.FeatureToast.Action("Open") {
            ran += 1
            return true
        }
        rig.notices.postToast(.init(key: "meeting.recovered", title: "Recovered 1 meeting.", primary: action))
        let shown = try #require(toast.shown)

        switch change {
        case .replaced:
            rig.notices.postToast(.init(key: "meeting.recovered", title: "Recovered 2 meetings."))
            #expect(toast.shown?.presentationID != shown.presentationID)
        case .retired:
            rig.notices.retireToast(key: "meeting.recovered")
            rig.notices.retireToast(key: "meeting.recovered")
            #expect(toast.shown == nil)
        case .expired:
            clock.now = try #require(shown.deadline)
        case .dismissed:
            rig.notices.closeCard(presentationID: shown.presentationID, surface: shown.surface)
            #expect(toast.shown == nil)
        case .presenting:
            rig.update { $0.hide = .hiddenWhilePresenting }
            #expect(toast.shown == nil)
        }

        rig.notices.actOnCard(shown.notice, presentationID: shown.presentationID, surface: shown.surface)
        rig.notices.actOnFeature(
            shown.notice, secondary: false, presentationID: shown.presentationID, surface: shown.surface)
        #expect(ran == 0)
        #expect(rig.notices.featureToast(for: shown.notice) == nil)
    }

    @Test func featureToastWaitsOutPresentingAndAnnouncesOnce() throws {
        let rig = NotchRig(clock: { 10 })
        let toast = FakeToast()
        rig.notices.toast = toast
        rig.update { $0.hide = .hiddenWhilePresenting }
        rig.announcements.texts = []
        rig.notices.postToast(.init(key: "ask.answer", title: "Answer ready", tier: .p1))
        #expect(toast.shown == nil)
        #expect(rig.announcements.texts.isEmpty)

        rig.update { $0.hide = .shown }
        let shown = try #require(toast.shown)
        #expect(shown.notice.title == "Answer ready")
        #expect(rig.announcements.texts.filter { $0 == "Answer ready" }.count == 1)
    }

    /// The one announcement is the feature's own sentence when it has one, and a dictation in between does not repeat
    /// it (add-notch-meetings D10).
    @Test func aFeaturesOwnSentenceIsSpokenOnce() throws {
        final class Clock { var now: TimeInterval = 10 }
        let clock = Clock()
        let rig = NotchRig(clock: { clock.now })
        let toast = FakeToast()
        rig.notices.toast = toast
        rig.notices.postToast(
            .init(key: "meeting.offer", title: "Zoom is using your mic.", life: 20, announcement: "Say it like this."))
        #expect(rig.announcements.texts == ["Say it like this."])
        clock.now = 28
        rig.host.hotkey(modelCold: false, microphoneReady: true, appName: "Notes")
        let session = UUID()
        rig.update { $0.state = .listening(.pushToTalk, sessionID: session) }
        #expect(toast.shown == nil)
        rig.update { $0.state = .idle }
        #expect(toast.shown?.notice.title == "Zoom is using your mic.")
        #expect(toast.shown?.deadline == 48, "its full time again")
        #expect(rig.announcements.texts.filter { $0 == "Say it like this." }.count == 1)
    }

    @Test func noPresenterMeansNoFeatureToast() {
        let rig = NotchRig(clock: { 10 })
        #expect(!rig.notices.postToast(.init(key: "ask.answer", title: "Answer ready")))
        #expect(rig.notices.queue.visible == nil)
    }

    enum PersonalToastChange: CaseIterable {
        case replaced, expired, dismissed, presenting, locked
    }

    @Test(arguments: PersonalToastChange.allCases)
    func stalePersonalToastCannotRunOrReplayItsAction(change: PersonalToastChange) throws {
        final class Clock { var now: TimeInterval = 10 }
        let clock = Clock()
        let rig = NotchRig(clock: { clock.now })
        let toast = FakeToast()
        rig.notices.toast = toast
        var actionCount = 0
        rig.notices.postPersonal(.init(.teachHaloConfirm(text: "Private selection")) { actionCount += 1 })
        let shown = try #require(toast.shown)

        switch change {
        case .replaced:
            rig.notices.postPersonal(.init(.teachHaloConfirm(text: "Updated selection")))
            #expect(toast.shown?.presentationID != shown.presentationID)
        case .expired:
            clock.now = try #require(shown.deadline)
        case .dismissed:
            rig.notices.closeCard(presentationID: shown.presentationID, surface: shown.surface)
            #expect(toast.shown == nil)
        case .presenting:
            rig.update { $0.hide = .hiddenWhilePresenting }
            #expect(toast.shown == nil)
        case .locked:
            rig.update { $0.locked = true }
            #expect(toast.shown == nil)
        }

        let current = toast.shown
        rig.notices.actOnCard(shown.notice, presentationID: shown.presentationID, surface: shown.surface)
        rig.notices.actOnMenuLine(shown.notice, openHome: false)
        #expect(actionCount == 0)
        #expect(toast.shown == current)
        #expect(rig.notices.personalNotice(for: shown.notice) == nil)
        #expect(rig.notices.queue.menuLine(at: clock.now) == nil)
        #expect(rig.notices.queue.statusFigure(at: clock.now) == nil)
        #expect(rig.status.noticeLine == nil)
    }

    private static let session = UUID()

    /// The visible notice's action button, as the dial sends it.
    private static func chooseAction(_ rig: NotchRig) {
        guard let action = rig.canvas.commits.last?.content.noticeSlots[6]?.action else {
            Issue.record("no visible notice with an action")
            return
        }
        rig.host.perform(action)
    }
    private static let ultra = ModelRegistry.parakeetUltra.id
    private static let cleanup = ModelRegistry.s1MiniQ4KM.id

    // MARK: Actions (task 9.2)

    /// Every catalog row with an action, and the effect it must run.
    private static var actionRows: [(HaloNotice, String)] {
        let key = DictationHistory.key(session)
        return [
            (NoticeCatalog.b1(), "openPane microphone"),
            (NoticeCatalog.b2(device: "USB Microphone"), "chooseMicrophone"),
            (NoticeCatalog.b4(modelName: "Parakeet Ultra", percent: 62), "openModels"),
            (NoticeCatalog.b5(), "restartSpeech"),
            (NoticeCatalog.d1(app: "Notes"), "pasteLast"),
            (NoticeCatalog.d2(), "openDictations \(key)"),
            (NoticeCatalog.d4(), "openPane typing"),
            (NoticeCatalog.d5(app: "Figma"), "openPane typing"),
            (NoticeCatalog.d6(), "pasteLast"),
            (NoticeCatalog.d7(), "pasteLast"),
            (NoticeCatalog.d8(), "pasteLast"),
            (NoticeCatalog.d10(retried: true), "openDictations \(key)"),
            (NoticeCatalog.d12(), "chooseMicrophone"),
            (NoticeCatalog.d13(app: "Mail"), "pasteLast"),
            (NoticeCatalog.c1(untilRelaunch: false), "showHalo"),
            (NoticeCatalog.h1(), "openPane microphone"),
            (NoticeCatalog.h2(), "openPane inputMonitoring"),
            (NoticeCatalog.h3(), "openPane typing"),
            (NoticeCatalog.h4(), "quitAndReopen"),
            (NoticeCatalog.h5(), "openDictations -"),
            (NoticeCatalog.l1(count: 2), "openDictations newest"),
        ]
    }

    @Test func everyRowsActionRunsItsEffect() async {
        for (var notice, expected) in Self.actionRows {
            let log = EffectLog()
            let rig = NotchRig(effects: log.effects)
            // The dictation an Open selects: the transcription that failed (D10) and the newest recovered one.
            rig.notices.dictationEnded(
                .failed(.transcriptionFailed), sessionID: Self.session, context: .init(audioKept: true))
            if notice.action?.effect == .pasteLast || notice.action?.effect == .openLastDictation {
                notice.sourceSessionID = Self.session
            }
            rig.notices.recovered(count: 2, newestID: "newest")
            rig.notices.act(on: notice)
            #expect(log.calls == [expected], "row \(notice.row.rawValue)")
            // Only an action that says it activates Halo runs an effect that brings Halo forward.
            let activates = log.calls.contains { call in
                if #available(macOS 27.3, *), call == "openPane typing" { return true }
                return EffectLog.activatesHalo.contains(String(call.split(separator: " ")[0]))
            }
            #expect(activates == (notice.action?.activates == .halo), "row \(notice.row.rawValue)")
            if notice.action?.activates == .systemSettings {
                #expect(log.calls.first?.hasPrefix("openPane") == true)
            }
        }
    }

    @Test func rowsWithoutAnActionRunNothing() {
        let log = EffectLog()
        let rig = NotchRig(effects: log.effects)
        let rows = [
            NoticeCatalog.d3(), NoticeCatalog.d9(), NoticeCatalog.d11(), NoticeCatalog.t1(chord: "⌃⇧⌘N"),
            NoticeCatalog.m2(modelID: Self.ultra, modelName: "Parakeet Ultra"), NoticeCatalog.m6(count: 2),
            NoticeCatalog.c2(),
        ]
        for notice in rows { rig.notices.act(on: notice) }
        #expect(log.calls.isEmpty)
    }

    @Test func choosingTheVisibleNoticesActionClosesIt() {
        let log = EffectLog()
        let rig = NotchRig(effects: log.effects)
        rig.notices.dictationEnded(
            .failed(.copiedInstead(.couldNotType, appName: "Notes")), sessionID: Self.session, context: .init())
        #expect(rig.host.queue.visible?.notice.row == .d1)
        Self.chooseAction(rig)
        #expect(log.calls == ["pasteLast"])
        #expect(rig.host.queue.visible == nil)
    }

    enum CardChange: CaseIterable {
        case dismissed, presenting, locked, replaced, expired, movedToBar, reopened
    }

    @Test(arguments: CardChange.allCases)
    func retainedNotchPasteRequiresTheCurrentCard(change: CardChange) throws {
        final class Clock { var now: TimeInterval = 10 }
        let clock = Clock()
        let log = EffectLog()
        let rig = NotchRig(effects: log.effects, clock: { clock.now })
        let outcome = DictationOutcome.failed(.copiedInstead(.couldNotType, appName: "Notes"))
        rig.notices.dictationEnded(outcome, sessionID: Self.session, context: .init())
        let shown = try #require(rig.notices.queue.visible)
        let retained = try #require(rig.canvas.commits.last?.content.noticeSlots[6]?.action)
        let close = try #require(rig.canvas.commits.last?.content.noticeSlots[7]?.action)
        let dispatch = try #require(rig.canvas.actions?.perform)

        switch change {
        case .dismissed: dispatch(close)
        case .presenting: rig.update { $0.hide = .hiddenWhilePresenting }
        case .locked: rig.update { $0.locked = true }
        case .replaced:
            var replacement = NoticeCatalog.d1(app: "Mail")
            replacement.sourceSessionID = Self.session
            rig.notices.post(replacement)
            try #require(rig.notices.queue.visible?.notice == replacement)
        case .expired: clock.now = try #require(shown.deadline)
        case .movedToBar:
            rig.update {
                $0.surface = .floatingBar
                $0.metrics = nil
            }
            try #require(rig.notices.queue.visible?.surface == .floatingBar)
        case .reopened:
            dispatch(close)
            rig.notices.post(shown.notice)
            try #require(rig.notices.queue.visible?.notice == shown.notice)
        }

        let current = rig.notices.queue.visible
        dispatch(retained)
        #expect(log.calls.isEmpty)
        #expect(rig.notices.queue.visible == current)

        switch change {
        case .dismissed:
            let menuNotice = try #require(rig.notices.queue.menuLine(at: clock.now))
            rig.notices.actOnMenuLine(menuNotice, openHome: false)
            #expect(log.calls == ["pasteLast"])
        case .replaced, .reopened:
            let action = try #require(rig.canvas.commits.last?.content.noticeSlots[6]?.action)
            dispatch(action)
            #expect(log.calls == ["pasteLast"])
            #expect(rig.notices.queue.visible == nil)
        default: break
        }
    }

    @Test func anUnseenPasteNoticeDoesNotPasteTheNextDictation() throws {
        let log = EffectLog()
        let rig = NotchRig(effects: log.effects, clock: { 10 })
        let outcome = DictationOutcome.failed(.copiedInstead(.couldNotType, appName: "Notes"))
        rig.notices.dictationEnded(outcome, sessionID: Self.session, context: .init())
        let old = try #require(rig.notices.queue.visible?.notice)
        let oldAction = try #require(rig.canvas.commits.last?.content.noticeSlots[6]?.action)
        rig.notices.hotkeyDown()
        #expect(rig.notices.queue.statusFigure(at: 10) == old)

        let next = UUID()
        log.adopted = LastTranscript(text: "New words.", language: .en, time: Date(), cancelled: false, sessionID: next)
        rig.notices.dictationEnded(.inserted(.verified), sessionID: next, context: .init())
        #expect(rig.notices.queue.statusFigure(at: 10) == nil)
        #expect(rig.notices.queue.menuLine(at: 10) == nil)
        rig.host.perform(oldAction)
        #expect(log.calls.isEmpty)
        #expect(log.inserted.isEmpty)
    }

    @Test func savedNoticeOpensOnlyItsOwnDictation() throws {
        let log = EffectLog()
        let rig = NotchRig(effects: log.effects)
        let outcome = DictationOutcome.failed(.copiedInstead(.noTextField, appName: "Notes"))
        rig.notices.dictationEnded(outcome, sessionID: Self.session, context: .init(saved: true))
        let oldAction = try #require(rig.canvas.commits.last?.content.noticeSlots[6]?.action)

        let next = UUID()
        rig.notices.dictationEnded(outcome, sessionID: next, context: .init(saved: true))
        rig.host.perform(oldAction)
        #expect(!log.calls.contains("openDictations \(DictationHistory.key(next))"))
        log.calls.removeAll()
        Self.chooseAction(rig)
        #expect(log.calls == ["openDictations \(DictationHistory.key(next))"])
    }

    @Test func retrySucceedsInPlaceAndPasteInsertsTheNewWords() async throws {
        let log = EffectLog()
        let words = LastTranscript(
            text: "Retried words.", language: .en, time: Date(), cancelled: false, sessionID: Self.session)
        log.retryResult = words
        let rig = NotchRig(effects: log.effects)
        rig.notices.dictationEnded(
            .failed(.transcriptionFailed), sessionID: Self.session, context: .init(audioKept: true))
        let d10 = rig.host.queue.visible?.notice
        #expect(d10?.row == .d10)
        #expect(d10?.action?.effect == .retryTranscription)
        #expect(d10?.action?.activates == HaloNotice.Action.Activation.none)
        Self.chooseAction(rig)
        #expect(await eventually { rig.host.queue.visible?.notice.row == .d13 })
        let d13 = rig.host.queue.visible?.notice
        let retriedAction = try #require(rig.canvas.commits.last?.content.noticeSlots[6]?.action)
        #expect(d13?.action?.verb == "Paste into Mail")
        #expect(log.adopted == words)
        #expect(!log.calls.contains { EffectLog.activatesHalo.contains(String($0.split(separator: " ")[0])) })
        Self.chooseAction(rig)
        #expect(log.inserted == ["Retried words."])
        #expect(log.calls == ["retry", "pasteLast"])
        #expect(d13?.sourceSessionID == Self.session)

        let next = UUID()
        log.adopted = LastTranscript(text: "New words.", language: .en, time: Date(), cancelled: false, sessionID: next)
        rig.notices.dictationEnded(.inserted(.verified), sessionID: next, context: .init())
        rig.host.perform(retriedAction)
        #expect(log.calls == ["retry", "pasteLast"])
        #expect(log.inserted == ["Retried words."])
    }

    @Test func retryFailureOffersOpenInDictations() async {
        let log = EffectLog()
        let rig = NotchRig(effects: log.effects)
        rig.notices.dictationEnded(
            .failed(.transcriptionFailed), sessionID: Self.session, context: .init(audioKept: true))
        Self.chooseAction(rig)
        #expect(await eventually { rig.host.queue.visible?.notice.action?.effect == .openLastDictation })
        var failedNotice = NoticeCatalog.d10(retried: true)
        failedNotice.sourceSessionID = Self.session
        #expect(rig.host.queue.visible?.notice == failedNotice)
        #expect(log.adopted == nil)
        Self.chooseAction(rig)
        #expect(log.calls == ["retry", "openDictations \(DictationHistory.key(Self.session))"])
    }

    @MainActor private final class HeldRetry {
        var canFinish = true
        var continuation: CheckedContinuation<LastTranscript?, Never>?
        private var completion: Result<LastTranscript?, Never>?

        func finish(_ words: LastTranscript?) {
            if let continuation {
                self.continuation = nil
                continuation.resume(returning: words)
            } else {
                completion = .success(words)
            }
        }

        func run() async -> NoticeCenter.RetryResult? {
            let words: LastTranscript?
            if case .success(let ready) = completion {
                words = ready
            } else {
                words = await withCheckedContinuation { continuation = $0 }
            }
            return words.map { NoticeCenter.RetryResult(words: $0) }
        }
    }

    @Test func aSecondRetryForTheSameSessionDoesNotStartWhileTheFirstIsHeld() async {
        let held = HeldRetry()
        let log = EffectLog()
        var effects = log.effects
        effects.retry = { _ in
            log.calls.append("retry")
            guard log.calls.count == 1 else { return nil }
            return await held.run()
        }
        let rig = NotchRig(effects: effects)
        rig.notices.dictationEnded(
            .failed(.transcriptionFailed), sessionID: Self.session, context: .init(audioKept: true))
        rig.notices.close()
        let pending = Task { await rig.notices.retry(session: Self.session) }
        #expect(await eventually { held.continuation != nil })
        await rig.notices.retry(session: Self.session)
        #expect(log.calls == ["retry"])
        #expect(rig.notices.queue.visible == nil)

        let words = LastTranscript(
            text: "Retried words.", language: .en, time: Date(), cancelled: false, sessionID: Self.session)
        held.finish(words)
        await pending.value
        #expect(log.adopted == words)
        #expect(rig.notices.queue.visible?.notice.row == .d13)
    }

    @Test(arguments: [true, false]) func retryDoesNotPostWhenTheControllerRefusesCompletion(succeeds: Bool) async {
        let held = HeldRetry()
        let log = EffectLog()
        var effects = log.effects
        effects.retry = { _ in await held.run() }
        effects.canFinishRetry = { _ in held.canFinish }
        effects.adopt = { _ in false }
        let rig = NotchRig(effects: effects, clock: { 10 })
        rig.notices.dictationEnded(
            .failed(.transcriptionFailed), sessionID: Self.session, context: .init(audioKept: true))
        rig.notices.close()
        let retry = Task { await rig.notices.retry(session: Self.session) }
        #expect(await eventually { held.continuation != nil })
        // A failure can finish before the renderer sees the new capture. A success also needs an adoption receipt.
        held.canFinish = succeeds
        let words = LastTranscript(
            text: "Retried words.", language: .en, time: Date(), cancelled: false, sessionID: Self.session)
        held.finish(succeeds ? words : nil)
        await retry.value

        #expect(log.adopted == nil)
        #expect(rig.notices.queue.visible == nil)
        #expect(rig.notices.queue.menuLine(at: 10)?.row != .d13)
        #expect(rig.notices.queue.menuLine(at: 10)?.action?.effect != .openLastDictation)
        #expect(rig.announcements.texts == [NoticeCatalog.d10(retried: false).announce.text])
    }

    @Test(arguments: [true, false]) func retryCannotReplaceANewerFailure(succeeds: Bool) async {
        let held = HeldRetry()
        let log = EffectLog()
        var effects = log.effects
        effects.retry = { _ in await held.run() }
        let rig = NotchRig(effects: effects)
        let failure = DictationOutcome.failed(.transcriptionFailed)
        rig.notices.dictationEnded(
            failure, sessionID: Self.session, context: .init(audioKept: true))
        rig.notices.close()
        let retry = Task { await rig.notices.retry(session: Self.session) }
        #expect(await eventually { held.continuation != nil })
        let next = UUID()
        rig.notices.dictationEnded(failure, sessionID: next, context: .init(audioKept: true))
        let newer = rig.notices.queue.visible?.notice
        let words = LastTranscript(
            text: "Late.", language: .en, time: Date(), cancelled: false, sessionID: Self.session)
        held.finish(succeeds ? words : nil)
        await retry.value

        #expect(newer?.sourceSessionID == next)
        #expect(newer?.action?.effect == .retryTranscription)
        #expect(log.adopted == nil)
        #expect(rig.notices.queue.visible?.notice == newer)
    }

    // MARK: Hotkey, renderers and announcements (task 9.1)

    @MainActor private final class DeadlineInput {
        var lastInput: TimeInterval = 0
        var samples: [TimeInterval] = []
    }

    @Test(arguments: [false, true])
    func noticeDeadlineDistinguishesIdleFromActiveBeforeTheNextPoll(wasIdle: Bool) async throws {
        let clock = TestClock()
        let start = clock.now
        let suite = "HaloTests.NoticeDeadline.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var announcements: [HaloNotice.Announcement] = []

        let now: @MainActor () -> TimeInterval = {
            let parts = start.duration(to: clock.now).components
            return 10 + Double(parts.seconds) + Double(parts.attoseconds) / 1e18
        }
        let input = DeadlineInput()
        let center = NoticeCenter(
            .init(
                clock: now, announce: { announcements.append($0) },
                idleSeconds: {
                    input.samples.append(now())
                    return now() - input.lastInput
                },
                sleep: { try await clock.sleep(for: $0) }, defaults: defaults))
        let notice = NoticeCatalog.h1()
        defer { center.resolve(key: notice.key) }
        center.post(notice)
        #expect(center.queue.visible?.notice == notice)
        try #require(await eventually { clock.sleepers == 2 })

        clock.advance(by: .milliseconds(5_500))
        try #require(await eventually { input.samples == [15.5] && clock.sleepers == 2 })
        // Input since the previous poll must count even when the deadline fires first.
        if !wasIdle { input.lastInput = now() }
        clock.advance(by: .milliseconds(500))
        try #require(await eventually { center.queue.visible == nil })
        #expect(input.samples == [15.5, 16])
        #expect(center.queue.needsIdlePolling == wasIdle)
        #expect(announcements == [notice.announce])

        clock.advance(by: .milliseconds(250))
        input.lastInput = now()
        clock.advance(by: .milliseconds(250))
        if wasIdle {
            try #require(await eventually { center.queue.visible?.notice == notice })
            #expect(announcements == [notice.announce, notice.announce])
            center.close()
        }
        center.post(notice)
        #expect(center.queue.visible == nil)
        #expect(!center.queue.needsIdlePolling)
        #expect(announcements.count == (wasIdle ? 2 : 1))
    }

    @Test func hotkeyWithoutMicrophonePostsB1() {
        let rig = NotchRig()
        rig.host.hotkey(modelCold: false, microphoneReady: false, appName: nil)
        #expect(rig.host.queue.visible?.notice.row == .b1)
        let ready = NotchRig()
        ready.host.hotkey(modelCold: false, microphoneReady: true, appName: nil)
        #expect(ready.host.queue.visible == nil)
    }

    @Test func theBarAndTheNotchDrawTheSameNotice() {
        let notice = NoticeCatalog.d5(app: "Figma")
        let notch = NotchRig()
        notch.host.post(notice)
        guard case .notice(let drawn)? = notch.canvas.commits.last?.content.body else {
            Issue.record("the notch drew no notice")
            return
        }
        let barRig = NotchRig()
        let bar = FakeNoticeBar()
        barRig.notices.bar = bar
        barRig.update { $0.surface = .floatingBar }
        barRig.host.post(notice)
        #expect(bar.notices.last == notice)
        #expect(drawn == notice)
        #expect(barRig.host.queue.visible?.surface == .floatingBar)
        // The notch draws nothing for the bar's notice.
        #expect(!barRig.canvas.isShown)
    }

    @Test func eachNoticeIsAnnouncedOnce() {
        let rig = NotchRig()
        let notice = NoticeCatalog.d1(app: "Notes")
        rig.host.post(notice)
        rig.update { $0.reduceMotion = false }
        rig.update { $0.increaseContrast = true }
        rig.notices.setHovering(true)
        rig.notices.setHovering(false)
        #expect(rig.announcements.texts.filter { $0 == notice.announce.text }.count == 1)
    }

    @Test func theTipShowsOnceAndIsRemembered() {
        let defaults = NotchRig.scratchDefaults()
        let rig = NotchRig(tipChord: "⌃⇧⌘N", defaults: defaults)
        rig.notices.readyOnNotch()
        #expect(rig.host.queue.visible?.notice.row == .t1)
        #expect(defaults.bool(forKey: NoticeCenter.tipShownKey))
        let again = NotchRig(tipChord: "⌃⇧⌘N", defaults: defaults)
        again.notices.readyOnNotch()
        #expect(again.host.queue.visible == nil)
        // No bound chord yet: the tip waits.
        let unbound = NotchRig()
        unbound.notices.readyOnNotch()
        #expect(unbound.host.queue.visible == nil)
    }

    @Test func aHaloWindowShowingTheFactSuppressesTheNotice() {
        var deps = NoticeCenter.Dependencies()
        deps.announce = { _ in }
        deps.defaults = NotchRig.scratchDefaults()
        deps.shownByHaloWindow = { [NoticeCatalog.l1(count: 1).key] }
        let center = NoticeCenter(deps)
        center.recovered(count: 1, newestID: "x")
        #expect(center.queue.visible == nil)
        #expect(center.queue.statusFigure(at: CACurrentMediaTime()) == nil)
    }

    // MARK: Mapping (D16, task 8.2's `NoticeMapping`)

    @Test func rejectedPasteboardPromiseOffersRetryWithoutClaimingClipboardDelivery() {
        for saved in [false, true] {
            let notice = NoticeMapping.notice(
                for: .notInserted(.pasteboardRejected, appName: "Notes"), context: .init(saved: saved))
            #expect(notice.row == .pasteboardRejected)
            #expect(notice.title == "Not inserted.")
            #expect(notice.detail == "Couldn't write to the clipboard.")
            #expect(notice.action?.effect == .pasteLast)
            #expect(notice.home == .menuLine)
        }
    }

    /// add-dictation's "Paste Last Transcript is rejected again": each attempt renews the toast and announces again.
    @Test func everyRejectedPasteLastAttemptPresentsAndAnnouncesAgain() throws {
        let log = EffectLog()
        let rig = NotchRig(effects: log.effects)
        let toast = FakeToast()
        rig.notices.toast = toast
        let failure = DictationFailure.notInserted(.pasteboardRejected, appName: "Notes")

        rig.notices.pasteLastRejected(failure, sessionID: nil)
        let first = try #require(toast.shown)
        #expect(first.notice.row == .pasteboardRejected)
        rig.notices.pasteLastRejected(failure, sessionID: nil)
        let second = try #require(toast.shown)
        #expect(second.notice.row == .pasteboardRejected)
        #expect(second.presentationID != first.presentationID)
        #expect(rig.announcements.texts == [first.notice.announce.text, second.notice.announce.text])
        #expect(rig.status.noticeLine == nil)
    }

    /// A Paste Last refused during a quit that was then cancelled posts through the same path (no session settled):
    /// "Not inserted. Halo was quitting." with Paste (notes audit 1).
    @Test func aPasteLastRefusedAtACancelledQuitPostsTheQuittingNotice() throws {
        let log = EffectLog()
        let rig = NotchRig(effects: log.effects)
        let toast = FakeToast()
        rig.notices.toast = toast
        rig.notices.pasteLastRejected(.notInserted(.quitting, appName: "Notes"), sessionID: nil)
        let shown = try #require(toast.shown)
        #expect(shown.notice.row == .quitting)
        #expect(shown.notice.title == "Not inserted.")
        #expect(shown.notice.detail == "Halo was quitting.")
    }

    @Test func everyOutcomeMapsToItsRow() {
        typealias Context = NoticeMapping.Context
        let cases: [(DictationOutcome, Context, HaloNotice.Row?, String?, String?)] = [
            (.inserted(.verified), Context(), nil, nil, nil),
            (.inserted(.unverified), Context(), nil, nil, nil),
            (.cancelled, Context(), nil, nil, nil),
            (.discarded, Context(), nil, nil, nil),
            (
                .failed(.copiedInstead(.couldNotType, appName: "Notes")), Context(), .d1, "outcome",
                "Couldn't type into Notes."
            ),
            (
                .failed(.copiedInstead(.noTextField, appName: nil)), Context(saved: true), .d2, "outcome",
                "No text field."
            ),
            (
                .failed(.copiedInstead(.noTextField, appName: nil)), Context(saved: false), .d3, "outcome",
                "No text field."
            ),
            (.failed(.copiedInstead(.typingOff, appName: "Notes")), Context(), .d4, "outcome", "Halo can't type yet."),
            (
                .failed(.copiedInstead(.appNotAllowed, appName: "Figma")), Context(), .d5, "outcome",
                "Halo can't type into Figma."
            ),
            (.failed(.notInserted(.focusChanged, appName: "Notes")), Context(), .d6, "outcome", "Not inserted."),
            (.failed(.notInserted(.pausedTooLong, appName: nil)), Context(), .d7, "outcome", "Not inserted."),
            (.failed(.notInserted(.interrupted, appName: nil)), Context(), .d8, "outcome", "Not inserted."),
            (.failed(.notInserted(.quitting, appName: "Notes")), Context(), .quitting, "outcome", "Not inserted."),
            (
                .failed(.notInserted(.secureField, appName: nil)), Context(), .d9, "outcome",
                "Not typed into a password field, and not kept."
            ),
            (
                .failed(.microphoneUnavailable), Context(microphoneAllowed: true), .b2, "blocker",
                "Microphone unavailable."
            ),
            (
                .failed(.microphoneUnavailable), Context(microphoneAllowed: false), .b1, "blocker",
                "Halo can't hear you yet."
            ),
            (
                .failed(.noSpeechEngine), Context(speech: .notReady(modelName: "Parakeet Ultra", percent: 62)), .b4,
                "blocker", "The speech model isn't ready."
            ),
            (.failed(.noSpeechEngine), Context(speech: .serviceFailed), .b5, "blocker", "Speech couldn't start."),
            (.failed(.transcriptionFailed), Context(audioKept: true), .d10, "outcome", "Couldn't transcribe."),
            (.failed(.transcriptionFailed), Context(audioKept: false), .d11, "outcome", "Couldn't transcribe that."),
            (.failed(.nothingHeard), Context(), .d12, "outcome", "Halo heard nothing."),
        ]
        for (outcome, context, row, key, title) in cases {
            let notice = NoticeMapping.notice(for: outcome, context: context)
            #expect(notice?.row == row, "\(outcome)")
            #expect(notice?.key == key, "\(outcome)")
            #expect(notice?.title == title, "\(outcome)")
        }
    }

    /// The store edition cannot confirm a paste, so the first few say where the words are (add-macos-testflight D3).
    @Test func theStoreEditionSaysWhereAnUnconfirmedPasteIs() throws {
        func notice(_ outcome: DictationOutcome, saved: Bool, due: Bool = true) -> HaloNotice? {
            var context = NoticeMapping.Context(saved: saved)
            context.pasteNoticeDue = due
            return NoticeMapping.notice(for: outcome, context: context)
        }
        let kept = try #require(notice(.inserted(.unverified), saved: true))
        #expect(kept.title == "Paste sent.")
        #expect(kept.detail == "Not there? Press \u{2318}V, or see Dictations.")
        #expect(kept.role == .info && kept.action == nil && kept.life == 4)
        let off = try #require(notice(.inserted(.unverified), saved: false))
        #expect(off.detail == "Not there? Press \u{2318}V, or use Paste Last Transcript.")
        #expect(notice(.inserted(.unverified), saved: true, due: false) == nil)
        #expect(notice(.inserted(.unverified), saved: false, due: false) == nil)
        #expect(notice(.inserted(.verified), saved: true) == nil)
    }

    @Test func figmaNotAllowedGivesD5InFull() throws {
        let notice = try #require(
            NoticeMapping.notice(for: .failed(.copiedInstead(.appNotAllowed, appName: "Figma"))))
        #expect(notice.title == "Halo can't type into Figma.")
        #expect(notice.detail == "Copied. Press ⌘V to paste.")
        #expect(notice.role == .warning)
        #expect(notice.role.badgeSymbol == "exclamationmark.triangle.fill")
        #expect(notice.trailing == .symbol("doc.on.clipboard"))
        #expect(notice.action?.effect == .openPrivacy)
        if #available(macOS 27.3, *) {
            #expect(notice.action?.verb == "Choose an App…" && notice.action?.activates == .halo)
        } else {
            #expect(notice.action?.verb == "Open Privacy & Security" && notice.action?.activates == .systemSettings)
        }
        #expect(NoticeCenter.pane(for: notice.row) == .typing)
    }

    @Test func healthPostsOnlyWhenHaloNeedsAttention() {
        let broken = NoticeMapping.Health(
            microphone: .denied, hotkeyMissing: true, typingOff: true, listenerFailed: true)
        let clear = NoticeMapping.Health(
            microphone: .granted, hotkeyMissing: false, typingOff: false, listenerFailed: false)
        #expect(NoticeMapping.health(from: nil, to: nil) == NoticeMapping.Diff())
        let posted = NoticeMapping.health(from: nil, to: broken).posts.map(\.row)
        #expect(posted == [.h1, .h2, .h3, .h4])
        #expect(NoticeMapping.health(from: clear, to: broken).posts.map(\.row) == posted)
        // A problem already reported does not post again.
        #expect(NoticeMapping.health(from: broken, to: broken).posts.isEmpty)
        let resolved = NoticeMapping.health(from: broken, to: clear).resolved
        #expect(resolved == ["health.microphone", "health.fn", "health.typing", "health.reopen"])

        let rig = NotchRig()
        rig.notices.health(broken, needsAttention: false)
        #expect(rig.host.queue.statusFigure(at: CACurrentMediaTime()) == nil)
        let attention = NotchRig()
        attention.notices.health(broken, needsAttention: true)
        #expect(attention.host.queue.statusFigure(at: CACurrentMediaTime())?.tier == .p2)
        attention.notices.health(clear, needsAttention: true)
        #expect(attention.host.queue.statusFigure(at: CACurrentMediaTime()) == nil)
    }

    @Test(arguments: [NoticeCatalog.h1(), NoticeCatalog.h2(), NoticeCatalog.h3(), NoticeCatalog.h4()])
    func unchangedHealthBecomesEligibleWhenSetupCompletes(notice: HaloNotice) throws {
        let clock = TestClock()
        let start = clock.now
        let now: @MainActor () -> TimeInterval = {
            let parts = start.duration(to: clock.now).components
            return 10 + Double(parts.seconds) + Double(parts.attoseconds) / 1e18
        }
        let defaults = NotchRig.scratchDefaults()
        let progress = OnboardingProgress(defaults: defaults)
        var announcements: [HaloNotice.Announcement] = []
        let center = NoticeCenter(
            .init(
                clock: now, announce: { announcements.append($0) }, idleSeconds: { 0 },
                sleep: { try await clock.sleep(for: $0) }, defaults: defaults))
        let clear = NoticeMapping.Health(
            microphone: .granted, hotkeyMissing: false, typingOff: false, listenerFailed: false)
        let broken = NoticeMapping.Health(
            microphone: notice.row == .h1 ? .denied : .granted, hotkeyMissing: notice.row == .h2,
            typingOff: notice.row == .h3, listenerFailed: notice.row == .h4)
        defer { center.resolve(key: notice.key) }

        center.health(broken, needsAttention: progress.completed)
        #expect(center.queue.statusFigure(at: now()) == nil)
        #expect(announcements.isEmpty)

        center.hotkeyDown()
        progress.completed = true
        center.health(broken, needsAttention: progress.completed)
        #expect(center.queue.statusFigure(at: now()) == notice)
        #expect(center.queue.visible == nil)
        var rest = center.queue.conditions
        rest.dictationActive = false
        center.apply(rest)
        clock.advance(by: .milliseconds(1_499))
        center.apply(rest)
        #expect(center.queue.visible == nil)
        #expect(announcements.isEmpty)
        clock.advance(by: .milliseconds(1))
        center.apply(rest)
        let shown = try #require(center.queue.visible)
        #expect(shown.notice == notice)
        #expect(shown.form == .compact)
        clock.advance(by: .milliseconds(500))
        center.health(broken, needsAttention: true)
        #expect(center.queue.visible?.deadline == shown.deadline)
        #expect(announcements == [notice.announce])

        center.health(clear, needsAttention: true)
        #expect(center.queue.visible == nil)
        #expect(center.queue.statusFigure(at: now()) == nil)

        rest.attentionNotices = false
        center.apply(rest)
        center.health(broken, needsAttention: true)
        #expect(center.queue.visible == nil)
        #expect(center.queue.menuLine(at: now()) == notice)
        #expect(center.queue.statusFigure(at: now()) == notice)
        progress.completed = false
        center.health(broken, needsAttention: progress.completed)
        #expect(center.queue.menuLine(at: now()) == nil)
        #expect(center.queue.statusFigure(at: now()) == nil)
    }

    @Test func readinessPostsM2ToM6() {
        let url = URL(fileURLWithPath: "/tmp/model")
        let downloading = ModelReadiness.downloading(completedBytes: 1, totalBytes: 2)
        let name: (ModelSpec.ID) -> String = { $0 == Self.ultra ? "Parakeet Ultra" : "S1-mini" }
        func rows(_ old: [ModelSpec.ID: ModelReadiness], _ new: [ModelSpec.ID: ModelReadiness]) -> [HaloNotice.Row] {
            NoticeMapping.readiness(from: old, to: new, downloaded: [Self.ultra, Self.cleanup], name: name).posts.map(
                \.row)
        }
        #expect(rows([Self.ultra: downloading], [Self.ultra: .ready(url)]) == [.m2])
        #expect(
            rows(
                [Self.ultra: downloading, Self.cleanup: downloading],
                [Self.ultra: .ready(url), Self.cleanup: .ready(url)]) == [.m6])
        #expect(rows([Self.ultra: downloading], [Self.ultra: .failed(.download(description: "x"))]) == [.m3])
        #expect(
            rows(
                [Self.ultra: downloading],
                [Self.ultra: .failed(.insufficientSpace(requiredBytes: 3_000_000_000, availableBytes: 1))]) == [.m4])
        #expect(
            rows(
                [Self.ultra: .verifying],
                [Self.ultra: .failed(.integrity(.sizeMismatch(path: "a", expected: 1, actual: 2)))]) == [.m5])
        // A launch's verification never posts: the model was not seen downloading.
        #expect(
            NoticeMapping.readiness(from: [:], to: [Self.ultra: .ready(url)], downloaded: [], name: name).posts
                .isEmpty)
    }

    @Test func offlineModelFailureExplainsTheSettingAndClearsWithoutRetry() throws {
        let log = EffectLog()
        let rig = NotchRig(effects: log.effects, clock: { 10 })
        let toast = FakeToast()
        rig.notices.toast = toast

        rig.notices.readiness([Self.ultra: .failed(.offline)])
        let shown = try #require(toast.shown)
        #expect(shown.notice.row == .m3)
        #expect(shown.notice.accessibilityDetail == ModelDownloadCopy.offlineLine)
        #expect(shown.notice.action == nil)
        #expect(rig.announcements.texts == [shown.notice.announce.text])
        rig.notices.actOnCard(shown.notice, presentationID: shown.presentationID, surface: shown.surface)
        #expect(log.calls.isEmpty)
        #expect(toast.shown == shown)

        rig.notices.readiness([Self.ultra: .missing])
        #expect(toast.shown == nil)
    }

    /// An added model's id holds its publisher and a 40-character commit; a notice says neither (add-model-browser D3).
    @Test func aNoticeNamesAnAddedModelWithoutItsCommit() throws {
        let rig = NotchRig()
        let toast = FakeToast()
        rig.notices.toast = toast
        let id = HubRepository.modelID(
            repository: "example-labs/Example-9B-4bit", revision: String(repeating: "a", count: 40))
        rig.notices.readiness([id: .failed(.download(description: "x"))])
        let text = try #require(toast.shown).notice.announce.text
        #expect(text.contains("Example-9B-4bit"))
        #expect(!text.contains("@") && !text.contains("example-labs"))
    }

    /// Dictation uses no language model, and Halo checks one only after its download.
    @Test func aLanguageModelsNoticeSaysOnlyThatItIsHere() {
        let added = HubRepository.modelID(
            repository: "example-labs/Example-9B-4bit", revision: String(repeating: "a", count: 40))
        func text(_ id: ModelSpec.ID) -> String? {
            NoticeMapping.readiness(
                from: [id: .verifying], to: [id: .ready(URL(fileURLWithPath: "/tmp/model"))], downloaded: [id],
                name: { _ in "Example" }
            ).posts.first?.announce.text
        }
        #expect(text(added) == "Example is downloaded.")
        #expect(text(ModelRegistry.qwen35_9B.id) == "Example is downloaded.")
        #expect(text(Self.ultra) == "Example is ready. Dictation runs on this Mac.")
        for spec in ModelRegistry.meetings + [ModelRegistry.qwen3Embedding, ModelRegistry.s1MiniQ4KM] {
            #expect(text(spec.id) == "Example is downloaded.")
        }
    }

    @Test func aDownloadSuccessClearsAQueuedM3() {
        let rig = NotchRig()
        let url = URL(fileURLWithPath: "/tmp/model")
        rig.notices.readiness([Self.ultra: .downloading(completedBytes: 1, totalBytes: 2)])
        rig.notices.readiness([Self.ultra: .failed(.download(description: "x"))])
        #expect(rig.host.queue.statusFigure(at: CACurrentMediaTime())?.row == .m3)
        rig.notices.readiness([Self.ultra: .downloading(completedBytes: 1, totalBytes: 2)])
        rig.notices.readiness([Self.ultra: .ready(url)])
        #expect(rig.host.queue.statusFigure(at: CACurrentMediaTime()) == nil)
        #expect(rig.host.queue.visible?.notice.row != .m3)
    }

    @Test(arguments: [
        ModelReadiness.verifying, .downloading(completedBytes: 1, totalBytes: 2),
        .queued(position: 0), .paused(completedBytes: 1, totalBytes: 2), .missing, nil,
    ])
    func aQueuedModelFailureDoesNotSurviveTheEndOfItsFailure(replacement: ModelReadiness?) {
        let log = EffectLog()
        let rig = NotchRig(effects: log.effects, clock: { 10 })
        rig.update { $0.state = .finalizing(sessionID: Self.session) }
        rig.notices.readiness([Self.ultra: .failed(.download(description: "fixture"))])
        #expect(rig.host.queue.visible == nil)
        #expect(rig.host.queue.statusFigure(at: 10)?.row == .m3)

        rig.notices.readiness(replacement.map { [Self.ultra: $0] } ?? [:])
        #expect(rig.host.queue.statusFigure(at: 10) == nil)
        rig.update { $0.state = .idle }
        #expect(rig.host.queue.visible == nil)
        #expect(rig.announcements.texts.isEmpty)
        #expect(log.calls.isEmpty)
    }

    @Test(arguments: [
        ModelStoreFailure.download(description: "fixture"),
        .integrity(.sizeMismatch(path: "fixture", expected: 1, actual: 2)),
        .insufficientSpace(requiredBytes: 2, availableBytes: 1),
    ])
    func onlyTheCurrentRenderedModelFailureCanAct(failure: ModelStoreFailure) throws {
        let log = EffectLog()
        let rig = NotchRig(effects: log.effects, clock: { 10 })
        let failed = [Self.ultra: ModelReadiness.failed(failure)]
        rig.notices.readiness(failed)
        rig.host.showControls()
        guard case .notice(let old)? = rig.canvas.commits.last?.content.body else {
            Issue.record("the notch did not draw the first failure")
            return
        }
        let oldAction = try #require(rig.canvas.commits.last?.content.noticeSlots[6]?.action)
        rig.notices.readiness([Self.ultra: .downloading(completedBytes: 1, totalBytes: 2)])
        #expect(rig.host.queue.visible == nil)
        rig.host.perform(oldAction)
        #expect(log.calls.isEmpty)

        rig.notices.readiness(failed)
        rig.host.showControls()
        guard case .notice(let current)? = rig.canvas.commits.last?.content.body else {
            Issue.record("the notch did not draw the current failure")
            return
        }
        #expect(current.title == old.title)
        #expect(current.detail == old.detail)
        rig.host.perform(oldAction)
        #expect(log.calls.isEmpty)
        #expect(rig.host.queue.visible?.notice == current)

        let currentAction = try #require(rig.canvas.commits.last?.content.noticeSlots[6]?.action)
        rig.host.perform(currentAction)
        rig.host.perform(currentAction)
        #expect(log.calls == [current.row == .m4 ? "openModels" : "downloadModel \(Self.ultra)"])
    }

    @Test func retryConsultsLiveReadinessBeforeTheObserverRedraws() throws {
        let log = EffectLog()
        var live: ModelReadiness = .failed(.download(description: "fixture"))
        let rig = NotchRig(effects: log.effects, liveModelReadiness: { _ in live }, clock: { 10 })
        rig.notices.readiness([Self.ultra: live])
        rig.host.showControls()
        let notice = try #require(rig.host.queue.visible?.notice)
        #expect(notice.row == .m3)

        let action = try #require(rig.canvas.commits.last?.content.noticeSlots[6]?.action)
        live = .verifying
        rig.host.perform(action)
        #expect(log.calls.isEmpty)

        rig.notices.readiness([Self.ultra: live])
        #expect(rig.host.queue.visible == nil)
    }

    @Test func resolvingTwoModelFailuresDoesNotBrieflyAnnounceTheSecond() {
        let rig = NotchRig(clock: { 10 })
        let failed = ModelReadiness.failed(.download(description: "fixture"))
        rig.notices.readiness([Self.ultra: failed, Self.cleanup: failed])
        #expect(rig.host.queue.visible?.notice.row == .m3)
        #expect(rig.announcements.texts.count == 1)

        rig.notices.readiness([Self.ultra: .verifying, Self.cleanup: .verifying])
        #expect(rig.host.queue.visible == nil)
        #expect(rig.host.queue.statusFigure(at: 10) == nil)
        #expect(rig.announcements.texts.count == 1)
    }
}
