import Foundation
import HaloCore
import HaloData
import HaloPlatform
import HaloUI
import Synchronization
import Testing

@testable import Halo

/// The first meeting use window (add-meeting-capture D14) over the coordinator's fakes: consent first, then the
/// Meeting audio row driven by a fake probe, the Calendar row and Settings' Set Up Meetings….
@MainActor @Suite struct MeetingAudioStepTests {
    /// A probe whose answer the test switches.
    final class SwitchProbe: TapProbeRunner {
        let nonZero = MeetingBox(false)
        let runs = MeetingBox(0)

        func run() async throws -> TapProbeReading {
            runs.set(runs.value + 1)
            return TapProbeReading(samples: nonZero.value ? [0, 0.2] : [0, 0])
        }
    }

    private final class Panes {
        var opened: [SystemSettingsPane] = []
    }

    private func model(
        _ rig: MeetingRig, mode: MeetingAudioStepState.Mode, probe: SwitchProbe, clock: TestClock,
        panes: Panes = Panes()
    ) -> MeetingAudioStepModel {
        MeetingAudioStepModel(
            mode: mode,
            dependencies: MeetingAudioStepModel.Dependencies(
                settings: rig.settings, probe: probe,
                calendar: CalendarLink(source: rig.calendar, now: { rig.date.value }),
                openPane: { panes.opened.append($0) }, models: { [] }, download: { _ in }, clock: clock,
                coordinator: rig.coordinator))
    }

    /// Moves the window's probe clock one second once the probe loop sleeps.
    private func probeSecond(_ clock: TestClock) async {
        _ = await eventually { clock.sleepers > 0 }
        clock.advance(by: .seconds(1))
    }

    private func stop(_ rig: MeetingRig) async {
        await rig.coordinator.stop(reason: .owner)
        _ = await rig.until { rig.coordinator.postPass.isIdle }
    }

    /// Nothing records and no consent window opens before the Terms are accepted, whoever starts the meeting.
    @Test(arguments: [true, false]) func aMeetingWaitsForTheTerms(consentShown: Bool) async throws {
        let rig = try await MeetingRig(consentShown: consentShown)
        defer { rig.remove() }
        rig.termsAccepted = false
        await rig.coordinator.start(source: .manual)
        #expect(rig.termsAsked == 1)
        #expect(rig.firstUses == 0)
        #expect(rig.mics.isEmpty)
        #expect(rig.coordinator.currentMeetingID == nil)

        rig.termsAccepted = true
        await rig.coordinator.start(source: .manual)
        #expect(rig.termsAsked == 1)
        #expect(rig.firstUses == (consentShown ? 0 : 1))
        #expect((rig.coordinator.currentMeetingID != nil) == consentShown)
        if consentShown { await stop(rig) }
    }

    /// Spec "First meeting" and "Consent text": no audio before Continue; after it the Me track records.
    @Test func firstMeetingRecordsOnlyAfterContinue() async throws {
        let rig = try await MeetingRig(consentShown: false, probe: nil)
        defer { rig.remove() }
        await rig.coordinator.start(source: .manual)
        #expect(rig.firstUses == 1)
        #expect(rig.mics.isEmpty)
        #expect(rig.coordinator.currentMeetingID == nil)
        let step = model(rig, mode: .firstUse, probe: SwitchProbe(), clock: TestClock())
        #expect(step.state.headline == "Before you record")
        #expect(
            step.state.paragraph
                == "Halo records your microphone and the call's audio on this Mac. Some places require everyone's "
                + "consent before you record a call, including several US states. Let people know. If you download "
                + "the speaker model, Halo also tells people apart by their voices. Tell them that too.")
        #expect(step.state.primaryTitle == "Continue")
        #expect(!step.state.showsRows)

        await step.primary()
        let id = try #require(rig.coordinator.currentMeetingID)
        #expect(rig.mics.count == 1)
        #expect(rig.mics.first?.startCount == 1)
        #expect(rig.settings.consentShown)
        #expect(step.state.showsRows)
        #expect(step.state.primaryTitle == "Done")
        #expect(step.state.audio == .notRequested)
        #expect(step.state.audioButtons == [.allowAudio, .skipAudio])
        await stop(rig)
        #expect(try await rig.meeting(id)?.state == .done)

