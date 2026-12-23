import AppKit
import HaloCore
import HaloData
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// "Meeting summary ready" (add-notch-meetings D11): only for a summary Halo started by itself, not while the person
/// looks at that meeting, and gone once they do.
@MainActor @Suite(.serialized) struct MeetingSummaryToastTests {
    /// A window whose key state the test sets, so no window has to take the keyboard.
    private final class PageWindow: NSWindow {
        var key = false
        override var isKeyWindow: Bool { key }
    }

    private static func summarizer(
        _ store: LocalStore, _ steps: [FakeSummaryService.Step], settings: MeetingSettings
    ) -> MeetingSummarizer {
        MeetingSummarizer(
            .init(
                store: store, service: FakeSummaryService(steps), model: { .ready(ModelRegistry.qwen35_9B) },
                isRecording: { false }, settings: settings))
    }

    private static func page(_ rig: MeetingRig, _ id: String, window: PageWindow) -> MeetingPageModel {
        let store = rig.temporary.store
        return MeetingPageModel(
            id: id,
            context: MeetingPageContext(
                store: store, coordinator: rig.coordinator, languageSupport: { _ in .live },
                echoModel: { .notDownloaded }, downloadEchoModel: {}, openMeetingAudio: {}, onChanged: {},
                summaries: MeetingSummaries(
                    summarizer: summarizer(store, [], settings: rig.settings),
                    editor: MeetingSummaryEditor(store: store, undoManager: { nil }),
                    machine: {
                        .init(
                            model: .ready(ModelRegistry.qwen35_9B), choices: [ModelRegistry.qwen35_9B],
                            memoryBytes: 32 << 30, freeBytes: 0)
                    }, openModels: {}, window: { window })))
    }

    private func finished(_ rig: MeetingRig) async throws -> String {
        try await rig.temporary.store.finishedMeeting(at: rig.date.value, turns: MeetingSummarizerTests.turns)
    }

    /// Halo's own summary reports itself once it is stored. One the person asked for, one that failed and one that was
    /// cancelled do not.
    @Test func onlyAStoredSummaryHaloStartedReportsItself() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let store = rig.temporary.store
        let summarizer = Self.summarizer(
            store,
            [
                .reply(MeetingSummarizerTests.reply), .reply(MeetingSummarizerTests.reply), .hang(.writing),
            ], settings: rig.settings)
        var written: [String] = []
        summarizer.onWritten = { written.append($0) }

        let own = try await finished(rig)
        await summarizer.transcriptWritten(own)
        #expect(written.isEmpty, "not before it is stored")
        await summarizer.settle()
        #expect(written == [own])
        #expect(try await store.meetingSummary(meetingID: own) != nil)

        var asked = 0
        summarizer.summarize(own, template: .general) { _ in asked += 1 }
        await summarizer.settle()
        #expect(asked == 1)

        let short = try await store.finishedMeeting(at: rig.date.value, turns: [(.me, "Hello."), (.others, "Bye.")])
        await summarizer.transcriptWritten(short)
        await summarizer.settle()
        #expect(summarizer.failures[short] == .tooShort)

