import AVFoundation
import AppKit
import Foundation
import HaloCore
import HaloUI
import SwiftUI
import Synchronization
import Testing

@testable import Halo
@testable import HaloData

/// Meetings in the main window (add-meeting-capture D16, task 10.6) over a temporary store: the owner seam pushes the
/// meeting page once the library opens meetings, the empty state's Record Now, meetings in the lists, search and
/// Trash, the page's renames with Undo, Delete, and a 3,000-segment meeting that builds only the rows near the
/// visible range.
@MainActor @Suite(.serialized) struct LibraryMeetingTests {
    private final class Changes {
        var count = 0
    }

    private func context(_ store: LocalStore, changes: Changes = Changes()) -> MeetingPageContext {
        MeetingPageContext(
            store: store, coordinator: nil, languageSupport: { _ in .live }, echoModel: { .notDownloaded },
            downloadEchoModel: {}, openMeetingAudio: {}, onChanged: { changes.count += 1 })
    }

    private func meeting(_ store: LocalStore, title: String? = "Weekly sync", said: String? = nil) async throws
        -> String
    {
        let id = try await store.createMeeting(
            createdAt: Date(), title: title, sourceApp: "Zoom", inPerson: false, language: "en",
            calendarSeriesKey: nil, occurrenceDate: nil)
        if let said {
            try await store.insertLiveSegments(
                meetingID: id, track: .others, segments: [MeetingSegmentDraft(startMs: 0, endMs: 1_800, text: said)],
                onSpeakers: false)
        }
        try await store.setMeetingState(id: id, .done, endedAt: Date(), durationMs: 60_000, autoStopReason: nil)
        return id
    }

    private func library(_ store: LocalStore) async -> LibraryWindowModel {
        let model = LibraryWindowModel(store: store, defaults: LibraryTestStore.defaults())
        await model.storeOpened()
        return model
    }

    // MARK: The seam and the lists

    @Test func theMeetingPageIsPushedOnceTheLibraryOpensMeetings() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let model = await library(temporary.store)
        let owner = LibraryOwnerViews.make(library: model, dictations: nil)
        #expect(owner(.item(.meeting, "m")) == nil)
        model.meetingPages = context(temporary.store)
        #expect(owner(.item(.meeting, "m")) != nil)
        // The Meetings section root is the library's own list.
        #expect(owner(.section(.meetings)) == nil)
        #expect(!LibraryOwnerViews.sections.contains(.meetings))