        // Shown once: the next start records at once.
        await rig.coordinator.start(source: .manual)
        #expect(rig.firstUses == 1)
        #expect(rig.coordinator.currentMeetingID != nil)
        await stop(rig)
    }

    /// Spec "Decline consent": Don't Record (or Escape) closes the window and nothing records.
    @Test func dontRecordClosesTheWindowAndRecordsNothing() async throws {
        let rig = try await MeetingRig(consentShown: false, probe: nil)
        defer { rig.remove() }
        await rig.coordinator.start(source: .manual)
        let step = model(rig, mode: .firstUse, probe: SwitchProbe(), clock: TestClock())
        #expect(step.state.declineButtonTitle == "Don't Record")
        step.decline()
        #expect(step.finished)
        // The window's close runs `closed()`.
        step.closed()
        #expect(rig.coordinator.currentMeetingID == nil)
        #expect(rig.mics.isEmpty)
        #expect(!rig.settings.consentShown)
        // A later start asks again.
        await rig.coordinator.start(source: .manual)
        #expect(rig.firstUses == 2)
        let setUp = model(rig, mode: .setUp, probe: SwitchProbe(), clock: TestClock())
        #expect(setUp.state.declineButtonTitle == nil)
    }

    /// Spec "Grant lands later" and "Granted".
    @Test func grantLandsLaterStartsTheOthersTrack() async throws {
        let rig = try await MeetingRig(consentShown: false, probe: nil)
        defer { rig.remove() }
        rig.coordinator.callActivityChanged(MeetingRig.zoom())
        await rig.coordinator.perform(.record)
        let probe = SwitchProbe()
        let clock = TestClock()
        let step = model(rig, mode: .firstUse, probe: probe, clock: clock)
        await step.primary()
        let id = try #require(rig.coordinator.currentMeetingID)
        await step.perform(.allowAudio)
        #expect(await eventually { probe.runs.value >= 1 })
        #expect(step.state.audio == .waiting(showsSettings: false))
        #expect(step.state.audioWords == "Waiting")
        #expect(step.state.paragraph == MeetingAudioStepState.rowsParagraph)
        #expect(rig.systems.isEmpty)

        await rig.tick(40)
        probe.nonZero.set(true)
        await probeSecond(clock)
        #expect(await eventually { step.state.audio == .granted })
        #expect(step.state.audioWords == "Allowed")
        #expect(
            step.state.paragraph == "Meeting audio is allowed. You can review the remaining options or click Done.")
        #expect(rig.settings.lastProbe == .granted)
        #expect(rig.systems.count == 1)
        await rig.tick(2)
        await stop(rig)
        let record = try #require(try await rig.meeting(id))
        #expect(record.othersCaptured == .yes)
        let unavailable = try #require(record.spans.first { $0.reason == .othersUnavailable })
        #expect(unavailable.startMs == 0)
        #expect(unavailable.endMs == 40_000)
    }

    @Test func previousDenialDoesNotProbeUntilAllow() async throws {
        let rig = try await MeetingRig(consentShown: false, probe: .notGranted)
        defer { rig.remove() }
        let probe = SwitchProbe()
        probe.nonZero.set(true)
        let settings = model(rig, mode: .setUp, probe: probe, clock: TestClock())
        await settings.becameActive()
        #expect(probe.runs.value == 0)
        #expect(settings.state.audio == .notGranted)

        await rig.coordinator.start(source: .manual)
        let firstUse = model(rig, mode: .firstUse, probe: probe, clock: TestClock())
        await firstUse.primary()
        await firstUse.becameActive()
        #expect(probe.runs.value == 0)
        #expect(firstUse.state.audio == .notGranted)

        await firstUse.perform(.allowAudio)
        #expect(await eventually { firstUse.state.audio == .granted })
        #expect(probe.runs.value == 1)
        firstUse.closed()
        await stop(rig)
    }

    /// Spec "Never Allowed without proof".
    @Test func zerosForTwelveSecondsNeverReadAllowed() async throws {
        let rig = try await MeetingRig(consentShown: false, probe: nil)
        defer { rig.remove() }
        await rig.coordinator.start(source: .manual)
        let probe = SwitchProbe()
        let clock = TestClock()
        let panes = Panes()
        let step = model(rig, mode: .firstUse, probe: probe, clock: clock, panes: panes)
        await step.primary()
        await step.perform(.allowAudio)
        for second in 1...12 {
            await probeSecond(clock)
            #expect(await eventually { probe.runs.value >= second + 1 })
            #expect(step.state.audio != .granted)
            #expect(step.state.audioWords != "Allowed")
        }
        #expect(step.state.audio == .waiting(showsSettings: true))
        #expect(step.state.audioButtons == [.openAudioSettings])
        #expect(step.state.audioHint == "If you chose Don't Allow, turn on Halo in System Settings.")
        await step.perform(.openAudioSettings)
        #expect(panes.opened == [.systemAudio])
        #expect(rig.systems.isEmpty)
        step.closed()
        await stop(rig)
    }

    /// Spec "Skip Meeting audio": the meeting records the Me track and its page says so with Turn On.
    @Test func skipMeetingAudioRecordsYourSideOnly() async throws {
        let rig = try await MeetingRig(consentShown: false, probe: nil)
        defer { rig.remove() }
        rig.coordinator.callActivityChanged(MeetingRig.zoom())
        await rig.coordinator.perform(.record)
        let step = model(rig, mode: .firstUse, probe: SwitchProbe(), clock: TestClock())
        await step.primary()
        let id = try #require(rig.coordinator.currentMeetingID)
        await step.perform(.skipAudio)
        #expect(step.state.audio == .skipped)
        #expect(step.state.audioWords == "Your side only")
        await rig.tick(2)
        await stop(rig)
        #expect(rig.systems.isEmpty)
        #expect(try await rig.meeting(id)?.othersCaptured == OthersCaptured.no)

        let opened = MeetingBox(0)
        let page = MeetingPageModel(
            id: id,
            context: MeetingPageContext(
                store: rig.temporary.store, coordinator: rig.coordinator, languageSupport: { _ in .live },
                echoModel: { .notDownloaded }, downloadEchoModel: {},
                openMeetingAudio: { opened.set(opened.value + 1) }, onChanged: {}))
        await page.refresh()
        let note = try #require(page.state?.notes.first)
        #expect(note.text == "Only your side was recorded. Turn on Meeting audio.")
        #expect(note.action == .turnOnMeetingAudio)
        await page.perform(.turnOnMeetingAudio)
        #expect(opened.value == 1)
    }

    /// Spec "Set up ahead of time".
    @Test func setUpFromSettingsShowsDoneAndStartsNothing() async throws {
        let rig = try await MeetingRig(consentShown: false, probe: nil)
        defer { rig.remove() }
        let step = model(rig, mode: .setUp, probe: SwitchProbe(), clock: TestClock())
        #expect(step.state.primaryTitle == "Done")
        #expect(step.state.showsRows)
        #expect(step.state.headline == "Set up meetings")
        await step.primary()
        #expect(step.finished)
        #expect(rig.settings.firstUseDone)
        #expect(rig.coordinator.currentMeetingID == nil)
        #expect(rig.firstUses == 0)
        #expect(rig.mics.isEmpty)
    }

    @Test(arguments: [true, false], [true, false])
    func calendarRecoveryOnlyRequestsAnUpgradeFromWriteOnly(writeOnly: Bool, grantsUpgrade: Bool) async throws {
        let calendar = CalendarLinkTests.FakeCalendar(access: false)
        calendar.hasWriteOnlyAccess = writeOnly
        let rig = try await MeetingRig(consentShown: false, probe: nil, calendar: calendar)
        defer { rig.remove() }
        let panes = Panes()
        let step = model(rig, mode: .setUp, probe: SwitchProbe(), clock: TestClock(), panes: panes)
        #expect(calendar.requests == 0)
        await step.perform(.allowCalendar)
        #expect(calendar.requests == 1)
        #expect(step.state.calendarButtons == [.openCalendarSettings])
        #expect(panes.opened.isEmpty)

        calendar.grantsFullAccess = grantsUpgrade
        await step.perform(.openCalendarSettings)

        let granted = writeOnly && grantsUpgrade
        #expect(calendar.requests == (writeOnly ? 2 : 1))
        #expect(step.state.calendar == (granted ? .granted : .notGranted))
        #expect(panes.opened == (granted ? [] : [.calendars]))
    }

    /// Calendar allowed while the first meeting records: the event names it and its end drives auto-stop.
    @Test func calendarGrantNamesTheMeetingAlreadyRecording() async throws {
        let calendar = CalendarLinkTests.FakeCalendar(access: false)
        let rig = try await MeetingRig(consentShown: false, probe: nil, calendar: calendar)
        defer { rig.remove() }
        await rig.coordinator.start(source: .manual)
        let step = model(rig, mode: .firstUse, probe: SwitchProbe(), clock: TestClock())
        #expect(step.state.calendarButtons == [.allowCalendar, .skipCalendar])
        await step.primary()
        let id = try #require(rig.coordinator.currentMeetingID)
        #expect(try await rig.meeting(id)?.title == nil)
        let now = rig.date.value
        calendar.hasFullAccess = true
        calendar.events = [
            CalendarEvent(
                title: "Weekly sync", seriesKey: "series", occurrenceDate: now.addingTimeInterval(-60),
                start: now.addingTimeInterval(-60), end: now.addingTimeInterval(1_800), isAllDay: false,
                url: URL(string: "https://meet.google.com/abc"), location: nil, notes: nil)
        ]
        await step.perform(.allowCalendar)
        #expect(step.state.calendar == .granted)
        #expect(await rig.until { (try? await rig.meeting(id))?.title == "Weekly sync" })
        await stop(rig)
    }
}