        let cancelled = try await finished(rig)
        await summarizer.transcriptWritten(cancelled)
        #expect(await rig.until { summarizer.activities[cancelled] == .writing(part: 1, parts: 1) })
        summarizer.cancel(cancelled)
        #expect(await rig.until { summarizer.activities.isEmpty })
        #expect(written == [own])
    }

    @Test func theToastOpensItsMeetingAndNamesNothing() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let id = try await finished(rig)
        _ = try await rig.temporary.store.renameMeeting(id: id, title: "Pay review", at: rig.date.value)
        rig.coordinator.summaryWritten(id)
        let toast = try #require(rig.toasts.last)
        #expect(toast.key == "meeting.summary")
        #expect(toast.title == "Meeting summary ready")
        #expect(toast.detail == nil && toast.announcement == nil, "the meeting is not named")
        #expect(toast.tier == .p2 && toast.role == .info && toast.life == nil)
        #expect(toast.primary?.title == "Open" && toast.secondary == nil)
        #expect(rig.notices.isEmpty)
        #expect(await rig.choose(.open, on: MeetingToasts.summaryKey))
        #expect(rig.opened == [id])
        #expect(rig.announcements.isEmpty)
    }

    /// A newer summary replaces the toast, and only its own meeting retires it.
    @Test func openingOrDeletingRetiresOnlyThatMeetingsToast() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let first = try await finished(rig)
        let second = try await finished(rig)
        rig.coordinator.summaryWritten(first)
        rig.coordinator.summaryWritten(second)
        #expect(rig.liveToasts == [MeetingToasts.summaryKey: 1])
        rig.coordinator.meetingSeen(first)
        rig.coordinator.meetingTrashed(first)
        #expect(rig.retired.isEmpty)
        rig.coordinator.meetingSeen(second)
        rig.coordinator.meetingSeen(second)
        #expect(rig.retired == [MeetingToasts.summaryKey])

        rig.coordinator.summaryWritten(first)
        await MeetingPageModel(
            id: first,
            context: MeetingPageContext(
                store: rig.temporary.store, coordinator: rig.coordinator, languageSupport: { _ in .live },
                echoModel: { .notDownloaded }, downloadEchoModel: {}, openMeetingAudio: {}, onChanged: {})
        ).delete()
        #expect(rig.liveToasts.isEmpty, "Delete on its page")
        // A button kept from before does not open a meeting in Trash.
        #expect(await rig.choose(.open, onToastAt: 2))
        #expect(rig.opened.isEmpty)
    }

    /// No toast while the meeting's page is in the key window; one that waits goes when that window becomes key.
    @Test func aPageInTheKeyWindowNeedsNoToast() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let id = try await finished(rig)
        let other = try await finished(rig)
        let window = PageWindow()
        let page = Self.page(rig, id, window: window)
        page.start()
        defer { page.stop() }

        // Shown behind another app: the toast posts, and goes when the window becomes key.
        rig.coordinator.summaryWritten(id)
        #expect(rig.toasts.count == 1)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: NSWindow())
        #expect(rig.liveToasts.count == 1, "another window became key")
        window.key = true
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        #expect(rig.liveToasts.isEmpty)

        rig.coordinator.summaryWritten(id)
        #expect(rig.toasts.count == 1, "the person is looking at it")
        rig.coordinator.summaryWritten(other)
        #expect(rig.toasts.count == 2, "another meeting's summary still says so")

        // The page left the screen.
        page.stop()
        rig.coordinator.summaryWritten(id)
        #expect(rig.toasts.count == 3)
        // Opening it again in the key window takes the toast away without a new key notification.
        page.start()
        #expect(rig.liveToasts.isEmpty)
    }

    /// Through the real notice center: a summary that finishes while the person is away shows again when they are back,
    /// with its Open still working.
    @Test func aSummaryReadyWhileAwayShowsAgainOnReturn() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let id = try await finished(rig)
        let clock = TestClock()
        let start = clock.now
        let now: @MainActor () -> TimeInterval = {
            let parts = start.duration(to: clock.now).components
            return 10 + Double(parts.seconds) + Double(parts.attoseconds) / 1e18
        }
        let lastInput = MeetingBox<TimeInterval>(0)
        let center = NoticeCenter(
            .init(
                clock: now, announce: { _ in }, idleSeconds: { now() - lastInput.value },
                sleep: { try await clock.sleep(for: $0) }, defaults: LibraryTestStore.defaults()))
        let toast = NoticeCenterTests.FakeToast()
        center.toast = toast
        rig.coordinator.onToast = { _, feature in center.postToast(feature) }
        rig.coordinator.onRetireToast = { center.retireToast(key: $0) }

        rig.coordinator.summaryWritten(id)
        try #require(toast.shown?.notice.title == "Meeting summary ready")
        try #require(await eventually { clock.sleepers == 2 })
        clock.advance(by: .seconds(6))
        try #require(await eventually { toast.shown == nil })
        lastInput.set(now() + 1)
        var again: NoticeQueue.Shown?
        for _ in 0..<4 where again == nil {
            _ = await eventually { clock.sleepers > 0 }
            clock.advance(by: .seconds(1))
            _ = await eventually { toast.shown != nil }
            again = toast.shown
        }
        let shown = try #require(again)
        #expect(center.featureToast(for: shown.notice)?.primary?.title == "Open")
        center.actOnCard(shown.notice, presentationID: shown.presentationID, surface: shown.surface)
        await rig.coordinator.toastWork?.value
        #expect(rig.opened == [id])
        #expect(toast.shown == nil)
    }
}
