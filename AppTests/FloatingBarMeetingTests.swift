import Foundation
import HaloCore
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// The floating bar's meeting side (add-meeting-capture D12, D15): what the bar shows when dictation and a meeting
/// both want it, on the meeting coordinator over fakes (D22). Every meeting notice, the call offer included, is a toast
/// (#116, add-notch-meetings D10).
@MainActor @Suite(.serialized) struct FloatingBarMeetingTests {
    typealias Choice = FloatingBarMeetingChoice

    private static func choice(
        dictationIdle: Bool = true, _ activity: MeetingActivity, elapsedMilliseconds: Int = 0, level: Double = -24,
        hide: CaptureHideState = .shown
    ) -> Choice {
        Choice.make(
            dictationIdle: dictationIdle, activity: activity, elapsedMilliseconds: elapsedMilliseconds, level: level,
            hideState: hide)
    }

    /// A feed attached to the rig's coordinator.
    private static func feed(_ rig: MeetingRig) -> FloatingBarMeetingFeed {
        let feed = FloatingBarMeetingFeed()
        feed.attach(rig.coordinator)
        return feed
    }

    // MARK: Bar meeting mode

    @Test func stackedDisplaysGiveTheSharedEdgeToTheLowerDisplay() {
        let frame = CGRect(x: -1200, y: 0, width: 1200, height: 800)
        let lower = FloatingBarPanel.Display(id: 1, frame: frame, usableFrame: frame)
        let above = frame.offsetBy(dx: 0, dy: frame.height)
        let upper = FloatingBarPanel.Display(id: 2, frame: above, usableFrame: above)
        let edge = CGPoint(x: frame.midX, y: frame.maxY)
        #expect(lower.containsPointer(edge))
        #expect(!upper.containsPointer(edge))
        #expect(upper.containsPointer(CGPoint(x: frame.midX, y: frame.maxY + 1)))
    }

    @Test func draggedBarStaysInBoundsThroughPauseAndTimerUpdates() {
        let panel = FloatingBarPanel(level: { -24 }, pause: {}, hide: {}, open: {})
        defer { panel.close() }
        let usable = CGRect(x: -1200, y: 50, width: 1200, height: 740)
        let origin = CGPoint(x: -950, y: 360)
        for state in [MeetingBarState.recording(elapsed: 10, level: -20), .paused(elapsed: 11)] {
            let model = FloatingBarModel(kind: .meeting(state))
            panel.place(model: model, usableFrame: usable, meetingOrigin: origin)
            #expect(panel.barFrame.origin == origin)
            panel.place(model: model, usableFrame: usable, meetingOrigin: CGPoint(x: 50, y: -100))
            #expect(panel.barFrame.maxX == usable.maxX)
            #expect(panel.barFrame.minY == usable.minY)
        }
    }

    @Test func meetingModeShowsTheTimer() {
        let shown = Self.choice(.recording("m1"), elapsedMilliseconds: 3_723_000)
        #expect(shown == .meeting(.recording(elapsed: 3_723, level: -24)))
        guard case .meeting(let state) = shown else { return }
        #expect(state.timerText == "1:02:03")
        #expect(state.label == "Recording")
        #expect(Self.choice(.paused("m1"), elapsedMilliseconds: 61_000) == .meeting(.paused(elapsed: 61)))
        #expect(Self.choice(.processing("m1")) == .dictation)
        #expect(Self.choice(.idle) == .dictation)
    }

    @Test func meetingModeFollowsTheCoordinatorAndTheReminderIsAToast() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let feed = Self.feed(rig)
        await rig.coordinator.start(source: .manual)
        let id = try #require(rig.coordinator.currentMeetingID)
        // The consent reminder is a toast (#116); the bar goes straight to meeting mode.
        #expect(rig.toasts.map(\.key) == ["meeting.consentReminder"])
        guard case .meeting(.recording) = feed.choice(dictationIdle: true, hideState: .shown) else {
            Issue.record("expected meeting mode")
            return
        }
        await rig.tick(2)
        if case .meeting(let state) = feed.choice(dictationIdle: true, hideState: .shown) {
            #expect(state.elapsed == TimeInterval(rig.coordinator.elapsedMilliseconds) / 1_000)
        }

