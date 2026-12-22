import Foundation
import HaloCore
import HaloData
import HaloPlatform
import HaloUI
import Observation
import Testing

@testable import Halo

/// Which meetings and tracks the final pass tells speakers apart (add-meeting-speakers task 1.8, D11): the setting and
/// the model at the start decide, and the decision stays with the meeting through Redo.
@MainActor @Suite(.serialized) struct MeetingSpeakerPassTests {
    private func call(_ rig: MeetingRig) async throws -> String {
        rig.coordinator.callActivityChanged(MeetingRig.zoom(output: true))
        await rig.coordinator.perform(.record)
        let id = try #require(rig.coordinator.currentMeetingID)
        try await speak(rig, callAudio: true)
        return id
    }

    private func room(_ rig: MeetingRig) async throws -> String {
        await rig.coordinator.start(source: .manual)
        let id = try #require(rig.coordinator.currentMeetingID)
        try await speak(rig, callAudio: false)
        return id
    }

    /// Two seconds on the microphone, and on the call audio for a call, so every track has frames: the final pass
    /// reads only a track with audio, and the Speakers sheet offers a rerun only while that audio is kept.
    private func speak(_ rig: MeetingRig, callAudio: Bool) async throws {
        let mic = try #require(rig.mics.first)
        mic.yield(TimedChunk(samples: Array(repeating: 0.25, count: 32_000), hostTime: rig.host.value))
        try #require(await rig.until { rig.coordinator.level > MicrophoneCapture.floor })
        if callAudio {
            let system = try #require(rig.systems.first)
            let micLevel = rig.coordinator.level
            system.yield(TimedChunk(samples: Array(repeating: 0.5, count: 32_000), hostTime: rig.host.value))
            try #require(await rig.until { rig.coordinator.level > micLevel })
        }
        await rig.tick(2)
    }

    private func settle(_ rig: MeetingRig) async {
        await rig.coordinator.stop(reason: .owner)
        _ = await rig.until { rig.coordinator.postPass.isIdle }
    }

    /// The `separateSpeakers` of each final pass session, by track.
    private func separated(_ rig: MeetingRig) -> [(MeetingTrack?, Bool?)] {
        rig.speech.snapshot.begins.filter { $0.kind == .meetingRepass }.map { ($0.track, $0.separateSpeakers) }
    }

