import AppKit
import HaloCore
import HaloData
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// Mark Moment (add-notch-meetings D14): the press, its toast and Undo, the shortcut that is Halo's only while a meeting
/// records, and the mark on the page and in the export.
@MainActor @Suite(.serialized) struct MeetingMarkMomentTests {
    private func start(_ rig: MeetingRig) async throws -> String {
        rig.coordinator.callActivityChanged(MeetingRig.zoom())
        await rig.coordinator.perform(.record)
        return try #require(rig.coordinator.currentMeetingID)
    }

    private func press(_ rig: MeetingRig) async {
        rig.coordinator.markMoment()
        await rig.coordinator.toastWork?.value
    }

    private func marks(_ rig: MeetingRig, _ id: String) async throws -> [Int] {
        try await rig.temporary.store.meetingMarks(meetingID: id).map(\.atMs)
    }

    private func finish(_ rig: MeetingRig) async {
        await rig.coordinator.stop(reason: .owner)
        _ = await rig.until { rig.coordinator.postPass.isIdle }
        rig.remove()
    }

    @Test func aPressStoresItsTimeAndOffersUndo() async throws {
        let rig = try await MeetingRig()
        let id = try await start(rig)
        await rig.tick(4)
        await press(rig)
        #expect(try await marks(rig, id) == [4_000])
        let toast = try #require(rig.toasts.last)
        #expect(toast.key == "meeting.mark" && toast.title == "Moment marked")
        #expect(toast.tier == .p1 && toast.role == .info && toast.life == nil)
        #expect(toast.primary?.title == "Undo" && toast.secondary == nil)
        #expect(!rig.notices.contains { $0.message == "Moment marked" })

        // A double press is the same mark, with no second toast.
        let toasts = rig.toasts.count
        await rig.tick()
        await press(rig)
        #expect(try await marks(rig, id) == [4_000])
        #expect(rig.toasts.count == toasts)
        await rig.tick(2)
        await press(rig)
        #expect(try await marks(rig, id) == [4_000, 7_000])

        // Undo takes back the mark its own toast named, also after a newer one.
        let first = try #require(toast.primary)
        #expect(first.perform())
        await rig.coordinator.toastWork?.value
        #expect(try await marks(rig, id) == [7_000])
        await finish(rig)
    }

    @Test func nothingIsMarkedWithoutARecordingMeeting() async throws {
        let rig = try await MeetingRig()
        await press(rig)
        #expect(rig.toasts.isEmpty)
        let id = try await start(rig)
        await rig.tick(3)
        await rig.coordinator.pause()
        let toasts = rig.toasts.count
        await press(rig)
        #expect(try await marks(rig, id).isEmpty)
        #expect(rig.toasts.count == toasts)
        // The first press after Resume counts, though the resumed state is only just being written.
        await rig.coordinator.resume()
        await press(rig)
        #expect(try await marks(rig, id).count == 1)
        await rig.coordinator.stop(reason: .owner)
        await press(rig)
        #expect(try await marks(rig, id).count == 1)
        _ = await rig.until { rig.coordinator.postPass.isIdle }
        rig.remove()
    }

    /// A press right before Stop is not lost to the save that follows it.
    @Test func aPressJustBeforeStopIsKept() async throws {
        let rig = try await MeetingRig()
        let id = try await start(rig)
        await rig.tick(3)
        rig.coordinator.markMoment()
        await rig.coordinator.stop(reason: .owner)
        #expect(try await marks(rig, id) == [3_000])
        #expect(rig.toasts.contains { $0.key == MeetingToasts.markKey })
        await finish(rig)
    }

    /// A meeting resumed after an automatic stop goes on after the part it already had, and so do its marks.
    @Test func aMarkAfterResumeCountsTheEarlierPart() async throws {
        let rig = try await MeetingRig()
        let id = try await start(rig)
        await rig.tick(5)
        rig.coordinator.callActivityChanged(.idle)
        await rig.tick(11)
        try #require(rig.coordinator.currentMeetingID == nil)
        let earlier = try #require(try await rig.meeting(id)?.durationMs)
        rig.advanceDate(30)
        #expect(await rig.choose(.resume))
        try #require(rig.coordinator.currentMeetingID == id)
        await rig.tick(2)
        await press(rig)
        #expect(try await marks(rig, id) == [earlier + 30_000 + 2_000])
        await finish(rig)
    }

