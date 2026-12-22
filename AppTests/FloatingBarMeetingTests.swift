import Foundation
import HaloCore
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// The floating bar's meeting side (add-meeting-capture D12, D15): what the bar shows when dictation and a meeting
/// both want it, and the call offer with its timer, on the meeting coordinator over fakes (D22). Every other meeting
/// notice is a toast (#116). The feed's offer timer runs on its own test clock.
@MainActor @Suite(.serialized) struct FloatingBarMeetingTests {
    typealias Choice = FloatingBarMeetingChoice

    private static func choice(
        dictationIdle: Bool = true, _ activity: MeetingActivity, elapsedMilliseconds: Int = 0, level: Double = -24,
        notice: MeetingNotice? = nil, hide: CaptureHideState = .shown
    ) -> Choice {
        Choice.make(
            dictationIdle: dictationIdle, activity: activity, elapsedMilliseconds: elapsedMilliseconds, level: level,
            notice: notice, hideState: hide)
    }

    /// A feed on its own clock, attached to the rig's coordinator.
    private static func feed(_ rig: MeetingRig) -> (FloatingBarMeetingFeed, TestClock) {
        let clock = TestClock()
        let feed = FloatingBarMeetingFeed(clock: clock)
        feed.attach(rig.coordinator)
        return (feed, clock)
    }

    private static let session = UUID()