    @Test(arguments: [(true, true), (true, false), (false, true), (false, false)])
    func theFlagFollowsTheSettingAndTheModelAtTheStart(setting: Bool, ready: Bool) async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.settings.separateSpeakers = setting
        rig.speakerModelReady = ready
        let id = try await call(rig)
        // A change during the meeting does not change it.
        rig.settings.separateSpeakers.toggle()
        rig.speakerModelReady.toggle()
        #expect(try await rig.meeting(id)?.comparesVoices == (setting && ready))
        await settle(rig)
    }

    @Test func aCallSeparatesTheOthersTrackOnly() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.speakerModelReady = true
        let id = try await call(rig)
        await settle(rig)
        let sessions = separated(rig)
        #expect(sessions.count == 2)
        #expect(sessions.contains { $0.0 == .others && $0.1 == true })
        #expect(sessions.contains { $0.0 == .me && $0.1 == nil })
        #expect(try await rig.meeting(id)?.state == .done)
    }

    @Test func inPersonTheRoomTrackIsSeparated() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.speakerModelReady = true
        let id = try await room(rig)
        await settle(rig)
        #expect(try await rig.meeting(id)?.inPerson == true)
        #expect(separated(rig).map(\.1) == [true])
    }

    @Test func aMeetingRecordedBeforeTheDownloadIsNotSeparatedEvenOnRedo() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let id = try await call(rig)
        await settle(rig)
        rig.speakerModelReady = true
        await rig.coordinator.redoFinalTranscript(meetingID: id)
        _ = await rig.until { rig.coordinator.postPass.isIdle && separated(rig).count == 4 }
        #expect(separated(rig).count == 4)
        #expect(separated(rig).allSatisfy { $0.1 == nil })

        // Tell Speakers Apart sets the flag with its Redo, and that pass separates.
        await rig.coordinator.redoFinalTranscript(meetingID: id, comparesVoices: true)
        _ = await rig.until { rig.coordinator.postPass.isIdle && separated(rig).count == 6 }
        #expect(separated(rig).suffix(2).contains { $0.0 == .others && $0.1 == true })
    }

    @Test func theSpeakerIndexReachesTheStore() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.speakerModelReady = true
        rig.speech.script { state in
            state.repass[.others] = .success([
                LiveTranscriptSegment(startMilliseconds: 0, endMilliseconds: 400, text: "Hi Cameron.", speaker: 0),
                LiveTranscriptSegment(startMilliseconds: 400, endMilliseconds: 800, text: "Hi Jon.", speaker: 1),
                LiveTranscriptSegment(startMilliseconds: 800, endMilliseconds: 900, text: "Shall we?", speaker: 0),
            ])
        }
        let id = try await call(rig)
        await settle(rig)
        let speakers = try await rig.temporary.store.meetingSpeakers(id: id)
        #expect(speakers.map(\.ordinal) == [1, 2])
        let others = try await rig.temporary.store.meetingSegments(id: id).filter { $0.track == .others }
        #expect(others.map(\.speakerID) == [speakers[0].id, speakers[1].id, speakers[0].id])
    }

    // MARK: The Speakers sheet (task 1.11)

    private func page(
        _ rig: MeetingRig, _ id: String, speakerModel: @escaping @MainActor () -> MeetingEchoState = { .downloaded }
    ) async -> MeetingPageModel {
        let page = MeetingPageModel(
            id: id,
            context: MeetingPageContext(
                store: rig.temporary.store, coordinator: rig.coordinator, languageSupport: { _ in .live },
                echoModel: { .notDownloaded }, downloadEchoModel: {}, openMeetingAudio: {}, onChanged: {},
                speakerModel: speakerModel))
        await page.refresh()
        return page
    }

    private func twoSpeakers(_ rig: MeetingRig) async throws -> String {
        rig.speakerModelReady = true
        rig.speech.script { state in
            state.repass[.others] = .success([
                LiveTranscriptSegment(startMilliseconds: 0, endMilliseconds: 400, text: "Hi Cameron.", speaker: 0),
                LiveTranscriptSegment(startMilliseconds: 400, endMilliseconds: 800, text: "Hi Jon.", speaker: 1),
            ])
        }
        let id = try await call(rig)
        await settle(rig)
        return id
    }

    @Test func nameSpeakersSavesOneChangeWithUndoAndRedo() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let id = try await twoSpeakers(rig)
        let store = rig.temporary.store
        let page = await page(rig, id)
        let undo = UndoManager()
        page.undoManager = undo
        let sheet = try #require(page.state?.speakers)
        guard case .speakers(let rows) = sheet.content else {
            Issue.record("no speaker rows")
            return
        }
        #expect(rows.map(\.placeholder) == ["Speaker 1", "Speaker 2"])
        let ids = rows.map(\.id)
        await page.nameSpeakers(sheet.changes([ids[0]: "Jon", ids[1]: "Cameron"]))
        await page.refresh()
        #expect(try await store.meetingSpeakers(id: id).map(\.name) == ["Jon", "Cameron"])
        #expect(page.state.map { rowsOf($0).map(\.speakerName) } == ["Jon", "Cameron"])
        #expect(undo.undoActionName == MeetingSpeakersSheetState.undoName)
        undo.undo()
        #expect(await until { await names(store, id) == [nil, nil] })
        undo.redo()
        #expect(await until { await names(store, id) == ["Jon", "Cameron"] })
        // Nothing changed: no write, no Undo.
        await page.nameSpeakers([:])
        #expect(undo.undoActionName == MeetingSpeakersSheetState.undoName)
    }

    @Test func tellSpeakersApartConsentsAndSeparatesAnOlderMeeting() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let id = try await call(rig)
        await settle(rig)
        let page = await page(rig, id)
        #expect(page.state?.speakers.content == .tellApart)
        await page.tellSpeakersApart()
        #expect(try await rig.meeting(id)?.comparesVoices == true)
        _ = await rig.until { rig.coordinator.postPass.isIdle && separated(rig).count == 4 }
        #expect(separated(rig).suffix(2).contains { $0.0 == .others && $0.1 == true })
    }

    /// A Redo the store refuses (the meeting went to Trash after the sheet showed) compares nothing and leaves the
    /// flag off, so no later pass separates it without the owner pressing again.
    @Test func aRefusedTellSpeakersApartLeavesTheFlagOff() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let id = try await call(rig)
        await settle(rig)
        let page = await page(rig, id)
        #expect(page.state?.speakers.content == .tellApart)
        _ = try await rig.temporary.store.trashMeeting(id: id, at: Date())
        await page.tellSpeakersApart()
        #expect(try await rig.meeting(id)?.comparesVoices == false)
        #expect(try await rig.meeting(id)?.state == .done)
    }

    /// The sheet follows the model's state as it changes, with no store read: a download that fails offers Download
    /// again, and one that ends offers Tell Speakers Apart.
    @Test func theSheetFollowsTheSpeakerModelWithoutARead() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let id = try await call(rig)
        await settle(rig)
        let model = SpeakerModelBox()
        let page = await page(rig, id) { model.state }
        #expect(page.state?.speakers.content == .needsModel(downloading: true))
        for (next, content) in [
            (MeetingEchoState.notDownloaded, MeetingSpeakersSheetState.Content.needsModel(downloading: false)),
            (.downloading, .needsModel(downloading: true)), (.downloaded, .tellApart),
        ] {
            let changed = ObservationFlag()
            withObservationTracking {
                _ = page.state
            } onChange: {
                changed.fire()
            }
            model.state = next
            #expect(changed.fired)
            #expect(page.state?.speakers.content == content)
        }
    }

    private func rowsOf(_ state: MeetingViewState) -> [MeetingRow] {
        state.items.compactMap { if case .row(let row) = $0, row.speaker == .others { row } else { nil } }
    }

    private func names(_ store: LocalStore, _ id: String) async -> [String?] {
        ((try? await store.meetingSpeakers(id: id)) ?? []).map(\.name)
    }

    private func until(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<500 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return await condition()
    }

    @Test func cancellingTheRunningPassCancelsItsFinish() async throws {
        let speech = HangingFinish()
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let id = try await store.createMeeting(
            createdAt: Date(), title: nil, sourceApp: "Zoom", inPerson: false, language: "en", calendarSeriesKey: nil,
            occurrenceDate: nil, comparesVoices: true)
        for track in MeetingTrack.allCases {
            try await store.beginMeetingJournal(
                id: id, track: track, startOffsetMs: 0, createdAt: Date(), audioExpiresAt: nil)
            try await store.appendMeetingAudio(id: id, track: track, samples: [Float](repeating: 0, count: 16_000))
            try await store.finishMeetingJournal(id: id, track: track)
        }
        try await store.setMeetingState(id: id, .processing, endedAt: Date(), durationMs: 1_000, autoStopReason: nil)
        let pass = MeetingPostPass(store: store, speech: speech)
        let finished = Task { await pass.finished(id) }
        #expect(await until { speech.waiting })
        pass.cancel(id)
        #expect(await finished.value == false)
        #expect(await until { speech.cancelled })
        #expect(try await store.meeting(id: id)?.state == .processing)
    }

}

