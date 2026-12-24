import AppKit
import Foundation
import HaloCore
import HaloData
import HaloPlatform
import HaloUI
import Observation
import Testing

@testable import Halo

/// Records every value `activity` takes, in order, from the main actor.
@MainActor final class ActivityLog {
    private(set) var values: [MeetingActivity] = []
    private let coordinator: MeetingCoordinator

    init(_ coordinator: MeetingCoordinator) {
        self.coordinator = coordinator
        observe()
    }

    private func observe() {
        let value = withObservationTracking {
            coordinator.activity
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
        if values.last != value { values.append(value) }
    }
}

/// The meeting coordinator on fakes for every seam and a temporary store (add-meeting-capture D22): the scenarios of
/// the meeting-capture and meeting-detection requirements it owns.
@MainActor @Suite(.serialized) struct MeetingCoordinatorTests {
    // MARK: Helpers

    /// Starts a call meeting from Zoom's offer and returns its id.
    private func startCall(_ rig: MeetingRig, output: Bool = true) async throws -> String {
        rig.coordinator.callActivityChanged(MeetingRig.zoom(output: output))
        await rig.coordinator.perform(.record)
        return try #require(rig.coordinator.currentMeetingID)
    }

    /// Starts a manual meeting (in person when no other process runs input) and returns its id.
    private func startManual(_ rig: MeetingRig) async throws -> String {
        await rig.coordinator.start(source: .manual)
        return try #require(rig.coordinator.currentMeetingID)
    }

    private func stopAndSettle(_ rig: MeetingRig, _ id: String) async {
        await rig.coordinator.stop(reason: .owner)
        _ = await rig.until { rig.coordinator.postPass.isIdle }
    }

    private func spans(_ rig: MeetingRig, _ id: String) async throws -> [MeetingSpan] {
        try #require(try await rig.meeting(id)).spans
    }

    // MARK: Two tracks, in person, Meeting audio