        model.showMeeting("m")
        #expect(model.state.destination == .section(.meetings))
        #expect(model.state.path == [.item(.meeting, "m")])
    }

    @Test func theOpenMeetingPageRefreshesAndClearsReplayAsAudioIsDeleted() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let created = Date()
        let id = try await store.createMeeting(
            createdAt: created, title: "Recorded call", sourceApp: nil, inPerson: false, language: "en",
            calendarSeriesKey: nil, occurrenceDate: nil)
        for track in MeetingTrack.allCases {
            try await store.beginMeetingJournal(
                id: id, track: track, startOffsetMs: 0, createdAt: created, audioExpiresAt: nil)
            try await store.appendMeetingAudio(
                id: id, track: track, samples: Array(repeating: 0.5, count: SpeechAudioFormat.sampleRate / 2))
            try await store.finishMeetingJournal(id: id, track: track)
        }
        try await store.setMeetingState(id: id, .done, endedAt: Date(), durationMs: 500, autoStopReason: nil)

        let output = PlaybackOutput()
        let playback = MeetingPlaybackController(
            queue: MeetingPlaybackQueue(output: output), defaults: LibraryTestStore.defaults())
        var context = self.context(store)
        context.playback = playback
        await store.setMeetingPlaybackInvalidationHandler { [weak playback] in playback?.invalidate($0) }
        let page = MeetingPageModel(id: id, context: context)
        page.start()
        defer { page.stop() }
        try #require(await eventually { playback.ready && !playback.secondaryWaveformLevels(columns: 4).isEmpty })
        #expect(playback.state?.meetingTracks == true)
        playback.play()
        try #require(await eventually { output.buffers != nil })
        let pair = try #require(output.buffers)
        #expect(pair.0.floatChannelData?[0][0] ?? 0 > 0)
        #expect(pair.1.floatChannelData?[0][0] ?? 0 > 0)

        let record = try #require(try await store.meeting(id: id))
        let others = try #require(record.recordings.first { $0.track == .others })
        try await store.deleteRecording(id: others.id)
        #expect(!playback.isPlaying)
        #expect(output.buffers == nil)
        #expect(pair.0.floatChannelData?[0][0] == 0 && pair.1.floatChannelData?[0][0] == 0)
        try #require(await eventually { playback.ready && playback.secondaryWaveformLevels(columns: 4).isEmpty })

        await store.close()
        try #require(await eventually { page.state == nil })
        #expect(!playback.ready)
    }

    /// A summary's citation plays both sides from its moment, and Redact on the page silences that moment in both
    /// tracks and takes the summary with it (add-meeting-notes).
    @Test func aCitationPlaysItsMomentUntilThePageRedactsIt() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let created = Date()
        let id = try await meetingWithAudio(store, at: created)
        let input = try #require(try await store.meetingSummaryInput(id: id))
        let segment = try #require(input.segments.first)
        try await store.saveMeetingSummary(
            .init(
                template: "general", modelID: "m", milliseconds: 1, droppedLines: 0,
                lines: [.init(kind: .decision, text: "Ship on Monday", segmentIDs: [segment.id])]),
            for: input, at: created)

        let output = PlaybackOutput()
        let playback = MeetingPlaybackController(
            queue: MeetingPlaybackQueue(output: output), defaults: LibraryTestStore.defaults())
        var context = self.context(store)
        context.playback = playback
        await store.setMeetingPlaybackInvalidationHandler { [weak playback] in playback?.invalidate($0) }
        let page = MeetingPageModel(id: id, context: context)
        page.start()
        defer { page.stop() }
        try #require(await eventually { playback.ready })
        page.play(from: .init(id: "c", segmentIDs: [segment.id], startMilliseconds: segment.startMs, quote: nil))
        try #require(await eventually { output.buffers != nil })
        #expect(output.buffers?.0.floatChannelData?[0][0] ?? 0 > 0.4)
        #expect(output.buffers?.1.floatChannelData?[0][0] ?? 0 > 0.2)

        await page.redact(segment.id)
        #expect(page.redactFailure == nil && output.buffers == nil)
        #expect(try await store.meetingSummary(meetingID: id) == nil)
        #expect(try await store.meetingSummaryInput(id: id)?.segments.isEmpty ?? true)
        try #require(await eventually { playback.ready })
        page.play(from: .init(id: "c", segmentIDs: [segment.id], startMilliseconds: segment.startMs, quote: nil))
        try #require(await eventually { output.buffers != nil })
        #expect(output.buffers?.0.floatChannelData?[0][0] == 0 && output.buffers?.1.floatChannelData?[0][0] == 0)
    }

    /// Every way a redaction can end says no more than the store knows.
    @Test func aRedactionSaysOnlyWhatTheStoreKnows() {
        typealias Failure = MeetingPageModel.RedactFailure
        #expect(Failure(MeetingRedactionFailure.cleanupLeft) == .cleanupLeft)
        #expect(Failure(MeetingRedactionFailure.unknown) == .unknown)
        #expect(Failure(StoreError.conflict) == .transcriptChanged)
        #expect(Failure(StoreError.fileSystem) == .nothingErased && Failure(CancellationError()) == .nothingErased)
        for failure in [Failure.nothingErased, .transcriptChanged, .inTrash, .unknown] {
            #expect(!failure.title.contains("erased"))
        }
    }

    @Observable @MainActor final class ShownMeeting {
        var state: MeetingViewState
        init(_ state: MeetingViewState) { self.state = state }
    }

    /// A new final transcript takes the line away while Redact asks about it, so the question goes too.
    @Test func theRedactSheetClosesWhenItsLineIsGone() async throws {
        struct Page: View {
            var shown: ShownMeeting
            let line: String
            var body: some View {
                MeetingView(state: shown.state, actions: MeetingViewActions(), dialog: .redact(segmentID: line))
            }
        }
        let shown = ShownMeeting(MeetingViewState.make(MeetingFixtures.input(.final)))
        let line = try #require(
            shown.state.items.lazy.compactMap { if case .row(let row) = $0 { row.id } else { nil } }.first)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: Page(shown: shown, line: line))
        window.orderFront(nil)
        defer { window.close() }
        try #require(await eventually { window.attachedSheet != nil })
        shown.state.items.removeAll { if case .row(let row) = $0 { row.id == line } else { false } }
        #expect(await eventually { window.attachedSheet == nil })
    }

    private func meetingWithAudio(_ store: LocalStore, at created: Date) async throws -> String {
        let id = try await store.createMeeting(
            createdAt: created, title: "Recorded call", sourceApp: nil, inPerson: false, language: "en",
            calendarSeriesKey: nil, occurrenceDate: nil)
        for track in MeetingTrack.allCases {
            try await store.beginMeetingJournal(
                id: id, track: track, startOffsetMs: 0, createdAt: created, audioExpiresAt: nil)
            // Silence for half a second, then sound for half a second.
            let half = SpeechAudioFormat.sampleRate / 2
            try await store.appendMeetingAudio(
                id: id, track: track,
                samples: Array(repeating: 0, count: half) + Array(repeating: track == .me ? 0.5 : 0.25, count: half))
            try await store.finishMeetingJournal(id: id, track: track)
        }
        try await store.setMeetingState(id: id, .processing, endedAt: created, durationMs: 1_000, autoStopReason: nil)
        try await store.commitFinalTranscript(
            id: id,
            tracks: [
                .me: MeetingTranscript(
                    segments: [.init(startMilliseconds: 500, endMilliseconds: 1_000, text: "We ship on Monday")],
                    engine: .ultra, audioMilliseconds: 1_000, decodeMilliseconds: 1)
            ])
        return id
    }

    /// "The words are erased" needs the store's word that the write committed. A line that is not there proves nothing: a
    /// new final transcript that hears it differently gives it a new id.
    @Test func aRedactionThatFailsSaysWhatIsGone() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let id = try await meetingWithAudio(store, at: Date())
        let segment = try #require(try await store.meetingSegments(id: id).first)
        let page = MeetingPageModel(id: id, context: context(store))
        await page.redact("nowhere")
        #expect(page.redactFailure == .transcriptChanged)
        #expect(try await store.meeting(id: id)?.redactionGeneration == 0)
        page.redactFailure = nil
        _ = try await store.trashMeeting(id: id, at: Date())
        await page.redact(segment.id)
        #expect(page.redactFailure == .inTrash)
        _ = try await store.restoreMeeting(id: id, at: Date())
        #expect(try await store.meetingSegments(id: id).map(\.id) == [segment.id])
        page.redactFailure = nil
        await store.close()
        await page.redact(segment.id)
        #expect(page.redactFailure == .nothingErased)
        try await store.open()
        page.redactFailure = nil
        try FileManager.default.moveItem(
            at: temporary.root.appending(path: "Audio"), to: temporary.root.appending(path: "Elsewhere"))
        await page.redact(segment.id)
        #expect(page.redactFailure == .nothingErased)
        #expect(try await store.meetingSegments(id: id).contains { $0.id == segment.id })
        try FileManager.default.moveItem(
            at: temporary.root.appending(path: "Elsewhere"), to: temporary.root.appending(path: "Audio"))
        // The write commits and the old file cannot be removed.
        page.redactFailure = nil
        let recording = try #require(try await store.meeting(id: id)?.recordings.first)
        try FileManager.default.createDirectory(
            at: temporary.root.appending(path: "Staging/\(recording.id).haloaudio"), withIntermediateDirectories: false)
        await page.redact(segment.id)
        #expect(page.redactFailure == .cleanupLeft)
        #expect(try await store.meetingSegments(id: id).allSatisfy { $0.id != segment.id })
    }

    @Test func meetingPageReplansSilenceSkippingWhenTheTranscriptChanges() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let created = Date()
        let id = try await store.createMeeting(
            createdAt: created, title: "A call with a pause", sourceApp: nil, inPerson: true, language: "en",
            calendarSeriesKey: nil, occurrenceDate: nil)
        try await store.beginMeetingJournal(
            id: id, track: .me, startOffsetMs: 0, createdAt: created, audioExpiresAt: nil)
        try await store.appendMeetingAudio(
            id: id, track: .me, samples: Array(repeating: 0.5, count: 6 * SpeechAudioFormat.sampleRate))
        try await store.finishMeetingJournal(id: id, track: .me)
        try await store.replaceSegments(
            meetingID: id, track: .me,
            with: [.init(startMs: 0, endMs: 1_000, text: "First"), .init(startMs: 4_000, endMs: 6_000, text: "Last")],
            engine: "fixture", ms: 1)
        try await store.setMeetingState(id: id, .done, endedAt: created.addingTimeInterval(6), durationMs: 6_000)

        let output = PlaybackOutput()
        let playback = MeetingPlaybackController(
            queue: MeetingPlaybackQueue(output: output), defaults: LibraryTestStore.defaults())
        var context = self.context(store)
        context.playback = playback
        let page = MeetingPageModel(id: id, context: context)
        page.start()
        defer { page.stop() }
        try #require(await eventually { playback.ready && playback.silences.gaps.count == 1 })
        playback.seek(to: 2)
        playback.setSkipSilences(true)
        #expect(playback.playbackPosition == 2)
        playback.play()
        try #require(await eventually { output.buffers != nil })
        output.playedFrames = 0
        #expect(playback.playbackPosition == 3.5)

        try await store.replaceSegments(
            meetingID: id, track: .me, with: [.init(startMs: 0, endMs: 6_000, text: "Continuous")],
            engine: "fixture", ms: 1)
        try #require(await eventually { playback.silences.gaps.isEmpty && !playback.skipSilences })
        #expect(playback.ready)
        #expect(playback.isPlaying)
        playback.pause()
        await store.close()
    }

    @Test func aDelayedReadCannotReplaceTheNewerMeetingSnapshot() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let id = try await meeting(store, title: "Earlier")
        let earlier = try #require(try await store.meetingPlaybackSnapshot(id: id))
        _ = try await store.renameMeeting(id: id, title: "Current", at: Date())
        let current = try #require(try await store.meetingPlaybackSnapshot(id: id))
        let reader = DelayedMeetingPageStore(earlier: earlier, current: current)
        var context = self.context(store)
        context.store = reader
        let page = MeetingPageModel(id: id, context: context)
        let stale = Task { await page.refresh() }
        try #require(await until { await reader.waiting == 1 })
        await page.refresh()
        #expect(page.input?.title == "Current")
        await reader.finish()
        await stale.value
        #expect(page.input?.title == "Current")
    }

    /// The other order: a read that a newer one overtook ends first and changes nothing, and the newer one still
    /// brings the new meeting. Whoever waited for the first sees the old page until then.
    @Test func anOvertakenReadLeavesThePageToTheNewerOne() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let id = try await meeting(store, title: "Earlier")
        let earlier = try #require(try await store.meetingPlaybackSnapshot(id: id))
        _ = try await store.renameMeeting(id: id, title: "Current", at: Date())
        let current = try #require(try await store.meetingPlaybackSnapshot(id: id))
        let reader = DelayedMeetingPageStore(earlier: earlier, current: current, holdsCurrent: true)
        var context = self.context(store)
        context.store = reader
        let page = MeetingPageModel(id: id, context: context)
        let overtaken = Task { await page.refresh() }
        try #require(await until { await reader.waiting == 1 })
        let newer = Task { await page.refresh() }
        try #require(await until { await reader.waiting == 2 })
        await reader.finish()
        await overtaken.value
        #expect(page.input == nil)
        await reader.finish()
        await newer.value
        #expect(page.input?.title == "Current")
    }

    /// Holds the first read, and with `holdsCurrent` every read, until `finish` ends the oldest one.
    private actor DelayedMeetingPageStore: MeetingPageStore {
        let earlier: MeetingPlaybackSnapshot
        let current: MeetingPlaybackSnapshot
        private let holdsCurrent: Bool
        private var started = false
        private var pending: [() -> Void] = []
        var waiting: Int { pending.count }

        init(earlier: MeetingPlaybackSnapshot, current: MeetingPlaybackSnapshot, holdsCurrent: Bool = false) {
            self.earlier = earlier
            self.current = current
            self.holdsCurrent = holdsCurrent
        }

        func meeting(id: String) async throws -> MeetingRecord? { current.record }

        func meetingPlaybackSnapshot(id: String) async throws -> MeetingPlaybackSnapshot? {
            let snapshot = started ? current : earlier
            guard !started || holdsCurrent else { return snapshot }
            started = true
            await withCheckedContinuation { held in pending.append { held.resume() } }
            return snapshot
        }

        func finish() {
            guard !pending.isEmpty else { return }
            pending.removeFirst()()
        }

        func renameMeeting(id: String, title: String?, at time: Date) async throws -> String? { nil }
        func renameOthersSpeaker(id: String, label: String?, at time: Date) async throws -> String? { nil }
        func undoChangeSet(id: String, at time: Date) async throws -> UndoResult { throw StoreError.conflict }
        func trashMeeting(id: String, at time: Date) async throws -> String { throw StoreError.conflict }
        func nameMeetingSpeakers(meetingID: String, names: [String: String?], at time: Date) async throws -> String? {
            nil
        }
        func removeMeetingMark(id: String) async throws {}
        func restoreMeetingMark(_ mark: MeetingMark) async throws -> Bool { false }
    }

    private final class PlaybackOutput: MeetingAudioOutput {
        var buffers: (AVAudioPCMBuffer, AVAudioPCMBuffer)?
        var rate: Float = 1
        var playedFrames: Int?
        var onInterruption: (@MainActor () -> Void)?
        func setVolume(_ volume: Float, for track: MeetingTrack) {}
        func schedule(
            me: AVAudioPCMBuffer, others: AVAudioPCMBuffer,
            finished: @escaping @MainActor @Sendable (MeetingTrack) -> Void
        ) throws {
            buffers = (me, others)
        }
        func start() throws {}
        func stop() { buffers = nil }
    }

    @Test func recordNowStartsAMeeting() {
        let model = LibraryWindowModel(store: nil, defaults: LibraryTestStore.defaults())
        var recorded: [Bool] = []
        model.host.recordMeeting = { recorded.append($0) }
        model.makeActions().recordMeeting()
        // No meeting shows as open, so the control was Record: it only starts (add-notch-meetings D8).
        #expect(recorded == [false])
        let empty = EmptyStateCopy.section(.meetings, registry: .shipping, keyName: "Fn")
        #expect(empty.action == .recordMeeting)
        #expect(empty.action?.title == "Record Now")
    }

    /// add-notch-meetings D8: the toolbar's Record and Stop Recording hold a stale press. A double-click on Record
    /// starts one meeting: once the button turns to Stop Recording, a press in the next 300 ms does nothing, a fresh
    /// second click of a double-click does nothing, and a press after 300 ms stops, as the button then shows.
    @Test func theToolbarsRecordHoldsADoubleClick() throws {
        @MainActor final class Uptime { var now: TimeInterval = 100 }
        let clock = Uptime()
        let model = LibraryWindowModel(store: nil, defaults: LibraryTestStore.defaults(), uptime: { clock.now })
        var recorded: [Bool] = []
        model.host.recordMeeting = { recorded.append($0) }

        model.recordMeetingPressed(event: nil)
        #expect(recorded == [false])
        clock.now += 0.1
        model.state.snapshot.meetings.append(
            LibraryItem(
                id: "meeting-live", title: "Meeting", createdAt: Date(), kind: .meeting, appName: "Zoom",
                meetingPhase: .recording))
        #expect(model.state.meetingOpen)
        clock.now += 0.15
        model.recordMeetingPressed(event: nil)
        #expect(recorded == [false], "a press 150 ms after Record turned into Stop Recording does nothing")

        clock.now += 0.2
        let double = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseUp, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil, eventNumber: 0,
                clickCount: 2, pressure: 0))
        model.recordMeetingPressed(event: double)
        #expect(recorded == [false], "the second click of a double-click does nothing")
        let stale = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseUp, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime - 30, windowNumber: 0, context: nil, eventNumber: 0,
                clickCount: 2, pressure: 0))
        model.recordMeetingPressed(event: stale)
        #expect(recorded == [false, true], "an old double-click left as the current event is not this press")
    }

    @Test func meetingsAreListedSearchedAndTrashed() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let id = try await meeting(store, said: "the quarterly invoice is late")
        let model = await library(store)
        #expect(model.state.snapshot.meetings.map(\.id) == [id])

        // Search finds the meeting by what was said.
        model.state.lens.query = "quarterly"
        #expect(await eventually { model.state.search?.groups.flatMap(\.rows).map(\.itemID) == [id] })
        model.state.lens.query = ""

        // Trash lists it as a meeting; Restore brings it back with Undo.
        try await store.trashMeeting(id: id, at: Date())
        await model.reload()
        #expect(model.state.snapshot.meetings.isEmpty)
        #expect(model.state.trash.map(\.kind) == [.meeting])
        let undo = UndoManager()
        model.undoManager = { undo }
        model.makeActions().restore([LibraryWindowState.rowID(.meeting, id)])
        #expect(await eventually { model.state.snapshot.meetings.map(\.id) == [id] })
        #expect(model.state.trash.isEmpty)
        #expect(undo.canUndo)
        undo.undo()
        #expect(await eventually { model.state.trash.map(\.id) == [id] })
        #expect(model.state.snapshot.meetings.isEmpty)
        #expect(undo.canRedo)
        undo.redo()
        #expect(await eventually { model.state.snapshot.meetings.map(\.id) == [id] })

        // Delete Now erases it.
        try await store.trashMeeting(id: id, at: Date())
        await model.reload()
        model.makeActions().deleteNow(LibraryWindowState.rowID(.meeting, id))
        #expect(await until { (try? await store.meeting(id: id)) == nil })
    }

    @Test func trashActionsKeepSameIDNoteAndMeetingSeparate() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let id = try await meeting(store)
        try await store.write { db in
            try db.execute(
                sql: "INSERT INTO note (id, created_at, title, body) VALUES (?, ?, 'Note', 'Body')",
                arguments: [id, StoreTime.string(from: Date())])
        }
        let now = Date()
        try await store.trashNote(id: id, at: now)
        try await store.trashMeeting(id: id, at: now)
        let model = LibraryWindowModel(
            store: store, registry: LibraryFixtures.registry, defaults: LibraryTestStore.defaults())
        await model.storeOpened()
        let undo = UndoManager()
        model.undoManager = { undo }
        let note = LibraryWindowState.rowID(.note, id)
        let meeting = LibraryWindowState.rowID(.meeting, id)
        let actions = model.makeActions()
        try #require(Set(model.state.trashRows.map(\.id)) == [meeting, note])
        actions.restore([meeting, note])
        try #require(
            await eventually { model.state.trash.isEmpty && undo.canUndo },
            "Loaded state: \(model.state.load), alert: \(String(describing: model.state.alert))")
        undo.undo()
        try #require(await eventually { model.state.trash.count == 2 })
        actions.deleteNow(meeting)
        try #require(await eventually { model.state.trash.map(\.kind) == [.note] })
        #expect(try await store.meeting(id: id) == nil)
        #expect(try await store.trashRows().map(\.id) == [id])

        model.state.selection = [note]
        actions.deleteNow(meeting)
        actions.deleteNow(id)
        actions.restore([meeting, id])
        #expect(model.state.selection == [note])
        actions.restore([note])
        try #require(await eventually { model.state.snapshot.notes.map(\.id) == [id] })
        #expect(model.state.alert == nil)
    }

    @Test(arguments: [ItemKind.note, .meeting])
    func trashContextMenuTargetsTheClickedKind(kind: ItemKind) async throws {
        let model = LibraryWindowModel(
            store: nil, registry: LibraryFixtures.registry, defaults: LibraryTestStore.defaults())
        model.state = LibraryFixtures.state()
        let id = "shared-id"
        let now = Date()
        model.state.trash = [
            LibraryTrashItem(id: id, title: "Note", trashedAt: now, eraseAt: now, kind: .note),
            LibraryTrashItem(
                id: id, title: "Meeting", trashedAt: now.addingTimeInterval(-1), eraseAt: now, kind: .meeting),
        ]
        model.state.select(.section(.trash))
        let controller = MainWindowController(model: model)
        let window = controller.window
        window.setFrameAutosaveName("")
        defer { window.close() }
        try await waitUntil {
            window.contentView?.layoutSubtreeIfNeeded()
            return collectionTable(in: window)?.numberOfRows == 2
        }
        let table = try #require(collectionTable(in: window))
        let target = LibraryWindowState.rowID(kind, id)
        let sibling = LibraryWindowState.rowID(kind == .note ? .meeting : .note, id)
        let rows = model.state.trashRows
        let index = try #require(rows.firstIndex { $0.id == target })
        let other = try #require(rows.firstIndex { $0.id == sibling })
        let rect = table.rect(ofRow: index)
        let point = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        let click = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        table.selectRowIndexes(IndexSet([index, other]), byExtendingSelection: false)
        try await waitUntil { model.state.selection == [target, sibling] }
        let multiple = try #require(table.menu(for: click))
        #expect(multiple.item(withTitle: "Restore") != nil)
        #expect(multiple.item(withTitle: "Delete Now…") == nil)

        table.selectRowIndexes(IndexSet(integer: other), byExtendingSelection: false)
        try await waitUntil { model.state.selection == [sibling] }
        let menu = try #require(table.menu(for: click))
        let delete = try #require(menu.item(withTitle: "Delete Now…"))
        #expect(model.state.alert == nil)
        menu.performActionForItem(at: menu.index(of: delete))
        #expect(model.state.alert == .deleteNow(id: id, kind: kind))
        #expect(!window.isVisible)
    }

    @Test(arguments: [ItemKind.note, .meeting])
    func aSecondOwnerCanRestoreBeforeTrashConfirmation(kind: ItemKind) async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let id: String
        if kind == .meeting {
            id = try await meeting(store)
            try await store.trashMeeting(id: id, at: Date())
        } else {
            id = try await store.insertNote(title: "Note", body: "Body", createdAt: Date())
            try await store.trashNote(id: id, at: Date())
        }
        let model = LibraryWindowModel(
            store: store, registry: LibraryFixtures.registry, defaults: LibraryTestStore.defaults())
        await model.storeOpened()
        let key = LibraryWindowState.rowID(kind, id)
        let undo = UndoManager()
        model.undoManager = { undo }
        let other = try await temporary.reopened()
        if kind == .meeting {
            try await other.restoreMeeting(id: id, at: Date())
        } else {
            try await other.restoreNote(id: id, at: Date())
        }
        try #require(model.state.trash.map(\.id) == [id])
        let unrelated = LibraryWindowState.rowID(.note, "another-id")
        model.state.selection = [unrelated]
        model.makeActions().deleteNow(key)
        try #require(await eventually { model.state.trash.isEmpty })
        #expect(model.state.selection == [unrelated])
        #expect(model.state.snapshot.items(of: [kind]).map(\.id) == [id])
        #expect(!undo.canUndo)
        #expect(model.state.alert == nil)
    }

    // MARK: The page

    @Test func renameAndUndoThroughTheWindowsUndoManager() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let id = try await meeting(store)
        let changes = Changes()
        let model = MeetingPageModel(id: id, context: context(store, changes: changes))
        let undo = UndoManager()
        model.undoManager = undo
        await model.refresh()
        await model.rename("Planning")
        #expect(try await store.meeting(id: id)?.title == "Planning")
        #expect(changes.count == 1)
        #expect(undo.canUndo)
        #expect(undo.undoActionName == "Rename Meeting")
        undo.undo()
        #expect(await until { (try? await store.meeting(id: id))?.title == "Weekly sync" })
        #expect(await eventually { model.state?.title == "Weekly sync" })
        #expect(undo.canRedo)
        undo.redo()
        #expect(await until { (try? await store.meeting(id: id))?.title == "Planning" })

        await model.renameCallAudio("Dana")
        #expect(try await store.meeting(id: id)?.speakerOthers == "Dana")
        undo.undo()
        #expect(await until { (try? await store.meeting(id: id))?.speakerOthers == nil })
    }

    @Test func deleteTrashesTheMeetingAndPopsThePage() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let id = try await meeting(store)
        let changes = Changes()
        let model = MeetingPageModel(id: id, context: context(store, changes: changes))
        var popped = 0
        model.onDeleted = { _ in popped += 1 }
        await model.refresh()
        await model.delete()
        #expect(popped == 1)
        #expect(changes.count == 1)
        #expect(try await store.meeting(id: id)?.trashedAt != nil)
        #expect(try await store.libraryRows(.meeting).isEmpty)
    }

    @Test func undoDeleteRestoresTheMeetingAfterThePageIsGone() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let id = try await meeting(store, said: "the quarterly invoice is late")
        let model = await library(store)
        let undo = UndoManager()
        model.undoManager = { undo }
        model.showMeeting(id)
        var page: MeetingPageModel? = MeetingPageModel(id: id, context: context(store))
        page?.connectDeletion(to: model)
        await page?.delete()
        page = nil
        #expect(model.state.path.isEmpty)
        #expect(try await store.trashRows().map(\.id) == [id])
        #expect(try await store.search(.meeting, query: "quarterly").isEmpty)
        // This fixture does not wire the app's onChanged library refresh. Observe the deletion before waiting
        // on the Undo reload, so the pre-delete snapshot cannot satisfy the restoration check.
        await model.reload()
        try #require(model.state.snapshot.meetings.isEmpty)
        #expect(undo.undoActionName == "Delete Meeting")
        undo.undo()
        try #require(await eventually { model.state.snapshot.meetings.map(\.id) == [id] })
        #expect(try await store.search(.meeting, query: "quarterly") == [id])
        #expect(undo.canRedo)
        undo.redo()
        #expect(await eventually { model.state.trash.map(\.id) == [id] })
    }

    /// Spec scenario "Long meeting": the first rows show within 500 ms and only the rows near the visible range are
    /// built, in the main window's item column.
    @Test func longMeetingShowsItsFirstRowsQuicklyAndBuildsOnlyVisibleRows() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let id = try await store.createMeeting(
            createdAt: Date(), title: "All hands", sourceApp: nil, inPerson: false, language: "en",
            calendarSeriesKey: nil, occurrenceDate: nil)
        for (track, offset) in [(MeetingTrack.me, 0), (.others, 2_000)] {
            let drafts = (0..<1_500).map { index in
                MeetingSegmentDraft(
                    startMs: index * 4_000 + offset, endMs: index * 4_000 + offset + 1_800,
                    text: "Segment \(index) on \(track.rawValue) with a few more words to wrap")
            }
            try await store.insertLiveSegments(meetingID: id, track: track, segments: drafts, onSpeakers: false)
        }
        try await store.setMeetingState(id: id, .done, endedAt: Date(), durationMs: 6_000_000, autoStopReason: nil)
        #expect(try await store.meetingSegments(id: id).count == 3_000)

        let built = Mutex(Set<String>())
        let page = MeetingPageModel(id: id, context: context(store))
        page.rowAppeared = { id in built.withLock { _ = $0.insert(id) } }
        var library = LibraryFixtures.shipped(.section(.meetings))
        library.path = [.item(.meeting, id)]
        let window = LibraryFixtures.window(library) { ref in
            ref == .item(.meeting, id) ? AnyView(PageColumn(page: page)) : nil
        }
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.makeKeyAndOrderFront(nil)
        // As the live page does on appear: the clock runs from the read to the first rows.
        let started = ContinuousClock.now
        await page.refresh()
        #expect(await eventually { !built.withLock { $0.isEmpty } })
        let elapsed = ContinuousClock.now - started
        #expect(elapsed <= timingBudget(.milliseconds(500)), "first rows after \(elapsed)")
        // Let layout settle, then count: only the rows near the visible range were built.
        try await Task.sleep(for: .milliseconds(200))
        let count = built.withLock { $0.count }
        #expect(count > 0)
        #expect(count < 200, "built \(count) of 3,000 rows")
    }

    @Test func meetingCitationScrollsToTheOriginalTranscriptRow() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let id = try await meeting(store)
        let drafts = (0..<240).map { index in
            MeetingSegmentDraft(startMs: index * 100, endMs: index * 100 + 50, text: "Transcript row \(index)")
        }
        try await store.replaceSegments(meetingID: id, track: .me, with: drafts, engine: "test", ms: 1)
        let target = try #require(try await store.meetingSegments(id: id).last?.id)
        let page = MeetingPageModel(id: id, context: context(store))
        let built = Mutex(Set<String>())
        page.rowAppeared = { id in built.withLock { _ = $0.insert(id) } }
        await page.refresh()
        let state = try #require(page.state)
        try #require(state.items.contains { $0.id == "row:" + target })
        let window = NSWindow(
            contentViewController: NSHostingController(
                rootView: MeetingItemColumn(state: state, actions: page.actions, citedSegmentID: target)))
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 900, height: 420))
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        #expect(await eventually { built.withLock { $0.contains(target) } })
        let scroll = try #require(Self.meetingScrollView(in: window.contentView))
        #expect(scroll.contentView.bounds.minY > 200)
    }

    /// Opening a meeting reads it: the title is not put into editing with its text selected (task 11.2). Pages open
    /// one after another in both appearances, as the snapshot run opens them.
    @Test func openingAPageLeavesTheTitleAlone() async throws {
        let pages: [MeetingFixtures.Page] = [.final, .final, .recording, .writing, .writing]
        for (index, page) in pages.enumerated() {
            let window = MeetingFixtures.window(page)
            window.animationBehavior = .none
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: index.isMultiple(of: 2) ? .aqua : .darkAqua)
            window.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .milliseconds(800))
            #expect(!(window.firstResponder is NSText), "\(page) \(index) title is editing")
            window.orderOut(nil)
            window.close()
        }
    }

    /// A live page opens at its newest row; a finished one at its header (task 11.2).
    @Test func livePagesOpenAtTheNewestRow() async throws {
        for (page, atEnd) in [(MeetingFixtures.Page.recording, true), (.final, false)] {
            let window = MeetingFixtures.window(page)
            window.animationBehavior = .none
            window.isReleasedWhenClosed = false
            // A short window, so every page is taller than its column.
            window.setContentSize(NSSize(width: 900, height: 420))
            window.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .milliseconds(800))
            let scroll = try #require(Self.meetingScrollView(in: window.contentView))
            let document = try #require(scroll.documentView)
            let visible = scroll.contentView.bounds
            let hidden = document.frame.height - visible.maxY
            #expect(document.frame.height > visible.height, "\(page) fits, so it proves nothing")
            #expect((hidden < 2) == atEnd, "\(page) leaves \(hidden) pt below")
            window.orderOut(nil)
            window.close()
        }
    }

    /// The page column over a page model, as the live owner view draws it.
    private struct PageColumn: View {
        let page: MeetingPageModel

        var body: some View {
            if let state = page.state {
                MeetingItemColumn(state: state, actions: page.actions)
            } else {
                Color.clear
            }
        }
    }

    /// The widest scroll view in the window: the page's, not the sidebar's, which can be the taller one.
    private static func meetingScrollView(in view: NSView?) -> NSScrollView? {
        scrollViews(in: view).max { ($0.documentView?.frame.width ?? 0) < ($1.documentView?.frame.width ?? 0) }
    }

    private static func scrollViews(in view: NSView?) -> [NSScrollView] {
        guard let view else { return [] }
        let own = (view as? NSScrollView).map { [$0] } ?? []
        return own + view.subviews.flatMap { scrollViews(in: $0) }
    }

    private func until(_ condition: () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return await condition()
    }
}