    /// The chord is registered exactly while a meeting records: not at launch, not while paused, not from the moment
    /// Stop is chosen, and not after Halo quits.
    @Test func theChordIsHalosOnlyWhileRecording() async throws {
        let rig = try await MeetingRig(gateFinishes: true)
        var log: [String] = []
        let shortcut = MarkMomentShortcut(
            registration: .init(register: { _ in log.append("register") }, unregister: { log.append("unregister") }),
            onPress: {})
        rig.coordinator.onCanMark = { shortcut.setRecording($0) }
        #expect(!shortcut.isRegistered)
        rig.coordinator.callActivityChanged(MeetingRig.zoom())
        #expect(!shortcut.isRegistered, "an offer is no recording")
        await rig.coordinator.perform(.record)
        #expect(shortcut.isRegistered)
        // A dictation inside the meeting leaves it alone.
        rig.coordinator.dictationSignal(.keyDown(sessionID: UUID(), uptimeNanoseconds: 1))
        #expect(shortcut.isRegistered)
        await rig.coordinator.pause()
        #expect(!shortcut.isRegistered)
        await rig.coordinator.resume()
        #expect(shortcut.isRegistered)
        rig.gated?.holdFinishes()
        let stop = Task { await rig.coordinator.stop(reason: .owner) }
        #expect(await rig.until { rig.gated?.heldFinishes ?? 0 > 0 })
        #expect(!shortcut.isRegistered, "gone at once, not when the save is done")
        rig.gated?.releaseFinishes()
        await stop.value
        #expect(log == ["register", "unregister", "register", "unregister"])

        await rig.coordinator.start(source: .manual)
        #expect(shortcut.isRegistered)
        rig.coordinator.applicationWillTerminate()
        #expect(!shortcut.isRegistered)
        await finish(rig)
    }

    // MARK: The page and the export

    @Test func theMarkIsOnThePageAndRemoveUndoesAndRedoes() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let id = try await store.finishedMeeting(at: date, turns: MeetingSummarizerTests.turns)
        let words = try #require(try await store.meetingSegments(id: id).dropFirst().first)
        try await store.setMeetingState(id: id, .recording, endedAt: nil, durationMs: nil, autoStopReason: nil)
        _ = try #require(try await store.addMeetingMark(meetingID: id, atMs: words.startMs + 500, at: date))
        try await store.setMeetingState(id: id, .done, endedAt: date, durationMs: 60_000, autoStopReason: nil)

        let page = MeetingPageModel(
            id: id,
            context: MeetingPageContext(
                store: store, coordinator: nil, languageSupport: { _ in .live }, echoModel: { .downloaded },
                downloadEchoModel: {}, openMeetingAudio: {}, onChanged: {}))
        let undo = UndoManager()
        page.undoManager = undo
        await page.refresh()
        func marked() -> [Int] {
            (page.state?.items ?? []).enumerated().compactMap { index, item in
                if case .mark = item { index } else { nil }
            }
        }
        func shows(_ expected: [Int]) async throws -> Bool {
            for _ in 0..<400 {
                if marked() == expected { return true }
                try await Task.sleep(for: .milliseconds(5))
            }
            return false
        }
        #expect(marked() == [1], "before the words being said then")
        guard case .mark(let mark)? = page.state?.items[1] else {
            Issue.record("no mark on the page")
            return
        }
        let state = try #require(page.state)
        let text = MeetingExport.markdown(state, summary: nil)
        #expect(text.contains("\n*\(mark.text)*\n"))
        let lines = text.components(separatedBy: "\n")
        let line = try #require(lines.firstIndex(of: "*\(mark.text)*"))
        #expect(line < lines.firstIndex { $0.contains("send the budget") } ?? 0)
        #expect(MeetingExport.pdfText(state, summary: nil).string.contains(mark.text))

        page.actions.removeMark(mark.id)
        #expect(try await shows([]))
        #expect(undo.undoActionName == "Remove Mark")
        undo.undo()
        #expect(try await shows([1]))
        #expect(try await store.meetingMarks(meetingID: id).map(\.id) == [mark.id], "the same mark is back")
        #expect(undo.redoActionName == "Remove Mark")
        undo.redo()
        #expect(try await shows([]))
        undo.undo()
        #expect(try await shows([1]))
    }
}