/// A speech service whose final pass finish waits until the session is cancelled, as a long separation does.
private final class HangingFinish: MeetingSpeech, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var didCancel = false

    var waiting: Bool { lock.withLock { continuation != nil } }
    var cancelled: Bool { lock.withLock { didCancel } }

    func beginSession(_ request: SpeechSessionRequest) async throws -> SpeechEngineID { .ultra }
    func appendAudio(sessionID: UUID, samples: [Float]) async {}
    func appendAudioForUpdate(sessionID: UUID, samples: [Float]) async throws -> LiveTranscriptUpdate {
        LiveTranscriptUpdate(confirmed: [], volatile: "", speech: [])
    }
    func appendMeetingReference(sessionID: UUID, samples: [Float]) async {}
    func setMeetingGate(sessionID: UUID, on: Bool) async {}

    func finishMeetingSession(sessionID: UUID, kind: SpeechSessionKind) async throws -> MeetingTranscript {
        await withCheckedContinuation { continuation in
            let cancelledFirst = lock.withLock {
                if didCancel { return true }
                self.continuation = continuation
                return false
            }
            if cancelledFirst { continuation.resume() }
        }
        throw MeetingPassFailure(error: .sessionNotFound, stoppedMilliseconds: 0)
    }

    func cancelSession(sessionID: UUID) async {
        let waiting = lock.withLock {
            didCancel = true
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume()
    }
}

/// The speaker model's readiness as the resource coordinator publishes it: observable.
@MainActor @Observable private final class SpeakerModelBox {
    var state = MeetingEchoState.downloading
}
