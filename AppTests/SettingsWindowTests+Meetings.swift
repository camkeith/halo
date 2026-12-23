import AppKit
import Carbon.HIToolbox
import Foundation
import HaloCore
import HaloData
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// Settings › Meetings, Privacy's meeting rows and About's meeting credits (add-meeting-capture D17).
extension SettingsWindowTests {
    private func freshSettings() -> MeetingSettings {
        let name = "halo.meetings.settings.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return MeetingSettings(defaults: defaults)
    }

    /// Spec "Defaults".
    @Test func meetingsDefaults() async throws {
        let state = MeetingsPaneBuilder.state(
            settings: freshSettings(), calendar: .notDetermined, models: MeetingModelRows.make(coordinator: nil))
        #expect(state.askWhenCallStarts)
        #expect(state.autoStopSilence)
        #expect(state.consentReminder)
        #expect(state.separateSpeakers)
        #expect(!state.showsLiveCaptions, "live captions are opt-in")
        #expect(state.meetingAudio == .init(words: "Not set up", status: .info, action: .turnOn))
        #expect(state.calendar == .init(words: "Not set up", status: .info, action: .allow))
        #expect(
            DictationShortcuts.recordMeetingDefault
                == SessionHotkey(keyCode: UInt32(kVK_ANSI_R), carbonModifiers: UInt32(optionKey | cmdKey)))
        #expect(SettingsInputs.shortcutText(.recordMeeting, lookup: SettingsFixtures.defaultShortcuts) == "⌥⌘R")
        #expect(SettingsInputs.shortcutText(.markMoment, lookup: SettingsFixtures.defaultShortcuts) == "⌥⌘B")

