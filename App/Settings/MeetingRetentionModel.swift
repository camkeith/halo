import Foundation
import HaloCore
import HaloData
import HaloPlatform
import HaloUI
import Observation

/// The store calls Keep meeting audio and Delete All Meeting Audio make. `LocalStore` conforms; tests open a
/// temporary one.
protocol MeetingRetentionStore: Sendable {
    func meetingAudioCount(createdBefore date: Date?) async throws -> Int
    func applyMeetingRetention(audioSeconds: TimeInterval?, untilTranscribed: Bool, at instant: Date) async throws
    func deleteAllMeetingAudio() async throws
}

extension LocalStore: MeetingRetentionStore {}

/// Settings › Privacy "Meetings" (add-meeting-capture D6, D17): Keep meeting audio and Delete All Meeting Audio. A
/// shorter window that would erase existing audio is held and asked first ("Delete the audio of 3 meetings older
/// than 7 days now? Transcripts stay."); Delete Now writes it and runs the sweep. Every written window is applied to
/// the stored recordings at once, and once when the library opens.
@MainActor @Observable final class MeetingRetentionModel {
    private struct Pending: Equatable {
        var choice: MeetingAudioRetention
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
            keepAudio: (pending?.choice ?? settings.audioRetention).rawValue, confirmation: pending?.question,
            canDeleteAll: store != nil, deleteAllFailed: deleteAllFailed)
    }

    /// Writes the window, or holds it and asks first when a shorter one would erase audio now.
    func set(_ choice: MeetingAudioRetention) async {
        guard pending == nil, choice != settings.audioRetention else { return }
        let new = choice.seconds ?? .infinity
        guard new < settings.audioRetention.seconds ?? .infinity, let store else { return await write(choice) }
        let held = Pending(choice: choice)
        pending = held
        let before = choice == .untilTranscribed ? nil : now().addingTimeInterval(-new)
        let count = (try? await store.meetingAudioCount(createdBefore: before)) ?? 0
        guard pending == held else { return }
        guard count > 0 else {
            pending = nil
            return await write(choice)
        }
        pending?.question =
            choice == .untilTranscribed
            ? PrivacySettingsViewState.shortenMeetingAudioUntilTranscribed(count: count)
            : PrivacySettingsViewState.shortenMeetingAudio(count: count, window: choice.title)
    }

    /// Delete Now: writes the held window and runs the sweep.
    func confirm() async {
        guard let held = pending, held.question != nil else { return }
        pending = nil
        await write(held.choice)
    }

    /// Cancel: the previous window shows again and nothing is erased.
    func cancel() {
        guard pending?.question != nil else { return }
        pending = nil
    }

    /// Recomputes every meeting recording's window from the setting and sweeps what has expired.
    func apply() async {
        guard let store else { return }
        let retention = settings.audioRetention
        do {
            try await store.applyMeetingRetention(
                audioSeconds: retention.seconds, untilTranscribed: retention == .untilTranscribed, at: now())
        } catch {
            HaloLog.store.notice("meeting journal failed reason=retention")
        }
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

    private func write(_ choice: MeetingAudioRetention) async {
        settings.audioRetention = choice
        await apply()
    }
}