        feed.pause()
        #expect(await eventually { rig.coordinator.activity == .paused(id) })
        // Pause again, as a double-click's second click: it stays paused.
        feed.pause()
        for _ in 0..<10 { await Task.yield() }
        #expect(rig.coordinator.activity == .paused(id))
        guard case .meeting(.paused) = feed.choice(dictationIdle: true, hideState: .shown) else {
            Issue.record("expected paused meeting mode")
            return
        }
        feed.resume()
        #expect(await eventually { rig.coordinator.activity == .recording(id) })
        feed.resume()
        for _ in 0..<10 { await Task.yield() }
        #expect(rig.coordinator.activity == .recording(id))
        feed.stop()
        #expect(await eventually { rig.coordinator.activity != .recording(id) })
        #expect(feed.choice(dictationIdle: true, hideState: .shown) == .dictation)
        // Stop releases the recording ID before journal finalization queues the post-pass.
        try #require(await rig.until { rig.coordinator.activity == .idle && rig.coordinator.postPass.isIdle })
    }

    @Test func theBodyOpensTheMeeting() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let feed = Self.feed(rig)
        var opened: [String] = []
        rig.coordinator.onOpenMeeting = { opened.append($0) }
        await rig.coordinator.start(source: .manual)
        let id = try #require(rig.coordinator.currentMeetingID)
        feed.openMeeting()
        #expect(opened == [id])
        await rig.coordinator.stop(reason: .owner)
        _ = await rig.until { rig.coordinator.postPass.isIdle }
    }

    // MARK: Meeting bar level motion

    @Test func theFillFollowsTheLouderTrack() {
        // Me at -48 dBFS (0.2 of the ribbon), Others at -24 dBFS (0.6): the coordinator's level is the louder one.
        let me = -48.0
        let others = -24.0
        guard case .meeting(let state) = Self.choice(.recording("m1"), level: max(me, others)) else {
            Issue.record("expected meeting mode")
            return
        }
        let model = FloatingBarReducer.meeting(.hidden, state, reduceMotion: false)
        #expect(abs(model.fill - 0.6) < 0.000_001)
        #expect(model.fill == FloatingBarReducer.fillFraction(others))
    }

    @Test func reduceMotionUsesTheStillGlyph() {
        let model = FloatingBarReducer.meeting(.hidden, .recording(elapsed: 1, level: -24), reduceMotion: true)
        #expect(model.reduceMotion)
        #expect(FloatingBarGlyph.name(for: model.kind, dark: true) == "halo-listening")
        #expect(FloatingBarGlyph.image(for: model.kind, dark: false) != nil)
    }

    // MARK: Dictation inside a meeting on the bar

    @Test func aDictationTakesTheBarAndMeetingModeReturns() {
        #expect(Self.choice(dictationIdle: false, .recording("m1")) == .dictation)
        #expect(Self.choice(dictationIdle: true, .recording("m1")) == .meeting(.recording(elapsed: 0, level: -24)))
    }

    // MARK: Meeting bar visibility

    @Test func aLiveMeetingShowsThroughAnHourOrLaunchHideButNotWhilePresenting() {
        for hide in [CaptureHideState.hiddenForOneHour, .hiddenUntilNextLaunch, .shown] {
            #expect(Self.choice(.recording("m1"), hide: hide) == .meeting(.recording(elapsed: 0, level: -24)))
        }
        #expect(Self.choice(.recording("m1"), hide: .hiddenWhilePresenting) == .hidden)
        #expect(Self.choice(.paused("m1"), hide: .hiddenWhilePresenting) == .hidden)
        // With no meeting open, presenting leaves the bar to dictation's own rules.
        #expect(Self.choice(.idle, hide: .hiddenWhilePresenting) == .dictation)
    }

    // MARK: The notch as the meeting's surface (add-notch-meetings D6)

    /// What the bar shows for an open meeting while the renderer's environment is `env`: nothing when the screen is
    /// unavailable, otherwise the choice with the renderer's `meetingOnNotch`.
    private static func barShows(_ activity: MeetingActivity, env: NotchEnvironment) -> Choice? {
        guard env.bar != .screenUnavailable else { return nil }
        return Choice.make(
            dictationIdle: true, activity: activity, elapsedMilliseconds: 0, level: -24, hideState: env.hide,
            onNotch: env.meetingOnNotch)
    }

    @Test(arguments: [
        (CaptureHideState.shown, false), (.hiddenForOneHour, false), (.hiddenUntilNextLaunch, false),
        (.hiddenWhilePresenting, false), (.shown, true),
    ])
    func theNotchIsTheSurfaceTheBarStaysOut(hide: CaptureHideState, locked: Bool) {
        for statusItemHidden in [false, true] {
            let env = NotchEnvironment(
                surface: .island, hide: hide, locked: locked, statusItemHidden: statusItemHidden, capturing: false)
            for activity in [MeetingActivity.recording("m1"), .paused("m1")] {
                let shown = Self.barShows(activity, env: env)
                if case .meeting? = shown { Issue.record("the bar drew the meeting: \(hide) locked=\(locked)") }
            }
        }
    }

    @Test func theBarKeepsTheMeetingWhenItIsTheSurface() {
        let env = NotchEnvironment(
            surface: .floatingBar, hide: .shown, locked: false, statusItemHidden: false, capturing: false)
        #expect(!env.meetingOnNotch)
        #expect(Self.barShows(.recording("m1"), env: env) == .meeting(.recording(elapsed: 0, level: -24)))
        let hidden = NotchEnvironment(
            surface: .floatingBar, hide: .hiddenForOneHour, locked: false, statusItemHidden: false, capturing: false)
        #expect(Self.barShows(.paused("m1"), env: hidden) == .meeting(.paused(elapsed: 0)))
    }

    // MARK: Offers never reach the bar (add-notch-meetings D10)

    /// A call offer changes nothing on the bar, on either surface and while the bar is hidden: it is a toast.
    @Test func theCallOfferIsAToastOnEitherSurface() async throws {
        for hide in [CaptureHideState.shown, .hiddenForOneHour] {
            let rig = try await MeetingRig()
            defer { rig.remove() }
            rig.hide = hide
            let feed = Self.feed(rig)
            rig.coordinator.callActivityChanged(MeetingRig.zoom())
            #expect(rig.toasts.map(\.key) == [MeetingToasts.offerKey])
            for onNotch in [false, true] {
                #expect(feed.choice(dictationIdle: true, hideState: hide, onNotch: onNotch) == .dictation)
            }
        }
    }

    // MARK: One surface each (#116, #192)

    /// Every meeting notice shows on exactly one surface: one toast.
    @Test func eachMeetingNoticeIsOneToast() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let feed = Self.feed(rig)
        let notices: [MeetingNotice] = [
            .offer(appName: "Zoom"), .stopped(.callEnded, nobodySpoke: false),
            .stopped(.calendarEnded, nobodySpoke: false), .stopped(.silence, nobodySpoke: false),
            .stopped(.silence, nobodySpoke: true), .stopped(.sleep, nobodySpoke: false),
            .stopped(.diskFull, nobodySpoke: false), .stopped(.saveFailed, nobodySpoke: false), .othersSilent,
            .othersUnavailable, .consentReminder(tellsSpeakersApart: false),
            .consentReminder(tellsSpeakersApart: true), .recovered(count: 2), .diskLow(freeBytes: 1_500_000_000),
            .diskTooLow, .microphoneUnavailable, .presentingHint(chord: nil),
        ]
        for notice in notices {
            let toasts = rig.toasts.count
            rig.coordinator.notify(notice)
            #expect(rig.toasts.count == toasts + 1, "\(notice) posted no toast")
            #expect(rig.toasts.last?.key == MeetingToasts.key(for: notice))
            #expect(rig.toasts.last?.title == notice.message)
            #expect(rig.toasts.last?.tier == .p1)
            let buttons = [rig.toasts.last?.primary?.title, rig.toasts.last?.secondary?.title].compactMap { $0 }
            #expect(buttons == notice.actions.map(\.rawValue))
            // Only the offer has its own spoken sentence; the rest are read as written.
            let isOffer = if case .offer = notice { true } else { false }
            #expect((rig.toasts.last?.announcement != nil) == isOffer)
            #expect(feed.choice(dictationIdle: true, hideState: .shown) == .dictation, "\(notice) reached the bar")
        }
        #expect(Set(notices.map(MeetingToasts.key(for:))).count == 10, "one key per kind of notice")
        #expect(rig.announcements.isEmpty, "the notice center announces toasts, not the meeting announcer")
    }

    /// The notice center queues meeting toasts (#192): the consent reminder keeps its full 6 s and the presenting
    /// hint waits behind it instead of replacing it.
    @Test func theConsentReminderKeepsItsToastAndThePresentingHintWaits() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let center = NoticeCenter(.init(clock: { 10 }, announce: { _ in }, defaults: LibraryTestStore.defaults()))
        let toast = NoticeCenterTests.FakeToast()
        center.toast = toast
        rig.coordinator.onToast = { _, feature in center.postToast(feature) }
        rig.coordinator.onRetireToast = { center.retireToast(key: $0) }
        rig.coordinator.callActivityChanged(MeetingRig.zoom())
        await rig.coordinator.perform(.record)
        try #require(rig.coordinator.currentMeetingID != nil)
        let reminder = try #require(toast.shown)
        #expect(reminder.notice.title == "Let everyone know you're recording.")
        #expect(reminder.deadline == 16)
        center.close()
        #expect(toast.shown?.notice.title == "Presenting? Choose Hide While Presenting in Halo's menu.")
        await rig.coordinator.stop(reason: .owner)
        _ = await rig.until { rig.coordinator.postPass.isIdle }
    }

    @Test func copyMessageOnTheReminderFillsThePasteboard() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        await rig.coordinator.start(source: .manual)
        #expect(await rig.choose(.copyMessage, on: "meeting.consentReminder"))
        #expect(
            await eventually { rig.pasteboard.string(forType: .string) == MeetingNotice.consentMessage })
        await rig.coordinator.stop(reason: .owner)
        _ = await rig.until { rig.coordinator.postPass.isIdle }
    }
}