    // MARK: Bar meeting mode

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
        let (feed, _) = Self.feed(rig)
        await rig.coordinator.start(source: .manual)
        let id = try #require(rig.coordinator.currentMeetingID)
        // The consent reminder is a toast (#116); the bar goes straight to meeting mode.
        #expect(rig.toasts.map(\.key) == ["meeting.consentReminder"])
        #expect(feed.notice == nil)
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
        let (feed, _) = Self.feed(rig)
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
        #expect(Self.choice(dictationIdle: false, .recording("m1"), notice: .offer(appName: "Zoom")) == .dictation)
        #expect(Self.choice(dictationIdle: true, .recording("m1")) == .meeting(.recording(elapsed: 0, level: -24)))
    }

    // MARK: Meeting bar visibility

    @Test func aLiveMeetingShowsThroughAnHourOrLaunchHideButNotWhilePresenting() {
        for hide in [CaptureHideState.hiddenForOneHour, .hiddenUntilNextLaunch, .shown] {
            #expect(Self.choice(.recording("m1"), hide: hide) == .meeting(.recording(elapsed: 0, level: -24)))
        }
        #expect(Self.choice(.recording("m1"), hide: .hiddenWhilePresenting) == .hidden)
        #expect(Self.choice(.paused("m1"), hide: .hiddenWhilePresenting) == .hidden)
        #expect(
            Self.choice(.recording("m1"), notice: .offer(appName: "Zoom"), hide: .hiddenWhilePresenting) == .hidden)
        // With no meeting open, presenting leaves the bar to dictation's own rules.
        #expect(Self.choice(.idle, hide: .hiddenWhilePresenting) == .dictation)
    }

    // MARK: The notch as the meeting's surface (add-notch-meetings D6)

    /// What the bar shows for an open meeting while the renderer's environment is `env`: nothing when the screen is
    /// unavailable, otherwise the choice with the renderer's `meetingOnNotch`.
    private static func barShows(
        _ activity: MeetingActivity, env: NotchEnvironment, notice: MeetingNotice? = nil
    ) -> Choice? {
        guard env.bar != .screenUnavailable else { return nil }
        return Choice.make(
            dictationIdle: true, activity: activity, elapsedMilliseconds: 0, level: -24, notice: notice,
            hideState: env.hide, onNotch: env.meetingOnNotch)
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

    /// Slice 3 moves the offer to a toast and removes this test.
    @Test func theNotchIsTheSurfaceTheCallOfferStillShowsOnTheBar() {
        let offer = MeetingNotice.offer(appName: "Zoom")
        for hide in [CaptureHideState.shown, .hiddenForOneHour] {
            let env = NotchEnvironment(
                surface: .island, hide: hide, locked: false, statusItemHidden: false, capturing: false)
            #expect(env.meetingOnNotch)
            #expect(Self.barShows(.idle, env: env, notice: offer) == .notice(offer))
            #expect(Self.barShows(.recording("m1"), env: env, notice: offer) == .notice(offer))
        }
        #expect(
            Choice.make(
                dictationIdle: true, activity: .idle, elapsedMilliseconds: 0, level: -24, notice: nil,
                hideState: .shown, onNotch: true) == .dictation)
    }

    // MARK: Offer timing and visibility

    @Test func anOfferDuringADictationShowsAfterItSettles() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let (feed, _) = Self.feed(rig)
        rig.coordinator.dictationSignal(.keyDown(sessionID: Self.session, uptimeNanoseconds: 1))
        rig.coordinator.callActivityChanged(MeetingRig.zoom())
        #expect(feed.notice == nil)
        #expect(feed.choice(dictationIdle: false, hideState: .shown) == .dictation)
        rig.coordinator.dictationSignal(
            .settled(
                sessionID: Self.session, outcome: .cancelled, endToInsertMilliseconds: nil, engine: nil,
                cleanupModel: nil))
        #expect(feed.notice == .offer(appName: "Zoom"))
        #expect(feed.choice(dictationIdle: true, hideState: .shown) == .notice(.offer(appName: "Zoom")))
    }

    @Test func anOfferShowsWhileHiddenForAnHourAndTheBarHidesAgain() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.hide = .hiddenForOneHour
        let (feed, clock) = Self.feed(rig)
        rig.coordinator.callActivityChanged(MeetingRig.zoom())
        #expect(feed.choice(dictationIdle: true, hideState: .hiddenForOneHour) == .notice(.offer(appName: "Zoom")))
        #expect(await eventually { clock.sleepers == 1 })
        clock.advance(by: .seconds(19))
        #expect(feed.notice == .offer(appName: "Zoom"))
        clock.advance(by: .seconds(1))
        #expect(await eventually { feed.notice == nil })
        #expect(feed.choice(dictationIdle: true, hideState: .hiddenForOneHour) == .dictation)
        #expect(rig.coordinator.currentMeetingID == nil)
    }

    @Test func whilePresentingOnlyTheMenuOffers() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.hide = .hiddenWhilePresenting
        let (feed, _) = Self.feed(rig)
        rig.coordinator.callActivityChanged(MeetingRig.zoom())
        #expect(feed.notice == nil)
        #expect(feed.choice(dictationIdle: true, hideState: .hiddenWhilePresenting) == .dictation)
        let menu = StatusItemController.Content.make(
            StatusItemController.Dictation(),
            meeting: StatusItemController.Meeting(offerAppName: rig.coordinator.offer?.name))
        #expect(menu.offerTitle == "Record Zoom call")
    }

    // MARK: Notices route to the coordinator

    @Test func recordOnTheOfferStartsTheMeeting() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let (feed, _) = Self.feed(rig)
        rig.coordinator.callActivityChanged(MeetingRig.zoom())
        #expect(feed.notice == .offer(appName: "Zoom"))
        feed.perform(.record)
        #expect(feed.notice == nil)
        #expect(await eventually { rig.coordinator.currentMeetingID != nil })
        let id = try #require(rig.coordinator.currentMeetingID)
        #expect(try await rig.meeting(id)?.sourceApp == "Zoom")
        await rig.coordinator.stop(reason: .owner)
        _ = await rig.until { rig.coordinator.postPass.isIdle }
    }

    @Test func notNowAndAnEndedCallTakeTheOfferAway() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let (feed, _) = Self.feed(rig)
        rig.coordinator.callActivityChanged(MeetingRig.zoom())
        feed.perform(.notNow)
        #expect(feed.notice == nil)
        #expect(await eventually { rig.coordinator.offer == nil })

        let other = try await MeetingRig()
        defer { other.remove() }
        let (otherFeed, _) = Self.feed(other)
        other.coordinator.callActivityChanged(MeetingRig.zoom())
        #expect(otherFeed.notice == .offer(appName: "Zoom"))
        other.coordinator.callActivityChanged(.idle)
        #expect(await eventually { otherFeed.notice == nil })
    }

    // MARK: One surface each (#116, #192)

    /// Every meeting notice shows on exactly one surface: the call offer on the bar, the rest as toasts.
    @Test func eachMeetingNoticeShowsOnExactlyOneSurface() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let (feed, _) = Self.feed(rig)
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
            feed.perform(.notNow)
            let toasts = rig.toasts.count
            rig.coordinator.notify(notice)
            if case .offer = notice {
                #expect(feed.notice == notice)
                #expect(rig.toasts.count == toasts)
            } else {
                #expect(feed.notice == nil, "\(notice) reached the bar")
                #expect(rig.toasts.count == toasts + 1, "\(notice) posted no toast")
                #expect(rig.toasts.last?.key == MeetingToasts.key(for: notice))
                #expect(rig.toasts.last?.title == MeetingToasts.title(notice))
                #expect(rig.toasts.last?.tier == .p1)
                let buttons = [rig.toasts.last?.primary?.title, rig.toasts.last?.secondary?.title].compactMap { $0 }
                #expect(buttons == notice.actions.map(\.rawValue))
            }
        }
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

    @Test func aDictationStopsTheOffersTimeAndItGetsItsFullTimeAfter() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let (feed, clock) = Self.feed(rig)
        feed.show(.offer(appName: "Zoom"))
        #expect(await eventually { clock.sleepers == 1 })
        feed.setNoticeVisible(false)
        clock.advance(by: .seconds(30))
        #expect(feed.notice == .offer(appName: "Zoom"))
        feed.setNoticeVisible(true)
        #expect(await eventually { clock.sleepers == 1 })
        clock.advance(by: .seconds(19))
        #expect(feed.notice == .offer(appName: "Zoom"))
        clock.advance(by: .seconds(1))
        #expect(await eventually { feed.notice == nil })
    }

    @Test func copyMessageOnTheReminderFillsThePasteboard() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let (feed, _) = Self.feed(rig)
        await rig.coordinator.start(source: .manual)
        #expect(feed.notice == nil)
        #expect(await rig.choose(.copyMessage, on: "meeting.consentReminder"))
        #expect(
            await eventually { rig.pasteboard.string(forType: .string) == MeetingNotice.consentMessage })
        await rig.coordinator.stop(reason: .owner)
        _ = await rig.until { rig.coordinator.postPass.isIdle }
    }
}