        let window = SettingsFixtures.meetingsWindow(installed: false)
        defer { window.close() }
        let tabs = try #require(window.contentViewController as? NSTabViewController)
        #expect(tabs.tabViewItems[tabs.selectedTabViewItemIndex].label == "Meetings")
    }

    /// The switch for summaries says what they need (add-meeting-notes D35).
    @Test func theSummarySwitchSaysWhatItNeeds() {
        func note(_ model: MeetingSummaryModel, _ choices: [ModelSpec]?) -> String? {
            MeetingSummaryMapping.settingsNote(model: model, choices: choices)
        }
        let both = [ModelRegistry.qwen35_9B, ModelRegistry.qwen4_35BA3B]
        #expect(note(.ready(both[0]), both) == nil && note(.preparing, both) == nil)
        for model in [MeetingSummaryModel.missing, .unsuitable(ModelRegistry.qwen35_4B)] {
            #expect(note(model, both) == "Needs Qwen3.5-9B or Qwen4-35B-A3B (4-bit) as the main model in Models.")
            #expect(note(model, []) == "Needs a Mac with more memory.")
        }
        let state = MeetingsPaneBuilder.state(
            settings: freshSettings(), calendar: .notDetermined, models: [], summaryNote: note(.missing, []))
        #expect(state.summaryNote == "Needs a Mac with more memory." && state.summarizes)
    }

    /// Spec "Models missing".
    @Test func meetingModelsMissing() {
        let state = SettingsFixtures.meetingsState(installed: false)
        #expect(state.models.map(\.name) == ["Silero VAD", "LocalVQE", "Speaker separation"])
        #expect(
            state.models.map(\.role) == [
                "Finds speech for auto-stop", "Removes echo on speakers", "Tells speakers apart",
            ])
        #expect(
            state.models.map(\.waitsFor) == [
                "Stop after silence waits for it.", "Echo removal waits for it.", "Speaker names wait for it.",
            ])
        #expect(state.models.map(\.size) == ["1 MB", "20 MB", "22 MB"])
        #expect(state.models.allSatisfy { $0.phase == .missing })
        #expect(MeetingModelRow.download == "Download")
        #expect(MeetingModelRow.source == "Downloads from huggingface.co")
        #expect(state.silenceFootnoteLine == "Needs the voice detector (1 MB). Download")
        #expect(state.speakersFootnoteLine == "Needs the speaker model (22 MB). Download")
    }

    /// Spec "Models installed".
    @Test func meetingModelsInstalled() {
        let state = SettingsFixtures.meetingsState(installed: true)
        #expect(state.models.allSatisfy { $0.isReady })
        for (row, spec) in zip(state.models, ModelRegistry.meetings) {
            #expect(row.phase == .ready(hallmark: LedgerRow.hallmark(for: spec)))
        }
        #expect(state.silenceFootnote == nil)
        #expect(state.speakersFootnote == nil)
    }

    /// Spec "Shorten retention": the question names how many meetings lose audio; Delete Now runs the sweep.
    @Test func shortenMeetingAudioAsksFirstThenSweeps() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let old = Date().addingTimeInterval(-10 * 86_400)
        let id = try await store.createMeeting(
            createdAt: old, title: "Old call", sourceApp: nil, inPerson: false, language: "en",
            calendarSeriesKey: nil, occurrenceDate: nil)
        try await store.beginMeetingJournal(id: id, track: .me, startOffsetMs: 0, createdAt: old, audioExpiresAt: nil)
        try await store.appendMeetingAudio(id: id, track: .me, samples: [Float](repeating: 0.1, count: 16_000))
        try await store.finishMeetingJournal(id: id, track: .me)
        try await store.setMeetingState(id: id, .done, endedAt: old, durationMs: 1_000, autoStopReason: nil)
        #expect(try await store.meeting(id: id)?.hasAudio == true)

        let settings = freshSettings()
        let model = MeetingRetentionModel(settings: settings)
        model.store = store
        await model.set(.sevenDays)
        #expect(model.state.confirmation == "Delete your audio of 1 meeting older than 7 days now? Transcripts stay.")
        #expect(model.state.keepAudio == "sevenDays")
        #expect(settings.audioRetention == .thirtyDays)
        #expect(try await store.meeting(id: id)?.hasAudio == true)

        model.cancel()
        #expect(model.state.confirmation == nil)
        #expect(model.state.keepAudio == "thirtyDays")

        await model.set(.sevenDays)
        await model.confirm()
        #expect(settings.audioRetention == .sevenDays)
        #expect(try await store.meeting(id: id)?.hasAudio == false)
        #expect(try await store.meeting(id: id)?.title == "Old call")

        // Lengthening never asks.
        await model.set(.forever)
        #expect(model.state.confirmation == nil)
        #expect(settings.audioRetention == .forever)
        #expect(
            PrivacySettingsViewState.untilTranscribedNote
                == "Deletes a meeting's audio once its final transcript is written, so it can't be replayed or transcribed again."
        )
    }

    /// Owner decision 2026-12-07: my side keeps 30 days and the call 7 days, as separate windows; shortening the
    /// call's window asks about and erases only the Others track.
    @Test func callAudioHasItsOwnWindow() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let now = Date()
        let id = try await store.createMeeting(
            createdAt: now, title: "Call", sourceApp: "Zoom", inPerson: false, language: "en",
            calendarSeriesKey: nil, occurrenceDate: nil)
        for track in MeetingTrack.allCases {
            try await store.beginMeetingJournal(
                id: id, track: track, startOffsetMs: 0, createdAt: now, audioExpiresAt: nil)
            try await store.appendMeetingAudio(id: id, track: track, samples: [Float](repeating: 0.1, count: 16_000))
            try await store.finishMeetingJournal(id: id, track: track)
        }
        try await store.setMeetingState(id: id, .done, endedAt: now, durationMs: 1_000, autoStopReason: nil)

        let settings = freshSettings()
        let model = MeetingRetentionModel(settings: settings)
        model.store = store
        #expect(model.state.keepAudio == "thirtyDays")
        #expect(model.state.keepOthersAudio == "sevenDays")
        #expect(PrivacySettingsViewState.Meetings.defaults == model.state)
        await model.set(.untilTranscribed, track: .others)
        #expect(model.state.confirmation == "Delete the call audio of 1 transcribed meeting now? Transcripts stay.")
        #expect(model.state.keepOthersAudio == "untilTranscribed")
        #expect(model.state.keepAudio == "thirtyDays")
        await model.confirm()
        #expect(settings.othersAudioRetention == .untilTranscribed)
        #expect(settings.audioRetention == .thirtyDays)
        let record = try #require(try await store.meeting(id: id))
        #expect(record.recordings.map(\.track) == [.me])
    }

    @Test func deleteAllMeetingAudioKeepsTheTranscript() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let id = try await store.createMeeting(
            createdAt: Date(), title: "Call", sourceApp: nil, inPerson: false, language: "en",
            calendarSeriesKey: nil, occurrenceDate: nil)
        try await store.beginMeetingJournal(
            id: id, track: .me, startOffsetMs: 0, createdAt: Date(), audioExpiresAt: nil)
        try await store.appendMeetingAudio(id: id, track: .me, samples: [Float](repeating: 0.1, count: 16_000))
        try await store.finishMeetingJournal(id: id, track: .me)
        try await store.setMeetingState(id: id, .done, endedAt: Date(), durationMs: 1_000, autoStopReason: nil)
        let model = MeetingRetentionModel(settings: freshSettings())
        #expect(!model.state.canDeleteAll)
        model.store = store
        #expect(model.state.canDeleteAll)
        await model.deleteAll()
        #expect(!model.state.deleteAllFailed)
        #expect(try await store.meeting(id: id)?.hasAudio == false)
        #expect(try await store.meeting(id: id)?.title == "Call")
    }

    @Test func aboutCreditsTheMeetingModels() {
        let about = AboutPaneBuilder.state(version: "1.0", build: "1")
        let silero = about.models.first { $0.id == ModelRegistry.sileroVad.id }
        let vqe = about.models.first { $0.id == ModelRegistry.localVqe.id }
        #expect(silero?.name == "Silero VAD")
        // The attribution already names MIT, so the credit states it once (QA DIAG-15).
        #expect(silero?.detail == ModelRegistry.sileroVad.attribution)
        #expect(silero?.detail.contains("MIT License") == true)
        #expect(silero?.detail.contains("Silero Team") == true)
        #expect(vqe?.name == "LocalVQE")
        #expect(vqe?.detail.hasPrefix("Apache-2.0.") == true)
        #expect(vqe?.detail.contains("LocalAI") == true)
    }
}