    @Test func recordingStartsWithBothTracks() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let id = try await startCall(rig)
        #expect(rig.mics.count == 1)
        #expect(rig.systems.count == 1)
        #expect(rig.systems.first?.starts == 1)
        #expect(
            await rig.until {
                Set((try? await rig.meeting(id))?.recordings.map(\.track) ?? []) == [.me, .others]
            })
        let record = try #require(try await rig.meeting(id))
        #expect(record.state == .recording)
        #expect(record.othersCaptured == .yes)
        #expect(record.sourceApp == "Zoom")
        #expect(!record.inPerson)
        await stopAndSettle(rig, id)
    }

    enum DictationTiming: CaseIterable { case beforeStart, duringStoreCreate, overlapping }

    @Test(arguments: DictationTiming.allCases)
    func startingDuringDictationMutesOnlyMeUntilTheLastSessionSettles(timing: DictationTiming) async throws {
        let rig = try await MeetingRig(gateFinishes: timing == .duringStoreCreate)
        defer { rig.remove() }
        let first = UUID()
        let last = timing == .overlapping ? UUID() : first
        let start = rig.host.value
        let down = DictationSignal.keyDown(
            sessionID: first, uptimeNanoseconds: MeetingRig.timebase.nanoseconds(start - 1_000))
        if let store = rig.gated {
            store.onCreate = { [weak coordinator = rig.coordinator] in coordinator?.dictationSignal(down) }
        } else {
            rig.coordinator.dictationSignal(down)
        }
        let id = try await startCall(rig)
        let mic = try #require(rig.mics.first)
        let system = try #require(rig.systems.first)
        // Queue three seconds before advancing the fake clock. The levels confirm both inputs arrived.
        mic.yield(TimedChunk(samples: Array(repeating: 0.25, count: 48_000), hostTime: start))
        try #require(await rig.until { rig.coordinator.level > MicrophoneCapture.floor })
        let micLevel = rig.coordinator.level
        system.yield(TimedChunk(samples: Array(repeating: 0.5, count: 48_000), hostTime: start))
        try #require(await rig.until { rig.coordinator.level > micLevel })
        await rig.tick()
        if timing == .overlapping {
            rig.coordinator.dictationSignal(
                .keyDown(sessionID: last, uptimeNanoseconds: MeetingRig.timebase.nanoseconds(rig.host.value)))
            rig.coordinator.dictationSignal(
                .settled(sessionID: first, outcome: .cancelled, endToInsertMilliseconds: nil, engine: nil))
        }
        await rig.tick()
        rig.coordinator.dictationSignal(
            .settled(sessionID: last, outcome: .cancelled, endToInsertMilliseconds: nil, engine: nil))
        await rig.tick()
        await stopAndSettle(rig, id)

        let record = try #require(try await rig.meeting(id))
        let meID = try #require(record.recordings.first { $0.track == .me }?.id)
        let othersID = try #require(record.recordings.first { $0.track == .others }?.id)
        let me = try await rig.temporary.store.readSamples(recordingID: meID)
        let others = try await rig.temporary.store.readSamples(recordingID: othersID)
        try #require(me.count == 48_000 && others.count == 48_000)
        #expect(me.prefix(32_000).allSatisfy { $0 == 0 })
        #expect(me.suffix(16_000).allSatisfy { abs($0 - 0.25) < 0.0001 })
        #expect(others.allSatisfy { abs($0 - 0.5) < 0.0001 })
        let gaps = record.spans.filter { $0.reason == .dictation }
        #expect(gaps == [MeetingSpan(track: .me, startMs: 0, endMs: 2_000, reason: .dictation)])
    }

    @Test func skippedMeetingAudioRecordsMyTrackOnly() async throws {
        let rig = try await MeetingRig(probe: .notGranted)
        defer { rig.remove() }
        let id = try await startCall(rig)
        #expect(rig.systems.isEmpty)
        await rig.tick(2)
        let record = try #require(try await rig.meeting(id))
        #expect(record.othersCaptured == .no)
        #expect(record.recordings.map(\.track) == [.me])
        await stopAndSettle(rig, id)
    }

    @Test func aManualStartInARoomIsInPerson() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let id = try await startManual(rig)
        #expect(rig.systems.isEmpty)
        let record = try #require(try await rig.meeting(id))
        #expect(record.inPerson)
        #expect(record.othersCaptured == .no)
        #expect(record.sourceApp == nil)
        await stopAndSettle(rig, id)
    }

    @Test func aManualStartDuringACallStartsTheTap() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.coordinator.callActivityChanged(MeetingRig.zoom())
        let id = try await startManual(rig)
        #expect(rig.systems.count == 1)
        let record = try #require(try await rig.meeting(id))
        #expect(!record.inPerson)
        #expect(record.sourceApp == "Zoom")
        #expect(rig.systemAudioScopes == [.callApp(bundleID: "us.zoom.xos")])
        await stopAndSettle(rig, id)
    }

    @Test(arguments: [false, true]) func ambiguousManualCallRequiresAllAppsOptIn(allApps: Bool) async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        #expect(!rig.settings.captureAllAppAudio)
        rig.settings.captureAllAppAudio = allApps
        var activity = MeetingRig.zoom()
        activity.candidates.append(.init(pid: 901, appID: "com.example.teams", name: "Teams", byCalendar: false))
        rig.coordinator.callActivityChanged(activity)
        let id = try await startManual(rig)
        let record = try #require(try await rig.meeting(id))
        #expect(!record.inPerson)
        #expect(record.othersCaptured == (allApps ? .yes : .no))
        #expect(rig.systemAudioScopes == (allApps ? [.allApps] : []))
        await stopAndSettle(rig, id)
    }

    @Test func meetingAudioGrantedLaterJoinsWithAnUnavailableSpan() async throws {
        let rig = try await MeetingRig(consentShown: false, probe: nil)
        defer { rig.remove() }
        rig.coordinator.callActivityChanged(MeetingRig.zoom())
        await rig.coordinator.perform(.record)
        #expect(rig.firstUses == 1)
        #expect(rig.coordinator.currentMeetingID == nil)
        #expect(try await rig.temporary.store.meetingIDs(in: MeetingState.allCases).isEmpty)
        await rig.coordinator.consentContinued()
        let id = try #require(rig.coordinator.currentMeetingID)
        #expect(rig.settings.consentShown)
        #expect(rig.systems.isEmpty)
        #expect(!rig.notices.contains { if case .consentReminder = $0 { true } else { false } })
        await rig.tick(3)
        rig.coordinator.othersGranted()
        #expect(rig.systems.count == 1)
        await rig.tick(2)
        await stopAndSettle(rig, id)
        let record = try #require(try await rig.meeting(id))
        #expect(record.othersCaptured == .yes)
        let unavailable = try #require(record.spans.first { $0.reason == .othersUnavailable })
        #expect(unavailable.track == .others)
        #expect(unavailable.startMs == 0)
        #expect(unavailable.endMs == 3_000)
    }

    // MARK: Silent call audio and tap resilience

    /// Yields one second of exact zeros on the Others track per tick while Zoom plays and Me has speech.
    private func zeroSeconds(_ rig: MeetingRig, _ seconds: Int, from start: UInt64) async throws {
        let system = try #require(rig.systems.first)
        for second in 0..<seconds {
            system.yield(
                TimedChunk(
                    samples: [Float](repeating: 0, count: 16_000),
                    hostTime: start + UInt64(second) * MeetingRig.ticksPerSecond))
            await rig.tick()
        }
    }

    @Test func zerosWhileACallPlaysAndAProbeThatReadsZerosShowOthersSilentOnce() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.route = .speakers
        rig.speech.script { $0.meSpeech = [true] }
        let start = rig.host.value
        let id = try await startCall(rig)
        #expect(!rig.coordinator.captionsNeedCallAudio)
        try await zeroSeconds(rig, 64, from: start)
        #expect(await rig.until { rig.notices.contains(.othersSilent) })
        #expect(rig.coordinator.captionsNeedCallAudio, "the captions card says why it shows no words")
        #expect(rig.notices.filter { $0 == .othersSilent }.count == 1)
        #expect(MeetingNotice.othersSilent.message == "Halo can't hear the call.")
        #expect(MeetingNotice.othersSilent.actions == [.openSettings])
        #expect(rig.probe.count == 1)
        #expect(rig.settings.lastProbe == .notGranted)
        #expect(await rig.until { (try? await rig.meeting(id))?.othersCaptured == .no })
        await stopAndSettle(rig, id)
    }

    @Test func aProbeConfirmedGrantIsKept() async throws {
        let rig = try await MeetingRig(probeNonZero: true)
        defer { rig.remove() }
        rig.speech.script { $0.meSpeech = [true] }
        let start = rig.host.value
        let id = try await startCall(rig)
        try await zeroSeconds(rig, 64, from: start)
        #expect(await rig.until { rig.probe.count == 1 })
        #expect(!rig.notices.contains(.othersSilent))
        #expect(try await rig.meeting(id)?.othersCaptured == .yes)
        await stopAndSettle(rig, id)
    }

    @Test func losingTheCallAudioShowsOthersUnavailable() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let id = try await startCall(rig)
        rig.systems.first?.post(.unavailable)
        #expect(await rig.until { rig.notices.contains(.othersUnavailable) })
        #expect(MeetingNotice.othersUnavailable.message == "Halo lost the call audio. Your side is still recording.")
        #expect(rig.coordinator.currentMeetingID == id)
        await stopAndSettle(rig, id)
    }

    // MARK: Auto-stop and Resume

    @Test func theCallEndingStopsTheMeetingAfterTenSeconds() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let id = try await startCall(rig)
        await rig.tick(2)
        rig.coordinator.callActivityChanged(.idle)
        await rig.tick(9)
        #expect(rig.coordinator.currentMeetingID == id)
        await rig.tick(2)
        #expect(rig.coordinator.currentMeetingID == nil)
        let notice = try #require(rig.notices.last)
        #expect(notice.message == "Recording stopped: the call ended.")
        #expect(notice.actions == [.resume])
        let record = try #require(try await rig.meeting(id))
        #expect(record.autoStopReason == "callEnded")
        // A toast (#116): it shows for a stop's 8 s, not Resume's 2 minutes, and the notice center announces it
        // once, at high priority (a warning role).
        #expect(rig.toasts.first?.key == MeetingToasts.offerKey)
        let toast = try #require(rig.toasts.last)
        #expect(toast.key == MeetingToasts.stopKey)
        #expect(toast.title == "Recording stopped: the call ended.")
        #expect(toast.role == .warning)
        #expect(toast.life == MeetingToasts.stopLife)
        #expect(toast.primary?.title == "Resume")
        #expect(toast.secondary == nil)
        #expect(!rig.announcements.contains { $0.text.hasPrefix("Recording stopped") })
        _ = await rig.until { rig.coordinator.postPass.isIdle }
    }

    @Test func silenceStopsAfterFifteenMinutesAndSaysNoOneSpoke() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let id = try await startManual(rig)
        await rig.tick(3)
        _ = await rig.until { rig.speech.snapshot.updates.values.reduce(0, +) >= 1 }
        await rig.tick(1, dateStep: 15 * 60)
        #expect(rig.coordinator.currentMeetingID == nil)
        let notice = try #require(rig.notices.last)
        #expect(notice == .stopped(.silence, nobodySpoke: true))
        #expect(notice.message == "Recording stopped: no one spoke.")
        #expect(notice.actions == [.resume, .delete])
        // Nothing is discarded automatically; Delete is the owner's.
        let record = try #require(try await rig.meeting(id))
        #expect(record.trashedAt == nil)
        #expect(await rig.choose(.delete))
        #expect(try await rig.meeting(id)?.trashedAt != nil)
        // The library gets the change set for its Undo.
        #expect(rig.trashed.map(\.id) == [id])
        _ = await rig.until { rig.coordinator.postPass.isIdle }
    }

    @Test func silenceAfterSpeechSaysFifteenMinutes() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.speech.script { $0.meSpeech = [true] }
        _ = try await startManual(rig)
        await rig.tick(3)
        _ = await rig.until { rig.speech.snapshot.updates.values.reduce(0, +) >= 2 }
        rig.speech.script { $0.meSpeech = [false] }
        // A second with no speech, so no late speech flag lands after the jump.
        await rig.tick()
        _ = await rig.until { rig.speech.snapshot.updates.values.reduce(0, +) >= 3 }
        await rig.tick(1, dateStep: 15 * 60 + 5)
        let notice = try #require(rig.notices.last)
        #expect(notice.message == "Recording stopped: 15 minutes without speech.")
        #expect(notice.actions == [.resume])
        _ = await rig.until { rig.coordinator.postPass.isIdle }
    }

    @Test func silenceSettingOffKeepsRecording() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.settings.autoStopSilence = false
        let id = try await startManual(rig)
        await rig.tick(3)
        await rig.tick(1, dateStep: 20 * 60)
        #expect(rig.coordinator.currentMeetingID == id)
        await stopAndSettle(rig, id)
    }

    @Test func withoutTheVoiceDetectorSilenceNeverStops() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.speech.script { $0.speech = [] }
        let id = try await startManual(rig)
        await rig.tick(3)
        await rig.tick(1, dateStep: 20 * 60)
        #expect(rig.coordinator.currentMeetingID == id)
        await stopAndSettle(rig, id)
    }

    @Test func theCalendarEventEndingStopsTheMeeting() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let event = CalendarEvent(
            title: "Weekly sync", seriesKey: "series-1", occurrenceDate: now.addingTimeInterval(-300),
            start: now.addingTimeInterval(-300), end: now.addingTimeInterval(600), isAllDay: false,
            url: URL(string: "https://meet.google.com/abc-defg-hij"), location: nil, notes: nil)
        let rig = try await MeetingRig(calendar: CalendarLinkTests.FakeCalendar(access: true, events: [event]))
        defer { rig.remove() }
        let id = try await startManual(rig)
        let record = try #require(try await rig.meeting(id))
        #expect(record.title == "Weekly sync")
        #expect(record.calendarSeriesKey == "series-1")
        await rig.tick(2)
        await rig.tick(1, dateStep: 600)
        #expect(rig.coordinator.currentMeetingID == id)
        await rig.tick(1, dateStep: 130)
        #expect(rig.coordinator.currentMeetingID == nil)
        let notice = try #require(rig.notices.last)
        #expect(notice.message == "Recording stopped: the calendar event ended.")
        #expect(notice.actions == [.resume])
        _ = await rig.until { rig.coordinator.postPass.isIdle }
    }

    @Test func resumeWithinTwoMinutesContinuesTheSameMeeting() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let id = try await startCall(rig)
        rig.coordinator.callActivityChanged(.idle)
        await rig.tick(12)
        #expect(rig.coordinator.currentMeetingID == nil)
        let stopped = try #require(try await rig.meeting(id))
        let duration = try #require(stopped.durationMs)
        rig.advanceDate(60)
        #expect(await rig.choose(.resume))
        #expect(rig.coordinator.currentMeetingID == id)
        #expect(rig.coordinator.activity == .recording(id))
        #expect(
            await rig.until {
                (try? await rig.meeting(id))?.recordings.contains { $0.startOffsetMs == duration + 60_000 } == true
            })
        let spans = try await spans(rig, id)
        #expect(spans.contains(MeetingSpan(track: nil, startMs: duration, endMs: duration + 60_000, reason: .paused)))
        await stopAndSettle(rig, id)
    }

    @Test func resumeAfterTwoMinutesDoesNothing() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let id = try await startCall(rig)
        rig.coordinator.callActivityChanged(.idle)
        await rig.tick(12)
        rig.advanceDate(121)
        #expect(!(await rig.choose(.resume)))
        #expect(rig.coordinator.currentMeetingID == nil)
        // The refused Resume withdraws its expired toast.
        #expect(await rig.until { rig.liveToasts[MeetingToasts.stopKey] == nil })
        _ = await rig.until { rig.coordinator.postPass.isIdle }
        #expect(try await rig.meeting(id)?.state == .done)
    }

    /// Resume cancels the running final pass; a microphone that cannot restart queues a new pass behind the
    /// cancelled one, and only the replacement's result is published.
    @Test func aFailedMicrophoneRestartQueuesAFinalPassBehindTheCancelledPass() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let id = try await startManual(rig)
        let mic = try #require(rig.mics.first)
        mic.yield(TimedChunk(samples: Array(repeating: 0.25, count: 32_000), hostTime: rig.host.value))
        try #require(await rig.until { rig.coordinator.level > MicrophoneCapture.floor })
        await rig.tick(2)
        rig.speech.holdRepass()
        defer { rig.speech.releaseRepass() }
        await rig.coordinator.stop(reason: .silence)
        try #require(await rig.until { rig.speech.heldRepasses == 1 })

        let pass = rig.coordinator.postPass
        let didFinish = pass.onFinished
        var published: [Bool] = []
        pass.onFinished = { meetingID, written in
            published.append(written)
            didFinish?(meetingID, written)
        }
        let original = Task.immediate { await pass.finished(id) }
        rig.micFails = true
        rig.advanceDate(1)
        #expect(await rig.choose(.resume))
        #expect(rig.coordinator.currentMeetingID == nil)
        let replacement = Task.immediate { await pass.finished(id) }
        let sameReplacement = Task.immediate { await pass.finished(id) }

        rig.speech.releaseRepass()
        #expect(await original.value == false)
        #expect(await replacement.value)
        #expect(await sameReplacement.value)
        #expect(published == [true])
        #expect(try await rig.meeting(id)?.state == .done)
        #expect(rig.speech.snapshot.begins.filter { $0.kind == .meetingRepass }.count == 2)
    }

    @Test func everyStopNoticeHasItsTextAndActions() {
        let cases: [(MeetingNotice, String, [MeetingNoticeAction])] = [
            (.stopped(.callEnded, nobodySpoke: false), "Recording stopped: the call ended.", [.resume]),
            (.stopped(.calendarEnded, nobodySpoke: false), "Recording stopped: the calendar event ended.", [.resume]),
            (.stopped(.silence, nobodySpoke: false), "Recording stopped: 15 minutes without speech.", [.resume]),
            (.stopped(.silence, nobodySpoke: true), "Recording stopped: no one spoke.", [.resume, .delete]),
            (.stopped(.sleep, nobodySpoke: false), "Recording stopped: your Mac went to sleep.", [.resume]),
            (.stopped(.diskFull, nobodySpoke: false), "Recording stopped: your Mac is almost out of space.", [.open]),
            (.stopped(.saveFailed, nobodySpoke: false), "Recording stopped: Halo couldn't save the audio.", [.open]),
        ]
        for (notice, text, actions) in cases {
            #expect(notice.message == text)
            #expect(notice.actions == actions)
        }
    }

    // MARK: Offers

    @Test func recordFromTheOfferNamesTheApp() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.coordinator.callActivityChanged(MeetingRig.zoom())
        let notice = try #require(rig.notices.last)
        #expect(notice == .offer(appName: "Zoom"))
        #expect(notice.message == "Zoom is using your mic.")
        #expect(notice.actions == [.record, .notNow])
        #expect(rig.coordinator.offer?.name == "Zoom")
        // A toast (add-notch-meetings D10): P1 for 20 s, announced once by the notice center with the offer's own
        // sentence at medium priority (an info role), and never also by the meeting announcer.
        let toast = try #require(rig.toasts.last)
        #expect(toast.key == "meeting.offer")
        #expect(toast.title == "Zoom is using your mic.")
        #expect(toast.tier == .p1)
        #expect(toast.role == .info)
        #expect(toast.life == 20)
        #expect(
            toast.announcement == "Zoom is using your mic. Record from the Halo menu or press Option-Command-R.")
        #expect([toast.primary?.title, toast.secondary?.title] == ["Record", "Not now"])
        #expect(rig.announcements.isEmpty)
        #expect(await rig.choose(.record, on: MeetingToasts.offerKey))
        let id = try #require(rig.coordinator.currentMeetingID)
        #expect(try await rig.meeting(id)?.sourceApp == "Zoom")
        #expect(rig.coordinator.offer == nil)
        await stopAndSettle(rig, id)
    }

    @Test func anIgnoredOfferRecordsNothing() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.coordinator.callActivityChanged(MeetingRig.zoom())
        try await Task.sleep(for: .milliseconds(50))
        #expect(rig.coordinator.currentMeetingID == nil)
        #expect(rig.mics.isEmpty)
        #expect(try await rig.temporary.store.meetingIDs(in: MeetingState.allCases).isEmpty)
        #expect(rig.temporary.audioFiles().isEmpty)
        // The menu item lasts while the call does.
        #expect(rig.coordinator.offer != nil)
        rig.coordinator.callActivityChanged(.idle)
        #expect(rig.coordinator.offer == nil)
    }

    @Test func noOfferWhenTheSettingIsOff() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.settings.askWhenCallStarts = false
        rig.coordinator.callActivityChanged(MeetingRig.zoom())
        #expect(rig.notices.isEmpty)
        #expect(rig.coordinator.offer == nil)
    }

    @Test func notNowSilencesTheAppUntilItStopsUsingTheMic() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.coordinator.callActivityChanged(MeetingRig.zoom())
        #expect(await rig.choose(.notNow, on: MeetingToasts.offerKey))
        #expect(rig.coordinator.offer == nil)
        #expect(rig.coordinator.currentMeetingID == nil)
        rig.coordinator.callActivityChanged(MeetingRig.zoom())
        #expect(rig.notices.count == 1)
        rig.coordinator.callActivityChanged(.idle)
        rig.coordinator.callActivityChanged(MeetingRig.zoom())
        #expect(rig.notices.count == 2)
    }

    @Test func anOfferDuringADictationWaitsForItToSettle() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let session = UUID()
        rig.coordinator.dictationSignal(.keyDown(sessionID: session, uptimeNanoseconds: 1))
        rig.coordinator.callActivityChanged(MeetingRig.zoom())
        #expect(rig.notices.isEmpty)
        #expect(rig.coordinator.offer != nil)
        rig.coordinator.dictationSignal(
            .settled(
                sessionID: session, outcome: .cancelled, endToInsertMilliseconds: nil, engine: nil, cleanupModel: nil))
        #expect(rig.notices == [.offer(appName: "Zoom")])
    }

    @Test func whilePresentingOnlyTheMenuOffers() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.hide = .hiddenWhilePresenting
        rig.coordinator.callActivityChanged(MeetingRig.zoom())
        #expect(rig.notices.isEmpty)
        #expect(rig.coordinator.offer?.name == "Zoom")
        let menu = StatusItemController.Content.make(
            StatusItemController.Dictation(),
            meeting: StatusItemController.Meeting(offerAppName: rig.coordinator.offer?.name))
        #expect(menu.offerTitle == "Record Zoom call")
    }

    /// A Teams call at pid 901.
    private static let teams: CallActivity = {
        let process = AudioProcess(
            objectID: 901, pid: 901, bundleID: "com.microsoft.teams2", runsInput: true, runsOutput: true)
        return CallActivity(
            input: [process], inputAndOutput: [process], headphones: false,
            candidates: [
                CallCandidate(pid: 901, appID: "com.microsoft.teams2", name: "Microsoft Teams", byCalendar: false)
            ])
    }()

    enum OfferEnd: CaseIterable { case callEnded, notNow, startedAnotherWay, settingOff }

    /// The offer's toast goes with the offer, whichever way it ends, and a button kept from before does nothing.
    @Test(arguments: OfferEnd.allCases) func theOfferToastGoesWithTheOffer(end: OfferEnd) async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.coordinator.callActivityChanged(MeetingRig.zoom())
        #expect(rig.liveToasts[MeetingToasts.offerKey] == 0)
        switch end {
        case .callEnded: rig.coordinator.callActivityChanged(.idle)
        case .notNow: await rig.coordinator.perform(.notNow)
        case .startedAnotherWay: await rig.coordinator.start(source: .manual)
        case .settingOff:
            rig.settings.askWhenCallStarts = false
            rig.coordinator.callActivityChanged(MeetingRig.zoom())
        }
        #expect(rig.coordinator.offer == nil)
        #expect(rig.liveToasts[MeetingToasts.offerKey] == nil)
        #expect(rig.retired.filter { $0 == MeetingToasts.offerKey }.count == 1)
        let started = rig.coordinator.currentMeetingID
        #expect((started != nil) == (end == .startedAnotherWay))
        #expect(await !rig.choose(.record, onToastAt: 0))
        #expect(await !rig.choose(.notNow, onToastAt: 0))
        #expect(rig.coordinator.currentMeetingID == started)
        #expect(rig.mics.count == (started == nil ? 0 : 1))
        if let started { await stopAndSettle(rig, started) }
    }

    /// Attack: Zoom's toast is kept while its call ends and a Teams call is offered. Its Record must not record the
    /// Teams call and its Not now must not silence it.
    @Test func aStaleOfferButtonNeverTouchesTheNextCall() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.coordinator.callActivityChanged(MeetingRig.zoom())
        rig.coordinator.callActivityChanged(Self.teams)
        #expect(rig.toasts.map(\.title) == ["Zoom is using your mic.", "Microsoft Teams is using your mic."])
        #expect(await !rig.choose(.record, onToastAt: 0))
        #expect(await !rig.choose(.notNow, onToastAt: 0))
        #expect(rig.coordinator.currentMeetingID == nil)
        #expect(rig.coordinator.offer?.name == "Microsoft Teams")
        #expect(await rig.choose(.record, onToastAt: 1))
        let id = try #require(rig.coordinator.currentMeetingID)
        #expect(try await rig.meeting(id)?.sourceApp == "Microsoft Teams")
        await stopAndSettle(rig, id)
    }

    /// Two clicks on Record before its task runs start one meeting; the call that ends in between starts none.
    @Test func recordOnTheOfferChecksTheCallAgainWhenItStarts() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.coordinator.callActivityChanged(MeetingRig.zoom())
        let record = try #require(rig.toasts.last?.primary)
        #expect(record.perform())
        rig.coordinator.callActivityChanged(.idle)
        await rig.coordinator.toastWork?.value
        #expect(rig.coordinator.currentMeetingID == nil, "the call ended before the start ran")
        rig.coordinator.callActivityChanged(MeetingRig.zoom())
        let again = try #require(rig.toasts.last?.primary)
        #expect(again.perform())
        let first = rig.coordinator.toastWork
        _ = again.perform()
        await first?.value
        await rig.coordinator.toastWork?.value
        let id = try #require(rig.coordinator.currentMeetingID)
        #expect(rig.mics.count == 1)
        await stopAndSettle(rig, id)
        #expect(try await rig.temporary.store.meetingIDs(in: MeetingState.allCases).count == 1)
    }

    /// The offer through the real notice center (add-notch-meetings D10): announced once with its own sentence, taken
    /// away by a dictation and shown again with its full 20 s, and gone for good when the call ends.
    @Test func aDictationDuringTheOfferShowsItAgainWithItsFullTime() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        final class Clock { var now: TimeInterval = 10 }
        let clock = Clock()
        var spoken: [String] = []
        let center = NoticeCenter(
            .init(clock: { clock.now }, announce: { spoken.append($0.text) }, defaults: LibraryTestStore.defaults()))
        let toast = NoticeCenterTests.FakeToast()
        center.toast = toast
        rig.coordinator.onToast = { _, feature in center.postToast(feature) }
        rig.coordinator.onRetireToast = { center.retireToast(key: $0) }
        rig.coordinator.callActivityChanged(MeetingRig.zoom())
        #expect(toast.shown?.notice.title == "Zoom is using your mic.")
        #expect(toast.shown?.deadline == 30)
        #expect(spoken == ["Zoom is using your mic. Record from the Halo menu or press Option-Command-R."])

        clock.now = 25
        center.hotkeyDown()
        #expect(toast.shown == nil)
        clock.now = 40
        center.apply(NoticeQueue.Conditions())
        let again = try #require(toast.shown)
        #expect(again.notice.title == "Zoom is using your mic.")
        #expect(again.deadline == 60)
        #expect(spoken.count == 1, "it is announced once")

        // The call ends while a second dictation holds the toast back: it never comes back.
        center.hotkeyDown()
        rig.coordinator.callActivityChanged(.idle)
        center.apply(NoticeQueue.Conditions())
        #expect(toast.shown == nil)
        let id = try #require(again.notice.featureID)
        #expect(!center.queue.containsFeatureNotice(id))
    }

    // MARK: Power, sleep and disk

    @Test func thePowerAssertionFollowsRecording() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let first = try await startManual(rig)
        await rig.coordinator.pause()
        #expect(rig.coordinator.activity == .paused(first))
        await rig.coordinator.resume()
        await stopAndSettle(rig, first)
        _ = try await startManual(rig)
        rig.coordinator.applicationWillTerminate()
        #expect(rig.power.calls == ["create", "release", "create", "release", "create", "release"])
        await rig.coordinator.stop(reason: .owner)
        _ = await rig.until { rig.coordinator.postPass.isIdle }
    }

    @Test func aJournalThatFailsStopsTheMeetingWithANotice() async throws {
        let rig = try await MeetingRig(gateFinishes: true)
        defer { rig.remove() }
        try #require(rig.gated).failJournals()
        await rig.coordinator.start(source: .manual)
        let id = try #require(try await rig.store.meetingIDs(in: [.recording, .processing, .done, .failed]).first)
        #expect(await rig.until { rig.coordinator.currentMeetingID == nil })
        #expect(await rig.until { rig.notices.contains { $0 == .stopped(.saveFailed, nobodySpoke: true) } })
        #expect(rig.power.calls == ["create", "release"])
        let record = try #require(try await rig.meeting(id))
        #expect(record.autoStopReason == MeetingStopReason.saveFailed.rawValue)
        // Resume would fail the same way.
        #expect(rig.coordinator.resumeDeadline(for: id) == nil)
        _ = await rig.until { rig.coordinator.postPass.isIdle }
    }

    @Test func aStartDuringTheSaveNeverTakesTheNewRecordingsAssertion() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let first = try await startManual(rig)
        let stopping = Task { await rig.coordinator.stop(reason: .owner) }
        while rig.coordinator.currentMeetingID != nil { await Task.yield() }
        await rig.coordinator.start(source: .manual)
        await stopping.value
        if let second = rig.coordinator.currentMeetingID {
            // The start came after the save: the new recording keeps its assertion and its activity.
            #expect(rig.power.calls == ["create", "release", "create"])
            #expect(rig.coordinator.activity == .recording(second))
            await stopAndSettle(rig, second)
        } else {
            #expect(rig.power.calls == ["create", "release"])
            #expect(rig.coordinator.activity == .processing(first) || rig.coordinator.activity == .idle)
            _ = await rig.until { rig.coordinator.postPass.isIdle }
        }
    }

    @Test func aLidCloseSavesBeforeAcknowledgingAndOffersResumeAfterWake() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.speech.holdRepass()
        let id = try await startCall(rig)
        await rig.tick(2)
        rig.sleep.sleep()
        #expect(await rig.until { rig.sleep.acknowledgements == 1 })
        let record = try #require(try await rig.meeting(id))
        #expect(record.state == .processing)
        #expect(record.autoStopReason == "sleep")
        #expect(record.recordings.count == 2)
        #expect(record.recordings.allSatisfy { $0.frameCount > 0 })
        #expect(!rig.notices.contains { if case .stopped = $0 { true } else { false } })
        rig.sleep.wake()
        #expect(await rig.until { rig.notices.contains(.stopped(.sleep, nobodySpoke: false)) })
        #expect(MeetingNotice.stopped(.sleep, nobodySpoke: false).actions == [.resume])
        rig.speech.releaseRepass()
        _ = await rig.until { rig.coordinator.postPass.isIdle }
        rig.advanceDate(60)
        #expect(await rig.choose(.resume))
        #expect(rig.coordinator.currentMeetingID == id)
        await stopAndSettle(rig, id)
    }

    /// Deleting a meeting while its final pass runs stops the pass: its session is cancelled and nothing is written
    /// to the trashed meeting.
    @Test func deletingAMeetingStopsItsFinalPass() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.speech.holdRepass()
        let id = try await startCall(rig)
        await rig.tick(2)
        await rig.coordinator.stop(reason: .owner)
        #expect(await rig.until { rig.speech.heldRepasses == 1 })
        try await rig.temporary.store.trashMeeting(id: id, at: Date())
        rig.coordinator.postPass.cancel(id)
        rig.speech.releaseRepass()
        #expect(await rig.until { rig.coordinator.postPass.isIdle })
        let repass = rig.speech.snapshot.begins.filter { $0.kind == .meetingRepass }
        #expect(repass.count == 1)
        #expect(rig.speech.snapshot.cancelled.contains { id in repass.contains { $0.sessionID == id } })
        #expect(!rig.speech.snapshot.finished.contains { $0.kind == .meetingRepass })
        #expect(try await rig.meeting(id)?.state == .processing)
    }

    /// The main window over the rig's store and coordinator, with Trash loaded.
    private func library(_ rig: MeetingRig) async -> LibraryWindowModel {
        let store = rig.temporary.store
        let library = LibraryWindowModel(
            store: store, registry: LibraryFixtures.registry, defaults: LibraryTestStore.defaults())
        library.meetingPages = MeetingPageContext(
            store: store, coordinator: rig.coordinator, languageSupport: { _ in .live },
            echoModel: { .notDownloaded }, downloadEchoModel: {}, openMeetingAudio: {}, onChanged: {})
        await library.storeOpened()
        return library
    }

    /// Delete on the stop notice trashes the meeting while its final pass runs and cancels the pass. Restore queues
    /// it again, so the meeting gets its final transcript instead of staying in the writing state.
    @Test func restoringAMeetingDeletedFromItsNoticeWritesItsFinalTranscript() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.speech.holdRepass()
        let id = try await startManual(rig)
        await rig.tick(3)
        _ = await rig.until { rig.speech.snapshot.updates.values.reduce(0, +) >= 1 }
        await rig.tick(1, dateStep: 15 * 60)
        try #require(rig.notices.last == .stopped(.silence, nobodySpoke: true))
        try #require(await rig.until { rig.speech.heldRepasses == 1 })
        #expect(await rig.choose(.delete))
        rig.speech.releaseRepass()
        #expect(await rig.until { rig.coordinator.postPass.isIdle })
        #expect(try await rig.meeting(id)?.state == .processing)

        let library = await library(rig)
        await library.reload()
        try #require(library.state.trash.map(\.id) == [id])
        library.restore([LibraryWindowState.rowID(.meeting, id)])
        #expect(await rig.state(id, is: .done))
        #expect(try await rig.meeting(id)?.trashedAt == nil)
        #expect(rig.speech.snapshot.begins.filter { $0.kind == .meetingRepass }.count >= 2)
    }

    /// Undo of Delete Meeting… on the page brings the meeting back with its final pass queued again.
    @Test func undoingADeleteFromThePageWritesTheFinalTranscript() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.speech.holdRepass()
        let id = try await startCall(rig)
        await rig.tick(2)
        await rig.coordinator.stop(reason: .owner)
        try #require(await rig.until { rig.speech.heldRepasses == 1 })
        let library = await library(rig)
        let undo = UndoManager()
        library.undoManager = { undo }
        let page = MeetingPageModel(id: id, context: try #require(library.meetingPages))
        page.connectDeletion(to: library)
        await page.delete()
        rig.speech.releaseRepass()
        #expect(await rig.until { rig.coordinator.postPass.isIdle })
        #expect(try await rig.meeting(id)?.state == .processing)

        try #require(undo.undoActionName == "Delete Meeting")
        undo.undo()
        #expect(await rig.state(id, is: .done))
        #expect(try await rig.meeting(id)?.trashedAt == nil)
    }

    // MARK: Stop toasts keep their own stop (#116)

    /// A stop toast's Resume and Delete belong to the stop that posted them: after Resume and a second stop of the
    /// same meeting, the first toast's buttons do nothing, and the second toast's act on the second stop.
    @Test func aReplacedStopToastCannotActOnTheNextStop() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let id = try await startManual(rig)
        await rig.coordinator.stop(reason: .silence)
        let first = try #require(rig.liveToasts[MeetingToasts.stopKey])
        #expect(await rig.choose(.resume))
        #expect(rig.coordinator.currentMeetingID == id)
        await rig.coordinator.stop(reason: .silence)
        let second = try #require(rig.liveToasts[MeetingToasts.stopKey])
        #expect(second != first)

        #expect(!(await rig.choose(.resume, onToastAt: first)))
        #expect(!(await rig.choose(.delete, onToastAt: first)))
        #expect(rig.coordinator.currentMeetingID == nil)
        #expect(try await rig.meeting(id)?.trashedAt == nil)
        #expect(rig.liveToasts[MeetingToasts.stopKey] == second)

        #expect(await rig.choose(.delete))
        #expect(try await rig.meeting(id)?.trashedAt != nil)
        _ = await rig.until { rig.coordinator.postPass.isIdle }
    }

    /// A new meeting retires the last stop's toast; its kept buttons cannot resume or delete anything.
    @Test func aStopToastCannotActOnceANewerMeetingRecords() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let first = try await startManual(rig)
        await rig.coordinator.stop(reason: .silence)
        let stale = try #require(rig.liveToasts[MeetingToasts.stopKey])
        let second = try await startManual(rig)
        #expect(rig.liveToasts[MeetingToasts.stopKey] == nil)
        #expect(rig.retired.contains(MeetingToasts.stopKey))

        #expect(!(await rig.choose(.resume, onToastAt: stale)))
        #expect(!(await rig.choose(.delete, onToastAt: stale)))
        #expect(rig.coordinator.currentMeetingID == second)
        #expect(try await rig.meeting(first)?.trashedAt == nil)
        #expect(try await rig.meeting(second)?.trashedAt == nil)
        await stopAndSettle(rig, second)
    }

    /// The meeting page's Resume continues only its own meeting's stop, never a later meeting's.
    @Test func thePageResumesOnlyItsOwnStop() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let first = try await startManual(rig)
        await stopAndSettle(rig, first)
        let second = try await startManual(rig)
        await rig.coordinator.stop(reason: .silence)
        await rig.coordinator.resume(meetingID: first)
        #expect(rig.coordinator.currentMeetingID == nil)
        await rig.coordinator.resume(meetingID: second)
        #expect(rig.coordinator.currentMeetingID == second)
        await stopAndSettle(rig, second)
    }

    /// Open on a stop or recovery toast opens the meeting it was posted for, even after a newer meeting started.
    @Test func openStaysOnItsOwnMeeting() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let first = try await startManual(rig)
        await rig.coordinator.stop(reason: .diskFull)
        let open = try #require(rig.liveToasts[MeetingToasts.stopKey])
        let second = try await startManual(rig)
        #expect(await rig.choose(.open, onToastAt: open))
        #expect(rig.opened == [first])
        #expect(rig.coordinator.currentMeetingID == second)
        await stopAndSettle(rig, second)
    }

    /// Resume is withdrawn at the coordinator's deadline, on its timer, whatever the toast's own countdown does
    /// while it is hovered or queued.
    @Test func theResumeOfferExpiresAtItsDeadline() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let id = try await startManual(rig)
        await rig.coordinator.stop(reason: .callEnded)
        let toast = try #require(rig.liveToasts[MeetingToasts.stopKey])
        // The stopped recording's tick loop and the offer's expiry.
        try #require(await eventually { rig.clock.sleepers >= 2 })
        rig.advanceDate(MeetingCoordinator.resumeSeconds - 1)
        rig.clock.advance(by: .seconds(MeetingCoordinator.resumeSeconds - 1))
        #expect(rig.liveToasts[MeetingToasts.stopKey] == toast)
        rig.advanceDate(1)
        rig.clock.advance(by: .seconds(1))
        #expect(await rig.until { rig.liveToasts[MeetingToasts.stopKey] == nil })
        #expect(rig.coordinator.resumeDeadline(for: id) == nil)
        #expect(!(await rig.choose(.resume, onToastAt: toast)))
        #expect(rig.coordinator.currentMeetingID == nil)
        _ = await rig.until { rig.coordinator.postPass.isIdle }
    }

    /// A stop toast shows as long as a stop's notice, not for the 2 minute Resume window, so a dictation's outcome
    /// posted while it is up waits seconds behind it, not minutes; the meeting page keeps Resume for the 2 minutes.
    @Test func aStopToastDoesNotHoldADictationOutcomeBack() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let clock = TestClock()
        let start = clock.now
        let center = NoticeCenter(
            .init(
                clock: {
                    let parts = start.duration(to: clock.now).components
                    return 10 + Double(parts.seconds) + Double(parts.attoseconds) / 1e18
                },
                announce: { _ in }, idleSeconds: { 0 }, sleep: { try await clock.sleep(for: $0) },
                defaults: LibraryTestStore.defaults()))
        let toast = NoticeCenterTests.FakeToast()
        center.toast = toast
        rig.coordinator.onToast = { _, posted in center.postToast(posted) }
        rig.coordinator.onRetireToast = { center.retireToast(key: $0) }
        rig.settings.consentReminder = false
        let id = try await startManual(rig)
        await rig.coordinator.stop(reason: .callEnded)
        try #require(toast.shown?.notice.title == "Recording stopped: the call ended.")

        // The owner dictates with no text field while the stop toast is up: the key retracts it, and it comes back
        // ahead of the dictation's outcome when the dictation ends.
        center.hotkeyDown()
        center.dictationEnded(
            .failed(.copiedInstead(.noTextField, appName: nil)), sessionID: UUID(), context: .init(saved: true))
        center.apply(NoticeQueue.Conditions())
        try #require(toast.shown?.notice.title == "Recording stopped: the call ended.")

        clock.advance(by: .seconds(MeetingToasts.stopLife + 1))
        #expect(await eventually { toast.shown?.notice.row == .d2 })
        #expect(rig.coordinator.resumeDeadline(for: id) != nil)
        _ = await rig.until { rig.coordinator.postPass.isIdle }
    }

    /// Delete Meeting… on the page retires the meeting's stop toast and withdraws its Resume, so a kept Resume or
    /// Delete does nothing to a meeting in Trash.
    @Test func deletingTheMeetingFromItsPageRetiresItsStopToast() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let id = try await startManual(rig)
        await rig.coordinator.stop(reason: .silence)
        let toast = try #require(rig.liveToasts[MeetingToasts.stopKey])
        let library = await library(rig)
        let page = MeetingPageModel(id: id, context: try #require(library.meetingPages))
        await page.delete()
        #expect(try await rig.meeting(id)?.trashedAt != nil)

        #expect(rig.liveToasts[MeetingToasts.stopKey] == nil)
        #expect(rig.retired.contains(MeetingToasts.stopKey))
        #expect(rig.coordinator.resumeDeadline(for: id) == nil)
        #expect(!(await rig.choose(.resume, onToastAt: toast)))
        #expect(!(await rig.choose(.delete, onToastAt: toast)))
        #expect(rig.coordinator.currentMeetingID == nil)
        #expect(rig.trashed.isEmpty)
        _ = await rig.until { rig.coordinator.postPass.isIdle }
    }

    /// Delete Meeting… on the page retires the recovery toast whose Open shows that meeting, and leaves one for
    /// another meeting alone.
    @Test func deletingTheRecoveredMeetingFromItsPageRetiresItsToast() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let other = try await startManual(rig)
        await stopAndSettle(rig, other)
        let id = try await startManual(rig)
        await stopAndSettle(rig, id)
        let library = await library(rig)

        rig.coordinator.showRecovered(count: 1, newestID: id)
        let recovered = try #require(rig.liveToasts[MeetingToasts.recoveredKey])
        await MeetingPageModel(id: other, context: try #require(library.meetingPages)).delete()
        #expect(rig.liveToasts[MeetingToasts.recoveredKey] == recovered)

        await MeetingPageModel(id: id, context: try #require(library.meetingPages)).delete()
        #expect(rig.liveToasts[MeetingToasts.recoveredKey] == nil)
        #expect(rig.retired.contains(MeetingToasts.recoveredKey))
        _ = await rig.choose(.open, onToastAt: recovered)
        #expect(rig.opened.isEmpty)
    }

    /// A Resume offer that ran out while the Mac slept is withdrawn at wake, though no clock timer fired.
    @Test func theResumeOfferExpiresAcrossWake() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let id = try await startManual(rig)
        await rig.coordinator.stop(reason: .callEnded)
        let toast = try #require(rig.liveToasts[MeetingToasts.stopKey])
        rig.sleep.sleep()
        #expect(await rig.until { rig.sleep.acknowledgements == 1 })
        rig.advanceDate(10 * 60)
        rig.sleep.wake()
        #expect(await rig.until { rig.liveToasts[MeetingToasts.stopKey] == nil })
        #expect(rig.coordinator.resumeDeadline(for: id) == nil)
        #expect(!(await rig.choose(.resume, onToastAt: toast)))
        #expect(rig.coordinator.currentMeetingID == nil)
        _ = await rig.until { rig.coordinator.postPass.isIdle }
    }

    /// Delete on a silent stop's toast goes through the library's Trash with Undo, even when the main window had
    /// no undo manager yet.
    @Test func deleteOnTheStopToastUsesTheLibrarysTrashAndUndo() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let library = await library(rig)
        rig.coordinator.onTrashedMeeting = { library.meetingDeleted(id: $0, changeSet: $1) }
        let id = try await startManual(rig)
        await rig.coordinator.stop(reason: .silence)
        #expect(await rig.choose(.delete))
        #expect(try await rig.meeting(id)?.trashedAt != nil)
        await library.reload()
        #expect(library.state.trash.map(\.id) == [id])

        let undo = UndoManager()
        library.undoManager = { undo }
        try #require(undo.undoActionName == "Delete Meeting")
        undo.undo()
        #expect(await rig.until { (try? await rig.meeting(id))?.trashedAt == nil })
        #expect(await rig.state(id, is: .done))
    }

    @Test func aSaveCutOffBySleepIsRecoveredAtWake() async throws {
        let rig = try await MeetingRig(gateFinishes: true)
        defer { rig.remove() }
        rig.speech.holdRepass()
        let gated = try #require(rig.gated)
        let id = try await startCall(rig)
        await rig.tick(2)
        gated.holdFinishes()
        rig.sleep.sleep()
        #expect(await rig.until { gated.heldFinishes == 2 })
        // The save is stuck; the acknowledgement goes at the deadline.
        // The tick loop's sleep and the acknowledgement deadline.
        _ = await eventually { rig.clock.sleepers >= 2 }
        rig.clock.advance(by: MeetingCoordinator.sleepAcknowledgeDeadline)
        #expect(await rig.until { rig.sleep.acknowledgements == 1 })
        #expect(try await rig.meeting(id)?.state == .recording)
        rig.sleep.wake()
        #expect(await rig.state(id, is: .interrupted))
        #expect(await rig.until { rig.notices.contains(.stopped(.sleep, nobodySpoke: false)) })
        gated.releaseFinishes()
        rig.speech.releaseRepass()
        #expect(await rig.state(id, is: .done))
        #expect(rig.speech.snapshot.begins.contains { $0.kind == .meetingRepass })
    }

    /// A wake whose recovery fails waits for the original stop, which still saves, queues the final pass and keeps
    /// the time of the sleep for Resume's gap.
    @Test func failedWakeRecoveryLetsTheOriginalStopFinish() async throws {
        let rig = try await MeetingRig(gateFinishes: true)
        defer { rig.remove() }
        let gated = try #require(rig.gated)
        let id = try await startCall(rig)
        let mic = try #require(rig.mics.first)
        let system = try #require(rig.systems.first)
        mic.yield(TimedChunk(samples: Array(repeating: 0.25, count: 32_000), hostTime: rig.host.value))
        try #require(await rig.until { rig.coordinator.level > MicrophoneCapture.floor })
        let micLevel = rig.coordinator.level
        system.yield(TimedChunk(samples: Array(repeating: 0.5, count: 32_000), hostTime: rig.host.value))
        try #require(await rig.until { rig.coordinator.level > micLevel })
        await rig.tick(2)
        gated.holdFinishes()
        defer { gated.releaseFinishes() }
        gated.failRecovery()
        rig.sleep.sleep()
        try #require(await rig.until { gated.heldFinishes == 2 })
        try #require(await eventually { rig.clock.sleepers >= 2 })
        rig.clock.advance(by: MeetingCoordinator.sleepAcknowledgeDeadline)
        try #require(await rig.until { rig.sleep.acknowledgements == 1 })

        let sleepAt = rig.date.value
        rig.advanceDate(600)
        rig.sleep.wake()
        try #require(await rig.until { gated.failedRecoveries == 1 })
        #expect(try await rig.meeting(id)?.state == .recording)
        #expect(!rig.notices.contains(.stopped(.sleep, nobodySpoke: false)))

        gated.releaseFinishes()
        try #require(await rig.state(id, is: .done))
        try #require(
            await rig.until {
                rig.notices.contains(.stopped(.sleep, nobodySpoke: false)) && rig.coordinator.postPass.isIdle
            })
        let stopped = try #require(try await rig.meeting(id))
        #expect(stopped.autoStopReason == MeetingStopReason.sleep.rawValue)
        #expect(stopped.endedAt == sleepAt)
        #expect(rig.speech.snapshot.begins.filter { $0.kind == .meetingRepass }.count == 2)
        #expect(
            rig.coordinator.resumeDeadline(for: id)
                == rig.date.value.addingTimeInterval(MeetingCoordinator.resumeSeconds))
        #expect(await rig.choose(.resume))
        let resumed = try #require(try await rig.meeting(id))
        let gap = try #require(resumed.spans.first { $0.reason == .paused })
        #expect(gap.endMs - gap.startMs == 600_000)
        await stopAndSettle(rig, id)
    }

    /// The sleep stop's state write fails: the wake recovers the still-journaling row and offers Resume.
    @Test func wakeRecoversAfterTheFinalSleepStateWriteFails() async throws {
        let rig = try await MeetingRig(gateFinishes: true)
        defer { rig.remove() }
        let gated = try #require(rig.gated)
        let id = try await startManual(rig)
        gated.failSleepStopWrite()
        rig.sleep.sleep()
        try #require(await rig.until { rig.sleep.acknowledgements == 1 })
        #expect(try await rig.meeting(id)?.state == .recording)
        #expect(rig.coordinator.postPass.isIdle)

        rig.advanceDate(600)
        rig.sleep.wake()
        try #require(await rig.state(id, is: .done))
        try #require(
            await rig.until {
                rig.notices.contains(.stopped(.sleep, nobodySpoke: false)) && rig.coordinator.postPass.isIdle
            })
        #expect(
            rig.coordinator.resumeDeadline(for: id)
                == rig.date.value.addingTimeInterval(MeetingCoordinator.resumeSeconds))
    }

    /// Resume's state and gap commit together: a failed commit leaves the meeting stopped with its final pass.
    @Test func failedResumeLeavesTheMeetingStoppedAndKeepsItsFinalPass() async throws {
        let rig = try await MeetingRig(gateFinishes: true)
        defer { rig.remove() }
        let store = try #require(rig.gated)
        let id = try await startManual(rig)
        let mic = try #require(rig.mics.first)
        mic.yield(TimedChunk(samples: Array(repeating: 0.25, count: 32_000), hostTime: rig.host.value))
        try #require(await rig.until { rig.coordinator.level > MicrophoneCapture.floor })
        await rig.tick(2)
        rig.speech.holdRepass()
        defer { rig.speech.releaseRepass() }
        await rig.coordinator.stop(reason: .silence)
        try #require(await rig.until { rig.speech.heldRepasses == 1 })
        let stoppedDuration = try #require(try await rig.meeting(id)?.durationMs)
        store.failResume()
        rig.advanceDate(1)
        #expect(await rig.choose(.resume))
        #expect(rig.coordinator.currentMeetingID == nil)
        #expect(rig.mics.count == 1)
        let stopped = try #require(try await rig.meeting(id))
        #expect(stopped.state == .processing)
        #expect(stopped.durationMs == stoppedDuration)
        #expect(stopped.autoStopReason == MeetingStopReason.silence.rawValue)
        #expect(!stopped.spans.contains { $0.reason == .paused })
        rig.speech.releaseRepass()
        #expect(await rig.state(id, is: .done))
    }

    @Test func lowDiskAtStartWarnsAndRecords() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.free = 1_500_000_000
        let id = try await startManual(rig)
        let notice = try #require(rig.notices.first)
        #expect(notice.message == "Only 1.5 GB free. Halo stops recording at 1 GB.")
        rig.free = 800_000_000
        await rig.tick(1, dateStep: 61)
        #expect(rig.coordinator.currentMeetingID == nil)
        let stopped = try #require(rig.notices.last)
        #expect(stopped.message == "Recording stopped: your Mac is almost out of space.")
        #expect(stopped.actions == [.open])
        #expect(await rig.choose(.open))
        #expect(rig.opened == [id])
        _ = await rig.until { rig.coordinator.postPass.isIdle }
    }

    @Test func tooLittleDiskRefusesTheStart() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.free = 800_000_000
        await rig.coordinator.start(source: .manual)
        #expect(rig.coordinator.currentMeetingID == nil)
        #expect(rig.notices == [.diskTooLow])
        #expect(MeetingNotice.diskTooLow.message == "Not enough space to record. Free up space and try again.")
        #expect(try await rig.temporary.store.meetingIDs(in: MeetingState.allCases).isEmpty)
    }

    // MARK: Consent reminder, presenting hint, calendar

    @Test func theConsentReminderShowsAtEachStartAndCopiesTheMessage() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let id = try await startManual(rig)
        #expect(rig.notices.contains(.consentReminder(tellsSpeakersApart: false)))
        #expect(
            MeetingNotice.consentReminder(tellsSpeakersApart: false).message == "Let everyone know you're recording.")
        #expect(MeetingNotice.consentReminder(tellsSpeakersApart: false).actions == [.copyMessage])
        #expect(await rig.choose(.copyMessage, on: "meeting.consentReminder"))
        #expect(rig.pasteboard.string(forType: .string) == "I'm recording this call on my Mac for my notes.")
        #expect(rig.announcements.contains { $0.text == "Copied" && $0.priority == .medium })
        await stopAndSettle(rig, id)
    }

    @Test func theConsentReminderSaysSpeakersAreToldApartWhenTheyWillBe() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.speakerModelReady = true
        let id = try await startManual(rig)
        let notice = MeetingNotice.consentReminder(tellsSpeakersApart: true)
        #expect(rig.notices.contains(notice))
        #expect(
            notice.message
                == "Let everyone know you're recording and that Halo tells speakers apart by their voices.")
        #expect(await rig.choose(.copyMessage, on: "meeting.consentReminder"))
        #expect(
            rig.pasteboard.string(forType: .string)
                == "I'm recording this call on my Mac for my notes. The app tells speakers apart by their voices.")
        // VoiceOver hears what the copied message says, voices included.
        let toast = MeetingToasts.toast(for: notice) { _ in true }
        #expect(
            toast.primary?.hint
                == "Copies a message that says you're recording and that Halo tells speakers apart by their voices.")
        let plain = MeetingToasts.toast(for: .consentReminder(tellsSpeakersApart: false)) { _ in true }
        #expect(plain.primary?.hint == "Copies a message that says you're recording.")
        await stopAndSettle(rig, id)
    }

    @Test func reminderOffGoesStraightToRecording() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.settings.consentReminder = false
        let id = try await startManual(rig)
        #expect(!rig.notices.contains { if case .consentReminder = $0 { true } else { false } })
        #expect(rig.coordinator.activity == .recording(id))
        await stopAndSettle(rig, id)
    }

    @Test func thePresentingHintShowsOnce() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let first = try await startCall(rig)
        #expect(rig.notices.contains(.presentingHint(chord: nil)))
        // As a toast it names what the chord hides: all of Halo, not "this bar".
        #expect(rig.toasts.contains { $0.title == "Presenting? Choose Hide While Presenting in Halo's menu." })
        await stopAndSettle(rig, first)
        rig.coordinator.callActivityChanged(.idle)
        let second = try await startCall(rig)
        #expect(rig.notices.filter { $0 == .presentingHint(chord: nil) }.count == 1)
        await stopAndSettle(rig, second)
    }

    @Test func withoutCalendarAccessNothingIsReadOrAsked() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let id = try await startCall(rig)
        await rig.tick(2)
        let record = try #require(try await rig.meeting(id))
        #expect(record.title == nil)
        #expect(record.calendarSeriesKey == nil)
        #expect(record.occurrenceDate == nil)
        #expect(rig.calendar.queries == 0)
        #expect(rig.calendar.requests == 0)
        await stopAndSettle(rig, id)
    }

    // MARK: Captions, bleed and language

    @Test func echoOnSpeakersTurnsTheGateOnOnce() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.route = .speakers
        let first = "we should ship the new roadmap on friday"
        let second = "and then review the budget with the team"
        rig.speech.script { state in
            state.live[.others] = [
                1: [LiveTranscriptSegment(startMilliseconds: 0, endMilliseconds: 4_000, text: first)],
                2: [LiveTranscriptSegment(startMilliseconds: 4_000, endMilliseconds: 8_000, text: second)],
            ]
            state.live[.me] = [
                6: [LiveTranscriptSegment(startMilliseconds: 500, endMilliseconds: 4_500, text: first)],
                7: [LiveTranscriptSegment(startMilliseconds: 4_200, endMilliseconds: 8_200, text: second)],
            ]
        }
        let id = try await startCall(rig)
        await rig.tick(10)
        #expect(await rig.until { rig.speech.snapshot.gates.count == 1 })
        let gate = try #require(rig.speech.snapshot.gates.first)
        #expect(gate.track == .me)
        #expect(gate.on)
        await rig.tick(2)
        #expect(rig.speech.snapshot.gates.count == 1)
        await stopAndSettle(rig, id)
        let spans = try await spans(rig, id)
        #expect(spans.contains { $0.reason == .bleedGate && $0.track == .me })
        #expect(spans.contains { $0.reason == .speakers && $0.startMs == 0 })
        // Captions are never announced one by one.
        #expect(!rig.announcements.contains { $0.text.contains("roadmap") })
    }

    @Test func onHeadphonesNothingIsGated() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let text = "we should ship the new roadmap on friday"
        rig.speech.script { state in
            state.live[.others] = [1: [LiveTranscriptSegment(startMilliseconds: 0, endMilliseconds: 4_000, text: text)]]
            state.live[.me] = [
                4: [LiveTranscriptSegment(startMilliseconds: 500, endMilliseconds: 4_500, text: text)],
                5: [LiveTranscriptSegment(startMilliseconds: 600, endMilliseconds: 4_600, text: text)],
            ]
        }
        let id = try await startCall(rig)
        await rig.tick(8)
        await stopAndSettle(rig, id)
        #expect(rig.speech.snapshot.gates.isEmpty)
    }

    /// What the captions card was handed, by track.
    @MainActor private final class Captions {
        private(set) var confirmed: [MeetingTrack: [String]] = [:]
        private(set) var tentative: [MeetingTrack: Set<String>] = [:]
        func hear(_ track: MeetingTrack, _ update: LiveTranscriptUpdate) {
            confirmed[track, default: []] += update.confirmed.map(\.text)
            if !update.volatile.isEmpty { tentative[track, default: []].insert(update.volatile) }
        }
    }

    /// Ticks until `condition` holds. The card's words wait for later updates of the call's track, so they need later
    /// ticks, not only time.
    private func tick(_ rig: MeetingRig, until condition: () -> Bool) async -> Bool {
        for _ in 0..<60 where !condition() { await rig.tick() }
        return condition()
    }

    enum Echo: CaseIterable { case afterTheCall, beforeTheCall }

    /// The captions card never shows the call as the person's own words (add-notch-meetings D13), also when the
    /// microphone's copy is confirmed before the call's. `CaptionEchoFilterTests` covers the live engine's pace.
    @Test(arguments: Echo.allCases) func captionsOnSpeakersLeaveTheCallOutOfMe(echo: Echo) async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.route = .speakers
        let call = "we should ship the new roadmap on friday"
        rig.speech.script { state in
            state.live[.others] = [
                (echo == .afterTheCall ? 1 : 3): [
                    LiveTranscriptSegment(startMilliseconds: 0, endMilliseconds: 4_000, text: call)
                ]
            ]
            state.live[.me] = [
                2: [LiveTranscriptSegment(startMilliseconds: 500, endMilliseconds: 4_500, text: call)],
                4: [LiveTranscriptSegment(startMilliseconds: 5_000, endMilliseconds: 7_000, text: "fine by me")],
            ]
            state.volatile = [.me: "we should ship", .others: "so what about"]
        }
        let captions = Captions()
        rig.coordinator.onCaption = { captions.hear($0, $1) }
        let id = try await startCall(rig)
        #expect(await tick(rig) { captions.confirmed[.me] == ["fine by me"] })
        #expect(captions.confirmed[.others] == [call])
        #expect(captions.tentative == [.others: ["so what about"]], "nothing checks Me's tentative words")
        await stopAndSettle(rig, id)
        // The transcript still keeps every line; its page marks the echo by its own rules.
        #expect(rig.coordinator.onCaption != nil)
    }

    /// With headphones the microphone hears no call: Me's words come at once, tentative ones included.
    @Test func captionsOnHeadphonesKeepMyTentativeWords() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.speech.script { state in
            state.live[.me] = [2: [LiveTranscriptSegmentFixture.make("fine by me")]]
            state.volatile = [.me: "and then"]
        }
        let captions = Captions()
        rig.coordinator.onCaption = { captions.hear($0, $1) }
        let id = try await startCall(rig)
        await rig.tick(3)
        #expect(await rig.until { captions.confirmed[.me] == ["fine by me"] })
        #expect(captions.tentative[.me] == ["and then"])
        await stopAndSettle(rig, id)
    }

    /// One room has no call to repeat, so every word shows, on speakers too.
    @Test func captionsInPersonKeepEverything() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.route = .speakers
        rig.speech.script { state in
            state.live[.me] = [2: [LiveTranscriptSegmentFixture.make("welcome everyone")]]
            state.volatile = [.me: "so today"]
        }
        let captions = Captions()
        rig.coordinator.onCaption = { captions.hear($0, $1) }
        let id = try await startManual(rig)
        await rig.tick(3)
        #expect(await rig.until { captions.confirmed == [.me: ["welcome everyone"]] })
        #expect(captions.tentative == [.me: ["so today"]])
        await stopAndSettle(rig, id)
    }

    /// Turning the card off drops the words that still waited for the call, so none show when it comes back.
    @Test func captionsTurnedOffForgetTheWaitingWords() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let captions = Captions()
        let id = try await startWithWaitingWords(rig, captions)
        rig.coordinator.onCaption = nil
        rig.coordinator.onCaption = { captions.hear($0, $1) }
        rig.speech.script { $0.transcribed = [:] }
        await rig.tick(6)
        #expect(captions.confirmed[.me] ?? [] == [])
        await stopAndSettle(rig, id)
    }

    /// Starts a call on speakers whose track is never transcribed, so Me's "fine by me" waits. It is in the store from
    /// that moment. Clear `transcribed` to let the call's track catch up.
    private func startWithWaitingWords(_ rig: MeetingRig, _ captions: Captions) async throws -> String {
        rig.route = .speakers
        rig.speech.script { state in
            state.live[.me] = [2: [LiveTranscriptSegmentFixture.make("fine by me")]]
            state.transcribed[.others] = 0..<0
        }
        rig.coordinator.onCaption = { captions.hear($0, $1) }
        let id = try await startCall(rig)
        // Three ticks bring a session's second update, a recorded second each and half a second behind.
        await rig.tick(3)
        try #require(await rig.until { (try? await rig.temporary.store.meetingSegments(id: id))?.isEmpty == false })
        #expect(captions.confirmed[.me] ?? [] == [])
        return id
    }

    /// Scripts Me's next update to confirm `segments`.
    private func sayNext(_ rig: MeetingRig, _ segments: [LiveTranscriptSegment]) {
        rig.speech.script { state in
            let mine = state.requests.values.filter { $0.track == .me }.compactMap { state.updates[$0.sessionID] }
            state.live[.me] = [(mine.max() ?? 0) + 1: segments]
        }
    }

    /// A new language drops them too, and the last words of the old one, which the closing sessions still confirm: the
    /// card starts again without a word of it. The transcript keeps them.
    @Test func aNewLanguageForgetsWhatWasSaidBefore() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let captions = Captions()
        let id = try await startWithWaitingWords(rig, captions)
        let old = LiveTranscriptSegment(startMilliseconds: 1_200, endMilliseconds: 1_900, text: "the old language")
        rig.speech.script { state in
            state.liveTail = [.me: [old], .others: [old]]
            state.transcribed = [:]
            state.live = [
                .others: [6: [LiveTranscriptSegment(startMilliseconds: 4_000, endMilliseconds: 4_800, text: "und nun")]]
            ]
        }
        await rig.coordinator.setLanguage(.de, meetingID: id)
        #expect(await tick(rig) { captions.confirmed[.others]?.isEmpty == false })
        #expect(captions.confirmed[.others] == ["und nun"])
        #expect(captions.confirmed[.me] ?? [] == [])
        #expect(
            await rig.until {
                let kept = (try? await rig.temporary.store.meetingSegments(id: id)) ?? []
                return kept.filter { $0.text == old.text }.count == 2
            })
        await stopAndSettle(rig, id)
    }

    /// A meeting started before the call was joined counts as in person. Turning that off starts the card over: what
    /// was said until then may be the call's, and its row would read "Me" from now on.
    @Test func turningInPersonOffForgetsWhatWasSaidBefore() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.route = .speakers
        rig.speech.script { $0.live[.me] = [2: [LiveTranscriptSegmentFixture.make("hello from the call")]] }
        let captions = Captions()
        var restarts = 0
        rig.coordinator.onCaption = { captions.hear($0, $1) }
        rig.coordinator.onCaptionsRestarted = { restarts += 1 }
        let id = try await startManual(rig)
        #expect(await tick(rig) { captions.confirmed[.me] == ["hello from the call"] }, "in the room")
        rig.coordinator.callActivityChanged(MeetingRig.zoom())
        await rig.coordinator.setInPerson(false, meetingID: id)
        #expect(restarts == 1)
        let now = rig.coordinator.elapsedMilliseconds
        sayNext(
            rig,
            [
                LiveTranscriptSegment(startMilliseconds: 900, endMilliseconds: 1_500, text: "the call goes on"),
                LiveTranscriptSegment(
                    startMilliseconds: now + 5_000, endMilliseconds: now + 6_000, text: "I will send it on Monday"),
            ])
        #expect(await tick(rig) { captions.confirmed[.me]?.last == "I will send it on Monday" })
        #expect(captions.confirmed[.me] == ["hello from the call", "I will send it on Monday"])
        await stopAndSettle(rig, id)
    }

    /// Without the call's own audio nothing can tell the two sides apart on speakers, so no words show and the card
    /// says why. With headphones they show again.
    @Test func captionsOnSpeakersNeedTheCallsAudio() async throws {
        let rig = try await MeetingRig(probe: .notGranted)
        defer { rig.remove() }
        let captions = Captions()
        let id = try await startWithWaitingWords(rig, captions)
        #expect(rig.coordinator.captionsNeedCallAudio)
        rig.coordinator.routeChanged(.headphones)
        #expect(!rig.coordinator.captionsNeedCallAudio)
        let now = rig.coordinator.elapsedMilliseconds
        sayNext(
            rig,
            [LiveTranscriptSegment(startMilliseconds: now + 3_000, endMilliseconds: now + 3_800, text: "let us start")])
        #expect(await tick(rig) { captions.confirmed[.me]?.isEmpty == false })
        #expect(captions.confirmed[.me] == ["let us start"])
        await stopAndSettle(rig, id)
    }

    /// Words said on speakers wait for the call's track also after the sound left them, and they still come before
    /// Me's newer ones. Me's tentative words show once they are newer than the change.
    @Test func captionsAfterTheSpeakersKeepTheirOrder() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.speech.script { $0.volatile = [.me: "and then"] }
        let captions = Captions()
        let id = try await startWithWaitingWords(rig, captions)
        #expect(captions.tentative[.me] == nil)
        rig.coordinator.routeChanged(.headphones)
        let now = rig.coordinator.elapsedMilliseconds
        sayNext(
            rig,
            [LiveTranscriptSegment(startMilliseconds: now + 3_000, endMilliseconds: now + 3_800, text: "let us start")])
        #expect(await tick(rig) { captions.tentative[.me] == ["and then"] })
        #expect(captions.confirmed[.me] ?? [] == [], "the first line still waits, and the second behind it")
        rig.speech.script { $0.transcribed = [:] }
        #expect(await tick(rig) { captions.confirmed[.me]?.isEmpty == false })
        #expect(captions.confirmed[.me] == ["fine by me", "let us start"])
        await stopAndSettle(rig, id)
    }

    /// One second of the call's audio, `second` seconds after the meeting began at `start`.
    private func hearCall(_ rig: MeetingRig, _ second: Double, from start: UInt64, discontinuity: Bool = false) {
        rig.systems.last?.yield(
            TimedChunk(
                samples: [Float](repeating: 0.1, count: 16_000),
                hostTime: start + UInt64(second * Double(MeetingRig.ticksPerSecond)), discontinuity: discontinuity))
    }

    enum ShortHole: CaseIterable { case none, lostMoment, idleTap, otherSpeakers, pauseAndResume }

    /// The call's track has a short hole at about 8 s: the tap missed a moment, was idle and starts again, moved to
    /// other speakers, or starts again after Pause. What the person said at 1 to 3 s, while the call was recorded,
    /// still shows.
    @Test(arguments: ShortHole.allCases) func wordsSaidBeforeAHoleInTheCallStillShow(hole: ShortHole) async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.route = .speakers
        let mine = "I will send the budget on Monday"
        rig.speech.script { state in
            state.live[.me] = [
                12: [LiveTranscriptSegment(startMilliseconds: 1_000, endMilliseconds: 3_000, text: mine)]
            ]
        }
        let captions = Captions()
        rig.coordinator.onCaption = { captions.hear($0, $1) }
        let start = rig.host.value
        let id = try await startCall(rig)
        for second in 0..<8 {
            if hole != .idleTap || second == 0 { hearCall(rig, Double(second), from: start) }
            await rig.tick()
        }
        switch hole {
        case .none: hearCall(rig, 8, from: start)
        case .lostMoment: hearCall(rig, 8.025, from: start, discontinuity: true)
        case .idleTap: hearCall(rig, 8.2, from: start, discontinuity: true)
        case .otherSpeakers:
            rig.systems.last?.post(.rebuilt(.output))
            hearCall(rig, 8.3, from: start, discontinuity: true)
        case .pauseAndResume:
            await rig.coordinator.pause()
            rig.host.set(rig.host.value + 2 * MeetingRig.ticksPerSecond)
            await rig.coordinator.resume()
            hearCall(rig, 10.2, from: start, discontinuity: true)
        }
        #expect(await tick(rig) { captions.confirmed[.me]?.isEmpty == false }, "\(hole)")
        #expect(captions.confirmed[.me] == [mine], "\(hole)")
        await stopAndSettle(rig, id)
    }

    enum LongHole: CaseIterable { case otherSpeakers, stalledTap }

    /// While the tap is built again, or is stalled, the call's track holds silence, also over the seconds that were
    /// saved before the audio came back. What the call said then never shows as the person's own.
    @Test(arguments: LongHole.allCases) func theCallInAHoleNeverShowsAsMe(hole: LongHole) async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.route = .speakers
        let mine = "I will send the budget on Monday"
        rig.speech.script { state in
            state.live[.me] = [
                16: [
                    LiveTranscriptSegment(
                        startMilliseconds: 8_100, endMilliseconds: 8_900, text: "so the roadmap is final then"),
                    LiveTranscriptSegment(startMilliseconds: 14_000, endMilliseconds: 15_500, text: mine),
                ]
            ]
        }
        let captions = Captions()
        rig.coordinator.onCaption = { captions.hear($0, $1) }
        let start = rig.host.value
        let id = try await startCall(rig)
        for second in 0..<8 {
            hearCall(rig, Double(second), from: start)
            await rig.tick()
        }
        switch hole {
        case .otherSpeakers:
            rig.systems.last?.post(.rebuilt(.output))
            await rig.tick(2)
            hearCall(rig, 9.4, from: start, discontinuity: true)
        case .stalledTap:
            await rig.tick(4)
            rig.systems.last?.post(.rebuilt(.stalled))
            await rig.tick()
            hearCall(rig, 12.5, from: start, discontinuity: true)
        }
        #expect(await tick(rig) { captions.confirmed[.me]?.contains(mine) == true }, "\(hole)")
        #expect(captions.confirmed[.me] == [mine], "\(hole)")
        await stopAndSettle(rig, id)
    }

    /// The microphone's copy of the call's sentence has one word heard differently.
    @Test func theCallHeardALittleDifferentlyNeverShowsAsMe() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.route = .speakers
        let (call, mine) = ("we can ship it on Friday", "I will send the budget on Monday")
        rig.speech.script { state in
            state.live[.others] = [
                4: [LiveTranscriptSegment(startMilliseconds: 1_000, endMilliseconds: 3_000, text: call)]
            ]
            state.live[.me] = [
                4: [
                    LiveTranscriptSegment(
                        startMilliseconds: 1_060, endMilliseconds: 3_060, text: "we can chip it on Friday")
                ],
                9: [LiveTranscriptSegment(startMilliseconds: 6_500, endMilliseconds: 8_000, text: mine)],
            ]
        }
        let captions = Captions()
        rig.coordinator.onCaption = { captions.hear($0, $1) }
        let id = try await startCall(rig)
        #expect(await tick(rig) { captions.confirmed[.me]?.contains(mine) == true })
        #expect(captions.confirmed == [.me: [mine], .others: [call]])
        await stopAndSettle(rig, id)
    }

    /// The call's audio is recorded, but its captions cannot open: nothing can tell the two sides apart on speakers,
    /// and the card says why it shows no words.
    @Test func captionsOnSpeakersNeedTheCallsCaptions() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.route = .speakers
        rig.speech.script { state in
            state.noLive = [.others]
            state.live[.me] = [2: [LiveTranscriptSegmentFixture.make("fine by me")]]
        }
        let captions = Captions()
        rig.coordinator.onCaption = { captions.hear($0, $1) }
        let id = try await startCall(rig)
        await rig.tick(4)
        #expect(!rig.coordinator.captionsNeedCallAudio, "the call's captions may still come")
        #expect(await tick(rig) { rig.coordinator.captionsNeedCallAudio })
        #expect(captions.confirmed[.me] ?? [] == [])
        rig.coordinator.routeChanged(.headphones)
        #expect(!rig.coordinator.captionsNeedCallAudio)
        await stopAndSettle(rig, id)
    }

    @Test func liveCaptionsAreStoredOnTheMeetingTimeline() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.speech.holdRepass()
        rig.speech.script { state in
            state.live[.others] = [
                2: [LiveTranscriptSegment(startMilliseconds: 100, endMilliseconds: 900, text: "hello from the call")]
            ]
        }
        let id = try await startCall(rig)
        await rig.tick(4)
        await rig.coordinator.stop(reason: .owner)
        let segments = try await rig.temporary.store.meetingSegments(id: id)
        #expect(segments.map(\.text) == ["hello from the call"])
        #expect(segments.first?.pass == .live)
        #expect(segments.first?.track == .others)
        rig.speech.releaseRepass()
        _ = await rig.until { rig.coordinator.postPass.isIdle }
    }

    @Test func changingTheLanguageReopensBothLiveSessions() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let id = try await startCall(rig)
        await rig.tick(3)
        #expect(await rig.until { rig.speech.liveBegins(.me).map(\.language) == [.en] })
        await rig.coordinator.setLanguage(.de, meetingID: id)
        await rig.tick(2)
        #expect(await rig.until { rig.speech.liveBegins(.others).map(\.language) == [.en, .de] })
        #expect(await rig.until { rig.speech.liveBegins(.me).map(\.language) == [.en, .de] })
        #expect(rig.speech.snapshot.finished.filter { $0.kind == .meetingLive }.count == 2)
        #expect(try await rig.meeting(id)?.language == "de")
        await stopAndSettle(rig, id)
    }

    @Test func japaneseHasNoCaptionsButFlagsAndAnAppleFinalPass() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.language = .ja
        let id = try await startCall(rig)
        await rig.tick(3)
        #expect(await rig.until { rig.speech.liveBegins(.me).first?.language == .ja })
        await stopAndSettle(rig, id)
        let repass = rig.speech.snapshot.begins.filter { $0.kind == .meetingRepass }
        #expect(repass.map(\.language) == [.ja, .ja])
        #expect(try await rig.meeting(id)?.state == .done)
    }

    @Test func aLanguageWithNoEngineKeepsTheAudio() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.language = .ja
        rig.speech.script { $0.noEngine = [.ja] }
        let id = try await startCall(rig)
        await rig.tick(3)
        await stopAndSettle(rig, id)
        let record = try #require(try await rig.meeting(id))
        #expect(record.state == .failed)
        #expect(record.hasAudio)
        #expect(try await rig.temporary.store.meetingSegments(id: id).isEmpty)
    }

    @Test func delayedLiveCaptionsUseTheRouteAtCaptureTime() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.speech.script { state in
            state.live[.me] = [
                5: [
                    LiveTranscriptSegment(startMilliseconds: 0, endMilliseconds: 1_500, text: "first headphones"),
                    LiveTranscriptSegment(startMilliseconds: 1_600, endMilliseconds: 2_000, text: "switch overlap"),
                    LiveTranscriptSegment(startMilliseconds: 2_500, endMilliseconds: 3_500, text: "closed speakers"),
                    LiveTranscriptSegment(startMilliseconds: 3_750, endMilliseconds: 4_500, text: "second headphones"),
                    LiveTranscriptSegment(startMilliseconds: 4_800, endMilliseconds: 5_000, text: "open speakers"),
                ]
            ]
            state.repass[.me] = .failure(
                MeetingPassFailure(error: .engineFailed(description: "crashed"), stoppedMilliseconds: 1_000))
        }
        let id = try await startCall(rig)
        rig.host.set(rig.host.value + MeetingRig.ticksPerSecond * 3 / 4)
        await rig.tick()
        rig.coordinator.routeChanged(.speakers)
        await rig.tick(2)
        rig.coordinator.routeChanged(.headphones)
        await rig.tick()
        rig.coordinator.routeChanged(.speakers)
        await rig.tick()
        try #require(
            await rig.until {
                (try? await rig.temporary.store.meetingSegments(id: id).count) == 5
            })
        await stopAndSettle(rig, id)
        #expect(try await rig.meeting(id)?.state == .failed)
        let captions = try await rig.temporary.store.meetingSegments(id: id)
        #expect(captions.map(\.taint) == [.firstParty, .mixed, .mixed, .firstParty, .mixed])
    }

    // MARK: Final pass

    @Test func aFailedFinalPassPreservesTheGateFlagOnLiveCaptions() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.route = .speakers
        rig.speech.script { state in
            state.live[.me] = [
                2: [
                    LiveTranscriptSegment(startMilliseconds: 0, endMilliseconds: 400, text: "before gate"),
                    LiveTranscriptSegment(
                        startMilliseconds: 400, endMilliseconds: 800, text: "after gate", gated: true),
                ]
            ]
            state.repass[.me] = .failure(
                MeetingPassFailure(error: .engineFailed(description: "crashed"), stoppedMilliseconds: 1_000))
        }
        let id = try await startCall(rig)
        await rig.tick(4)
        await stopAndSettle(rig, id)
        #expect(try await rig.meeting(id)?.state == .failed)
        let segments = try await rig.temporary.store.meetingSegments(id: id)
        #expect(segments.map(\.pass) == [.live, .live])
        #expect(segments.map(\.gated) == [false, true])
    }

    @Test func aFailedFinalPassKeepsLiveTextAndRetrySucceeds() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.speech.script { state in
            state.live[.me] = [
                2: [LiveTranscriptSegment(startMilliseconds: 0, endMilliseconds: 800, text: "live words")]
            ]
            state.repass[.me] = .failure(
                MeetingPassFailure(error: .engineFailed(description: "crashed"), stoppedMilliseconds: 1_000))
        }
        let id = try await startCall(rig)
        await rig.tick(4)
        await stopAndSettle(rig, id)
        let failed = try #require(try await rig.meeting(id))
        #expect(failed.state == .failed)
        #expect(failed.finalStoppedMs == 1_000)
        #expect(try await rig.temporary.store.meetingSegments(id: id).map(\.pass) == [.live])
        rig.speech.script { $0.repass[.me] = nil }
        await rig.coordinator.redoFinalTranscript(meetingID: id)
        #expect(await rig.state(id, is: .done))
        let segments = try await rig.temporary.store.meetingSegments(id: id)
        #expect(!segments.isEmpty)
        #expect(segments.allSatisfy { $0.pass == .final })
    }

    @Test func aSecondTrackFailurePreservesBothLiveTracksUntilRetry() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.speech.script { state in
            state.live[.me] = [
                1: [LiveTranscriptSegment(startMilliseconds: 0, endMilliseconds: 800, text: "pineapple")]
            ]
            state.live[.others] = [
                1: [LiveTranscriptSegment(startMilliseconds: 0, endMilliseconds: 800, text: "lychee")]
            ]
            state.repass[.others] = .failure(
                MeetingPassFailure(error: .engineFailed(description: "crashed"), stoppedMilliseconds: 1_000))
        }
        let id = try await startCall(rig)
        let store = rig.temporary.store
        await rig.tick(4)
        try #require(await rig.until { (try? await store.meetingSegments(id: id).count) == 2 })
        let live = try await store.meetingSegments(id: id)

        await stopAndSettle(rig, id)
        let failed = try #require(try await rig.meeting(id))
        #expect(failed.state == .failed)
        #expect(failed.finalStoppedMs == 1_000)
        #expect(failed.finalEngine == nil)
        #expect(try await store.meetingSegments(id: id) == live)
        #expect(try await store.search(.meeting, query: "pineapple") == [id])
        #expect(try await store.search(.meeting, query: "lychee") == [id])

        rig.speech.script { $0.repass[.others] = nil }
        await rig.coordinator.redoFinalTranscript(meetingID: id)
        try #require(await rig.state(id, is: .done))
        let final = try await store.meetingSegments(id: id)
        #expect(Set(final.map(\.track)) == [.me, .others])
        #expect(final.map(\.pass) == [.final, .final])
        #expect(try await store.search(.meeting, query: "pineapple").isEmpty)
        #expect(try await store.search(.meeting, query: "lychee").isEmpty)
    }

    @Test func activityGoesRecordingProcessingIdle() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let log = ActivityLog(rig.coordinator)
        let id = try await startManual(rig)
        await rig.tick()
        await rig.coordinator.stop(reason: .owner)
        // The observation callback samples activity in a separate main-actor task.
        #expect(await rig.until { log.values.dropFirst().last == .idle })
        #expect(rig.coordinator.activity == .idle)
        #expect(log.values == [.idle, .recording(id), .processing(id), .idle])
        #expect(rig.announcements.first.map { $0.text == "Recording started" && $0.priority == .medium } == true)
    }

    // MARK: Review fixes

    /// Redo Final Transcript on another meeting while one records keeps the recording's activity through its pass.
    @Test func redoingAnotherMeetingKeepsTheRecordingActivity() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let earlier = try await startManual(rig)
        await rig.tick()
        await stopAndSettle(rig, earlier)
        #expect(try await rig.meeting(earlier)?.state == .done)
        let id = try await startManual(rig)
        await rig.coordinator.redoFinalTranscript(meetingID: earlier)
        #expect(rig.coordinator.activity == .recording(id))
        #expect(await rig.state(earlier, is: .done))
        _ = await rig.until { rig.coordinator.postPass.isIdle }
        #expect(rig.coordinator.activity == .recording(id))
        await stopAndSettle(rig, id)
    }

    /// The speech service restarted mid-meeting: live captions reopen at the next second, so speech flags keep
    /// coming and the silence rule never stops a call in which people still talk.
    @Test func liveCaptionsReopenAfterTheServiceLosesTheirSessions() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.speech.script { $0.meSpeech = [true] }
        let id = try await startManual(rig)
        await rig.tick(2)
        #expect(await rig.until { rig.speech.snapshot.updates.values.reduce(0, +) >= 1 })
        rig.speech.dropLiveSessions()
        // The next second's update fails and drops the lost session.
        await rig.tick()
        #expect(await rig.until { !rig.speech.snapshot.cancelled.isEmpty })
        // Then 20 minutes of talk, a minute per second, each second's flag handled before the next.
        for _ in 0..<20 {
            let before = rig.speech.snapshot.updates.values.reduce(0, +)
            await rig.tick(1, dateStep: 60)
            _ = await rig.until { rig.speech.snapshot.updates.values.reduce(0, +) > before }
        }
        #expect(rig.speech.liveBegins(.me).count == 2)
        #expect(rig.coordinator.currentMeetingID == id)
        #expect(!rig.notices.contains { if case .stopped = $0 { true } else { false } })
        await stopAndSettle(rig, id)
    }

    /// A microphone that cannot start: the bar and VoiceOver say so and no empty meeting is left in the library.
    @Test func aMicrophoneThatCannotStartSaysSoAndKeepsNoMeeting() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.micFails = true
        await rig.coordinator.start(source: .manual)
        #expect(rig.coordinator.currentMeetingID == nil)
        #expect(rig.coordinator.activity == .idle)
        #expect(rig.notices.last == .microphoneUnavailable)
        #expect(MeetingNotice.microphoneUnavailable.message == "Microphone unavailable.")
        // A toast the notice center announces at high priority, never also the meeting announcer.
        #expect(rig.toasts.last?.title == "Microphone unavailable.")
        #expect(rig.toasts.last?.role == .warning)
        #expect(!rig.announcements.contains { $0.text == "Microphone unavailable." })
        #expect(try await rig.temporary.store.meetingIDs(in: MeetingState.allCases).isEmpty)
        #expect(rig.power.calls.isEmpty)
    }

    /// Resume after Pause with a microphone that cannot start says so and stays paused.
    @Test func aResumeWhoseMicrophoneCannotStartSaysSo() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let id = try await startManual(rig)
        await rig.coordinator.pause()
        rig.mics.last?.setFails(true)
        await rig.coordinator.resume()
        #expect(rig.notices.last == .microphoneUnavailable)
        #expect(rig.coordinator.activity == .paused(id))
        rig.mics.last?.setFails(false)
        await stopAndSettle(rig, id)
    }

    /// Spec "In-person meetings": on stops the tap; off starts a new one with an `othersUnavailable` span before it.
    @Test func turningInPersonOnAndOffDuringARecordingStopsAndStartsTheTap() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let id = try await startCall(rig)
        await rig.tick(2)
        let on = await rig.coordinator.setInPerson(true, meetingID: id)
        #expect(on != nil)
        #expect(rig.systems.first?.stops == 1)
        #expect(try await rig.meeting(id)?.inPerson == true)
        await rig.tick(2)
        let off = await rig.coordinator.setInPerson(false, meetingID: id)
        #expect(off != nil)
        #expect(rig.systems.count == 2)
        #expect(rig.systems.last?.starts == 1)
        await rig.tick(2)
        await stopAndSettle(rig, id)
        let record = try #require(try await rig.meeting(id))
        #expect(!record.inPerson)
        let unavailable = try #require(record.spans.first { $0.reason == .othersUnavailable })
        #expect(unavailable.track == .others)
        #expect(unavailable.startMs == 2_000)
        #expect(unavailable.endMs == 4_000)
    }

    /// Spec "Free-space floor": free space is checked every 60 s, and below 1 GB the meeting stops with `diskFull`.
    @Test func runningOutOfSpaceMidMeetingStopsWithDiskFull() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.free = 5_000_000_000
        let id = try await startManual(rig)
        #expect(!rig.notices.contains { if case .diskLow = $0 { true } else { false } })
        await rig.tick(1)
        rig.free = 500_000_000
        await rig.tick(1, dateStep: 58)
        #expect(rig.coordinator.currentMeetingID == id)
        await rig.tick(1)
        #expect(rig.coordinator.currentMeetingID == nil)
        let notice = try #require(rig.notices.last)
        #expect(notice == .stopped(.diskFull, nobodySpoke: true))
        #expect(notice.message == "Recording stopped: your Mac is almost out of space.")
        #expect(notice.actions == [.open])
        #expect(rig.coordinator.resumeDeadline(for: id) == nil)
        #expect(try await rig.meeting(id)?.autoStopReason == "diskFull")
        _ = await rig.until { rig.coordinator.postPass.isIdle }
    }
}
