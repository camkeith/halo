import Foundation
import HaloCore
import HaloData
import HaloPlatform
import HaloUI
import Observation

/// The store calls Keep meeting audio and Delete All Meeting Audio make. `LocalStore` conforms; tests open a
/// temporary one.
protocol MeetingRetentionStore: Sendable {
    func meetingAudioCount(track: MeetingTrack?, createdBefore date: Date?) async throws -> Int
    func applyMeetingRetention(
        track: MeetingTrack?, audioSeconds: TimeInterval?, untilTranscribed: Bool, at instant: Date) async throws
    func deleteAllMeetingAudio() async throws
}

extension LocalStore: MeetingRetentionStore {}

/// Settings › Privacy "Meetings" (add-meeting-capture D6, D17): Keep my meeting audio (the Me track, 30 days) and Keep
/// call audio (the Others track, 7 days; owner decision 2026-12-07), and Delete All Meeting Audio. A shorter window
/// that would erase existing audio is held and asked first ("Delete the call audio of 3 meetings older than 7 days
/// now? Transcripts stay."); Delete Now writes it and runs the sweep. Every written window is applied to the stored
/// recordings of its track at once, and once when the library opens.
@MainActor @Observable final class MeetingRetentionModel {
    private struct Pending: Equatable {
        var choice: MeetingAudioRetention
        var track: MeetingTrack
        /// Nil while the count is read.
        var question: String?
    }

    /// The open library, or nil before it opens.
    var store: (any MeetingRetentionStore)?
    private var pending: Pending?
    private var deleteAllFailed = false

    @ObservationIgnored private let settings: MeetingSettings
    @ObservationIgnored private let now: @MainActor () -> Date

    init(settings: MeetingSettings, now: @escaping @MainActor () -> Date = { Date() }) {
        self.settings = settings
        self.now = now
    }

    var state: PrivacySettingsViewState.Meetings {
        PrivacySettingsViewState.Meetings(
            keepAudio: shown(.me).rawValue, keepOthersAudio: shown(.others).rawValue, confirmation: pending?.question,
            canDeleteAll: store != nil, deleteAllFailed: deleteAllFailed)
    }

    /// The window a track's picker shows: the held choice while it is asked, else the setting.
    private func shown(_ track: MeetingTrack) -> MeetingAudioRetention {
        pending.flatMap { $0.track == track ? $0.choice : nil } ?? settings.audioRetention(for: track)
    }

    /// Writes the track's window, or holds it and asks first when a shorter one would erase audio now.
    func set(_ choice: MeetingAudioRetention, track: MeetingTrack = .me) async {
        let current = settings.audioRetention(for: track)
        guard pending == nil, choice != current else { return }
        let new = choice.seconds ?? .infinity
        guard new < current.seconds ?? .infinity, let store else { return await write(choice, track: track) }
        let held = Pending(choice: choice, track: track)
        pending = held
        let before = choice == .untilTranscribed ? nil : now().addingTimeInterval(-new)
        let count = (try? await store.meetingAudioCount(track: track, createdBefore: before)) ?? 0
        guard pending == held else { return }
        guard count > 0 else {
            pending = nil
            return await write(choice, track: track)
        }
        pending?.question =
            choice == .untilTranscribed
            ? PrivacySettingsViewState.shortenMeetingAudioUntilTranscribed(count: count, track: track.rawValue)
            : PrivacySettingsViewState.shortenMeetingAudio(count: count, window: choice.title, track: track.rawValue)
    }

    /// Delete Now: writes the held window and runs the sweep.
    func confirm() async {
        guard let held = pending, held.question != nil else { return }
        pending = nil
        await write(held.choice, track: held.track)
    }

    /// Cancel: the previous window shows again and nothing is erased.
    func cancel() {
        guard pending?.question != nil else { return }
        pending = nil
    }

    /// Recomputes every meeting recording's window from its track's setting and sweeps what has expired.
    func apply() async {
        for track in MeetingTrack.allCases { await apply(track) }
    }

    /// Delete All Meeting Audio, after the pane's confirmation.
    func deleteAll() async {
        guard let store else { return }
        do {
            try await store.deleteAllMeetingAudio()
            deleteAllFailed = false
        } catch {
            deleteAllFailed = true
        }
    }

    private func apply(_ track: MeetingTrack) async {
        guard let store else { return }
        let retention = settings.audioRetention(for: track)
        do {
            try await store.applyMeetingRetention(
                track: track, audioSeconds: retention.seconds, untilTranscribed: retention == .untilTranscribed,
                at: now())
        } catch {
            HaloLog.store.notice("meeting journal failed reason=retention")
        }
    }

    private func write(_ choice: MeetingAudioRetention, track: MeetingTrack) async {
        settings.setAudioRetention(choice, for: track)
        await apply(track)
    }
}
