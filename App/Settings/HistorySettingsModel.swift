import Foundation
import HaloData
import HaloPlatform
import HaloUI
import Observation

/// The counts the Privacy pane needs before a shorter window applies. `LocalStore` conforms; tests pass a fake.
nonisolated protocol HistorySettingsStore: AnyObject, Sendable {
    func dictationCount(createdBefore date: Date) async throws -> Int
    func dictationAudioCount(createdBefore date: Date) async throws -> Int
}

extension LocalStore: HistorySettingsStore {}

/// Settings › Privacy "Dictation history" and Settings › Advanced "Show how much Halo changed"
/// (add-dictation-history D5, D6). A change that would delete existing items is held, not written, until the user
/// answers "Delete N dictations older than 7 days now?": the retention scheduler applies a written window within
/// 500 ms, so the stored value changes only on Delete Now, and Cancel leaves the previous value in place.
@MainActor @Observable final class HistorySettingsModel {
    private struct Pending {
        let id = UUID()
        var keep: DictationKeep?
        var audio: DictationAudioKeep?
        /// Nil while the count is read.
        var question: String?
    }

    /// The open library, or nil before it opens or when it cannot. Without it Halo cannot count what a shorter window
    /// would delete, so a shorter choice is refused rather than applied unasked when the library opens.
    var store: (any HistorySettingsStore)? {
        didSet {
            if oldValue !== store {
                pending = nil
                needsLibrary = false
            }
        }
    }
    private var pending: Pending?
    /// True after a shorter choice was refused because the library is not open.
    private var needsLibrary = false
    private var deletion = DictationDeletion.finished
    /// The last Move to Trash from the pane, while its Undo is offered (add-trash-everywhere D8).
    private var moved: DictationTrashResult?

    @ObservationIgnored private let settings: DictationHistorySettings
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let deleteAllDictations: @MainActor () async -> DictationDeletion
    /// Move to Trash.
    @ObservationIgnored private let trashAllDictations: @MainActor () async -> DictationsTrashOutcome
    /// Undo of a Move to Trash: true when they came back.
    @ObservationIgnored private let undoTrash: @MainActor (String) async -> Bool

    init(
        settings: DictationHistorySettings, now: @escaping @MainActor () -> Date = { Date() },
        deleteAll: @escaping @MainActor () async -> DictationDeletion = { .finished },
        trashAll: @escaping @MainActor () async -> DictationsTrashOutcome = { .nothing },
        undoTrash: @escaping @MainActor (String) async -> Bool = { _ in true }
    ) {
        self.settings = settings
        self.now = now
        self.deleteAllDictations = deleteAll
        self.trashAllDictations = trashAll
        self.undoTrash = undoTrash
    }

    /// The section as the pane draws it: a held choice shows in its picker while its question is open.
    var state: PrivacySettingsViewState.History {
        let keep = pending?.keep ?? settings.keep
        let choices = keep.audioChoices
        let audio = pending?.audio ?? (choices.contains(settings.audio) ? settings.audio : .sameAsDictations)
        return PrivacySettingsViewState.History(
            keep: keep.rawValue, audio: audio.rawValue, audioChoices: choices.map(\.rawValue),
            confirmation: pending?.question, canDeleteAll: store != nil, deletion: deletion,
            needsLibrary: needsLibrary, movedToTrash: moved?.count)
    }

    var showFineness: Bool { settings.showFineness }

    func setShowFineness(_ on: Bool) {
        settings.showFineness = on
    }

    /// Writes the dictation window, or holds it and asks first when a shorter window would delete dictations.
    func setKeep(_ keep: DictationKeep) async {
        guard pending == nil, keep != settings.keep else { return }
        guard let seconds = keep.seconds, seconds < settings.keep.seconds ?? .infinity else {
            needsLibrary = false
            settings.keep = keep
            return
        }
        guard let store else {
            needsLibrary = true
            return
        }
        needsLibrary = false
        let held = Pending(keep: keep)
        pending = held
        let count = try? await store.dictationCount(createdBefore: now().addingTimeInterval(-seconds))
        guard let count = resolvedCount(count, for: held.id) else { return }
        guard count > 0 else {
            pending = nil
            settings.keep = keep
            return
        }
        pending?.question = PrivacySettingsViewState.shortenDictations(count: count, window: Self.words(keep))
    }

    /// Writes the audio window, or holds it and asks first when a shorter window would delete transcribed audio.
    func setAudio(_ audio: DictationAudioKeep) async {
        guard pending == nil, audio != settings.audio, settings.audioChoices.contains(audio) else { return }
        // Same as dictations only displays the clamped value when the saved window is not offered.
        if audio == .sameAsDictations && !settings.audioChoices.contains(settings.audio) { return }
        let seconds = audio.seconds.map { min($0, settings.keep.seconds ?? $0) } ?? settings.keep.seconds
        guard let seconds, seconds < settings.effectiveAudioSeconds ?? .infinity else {
            needsLibrary = false
            settings.audio = audio
            return
        }
        guard let store else {
            needsLibrary = true
            return
        }
        needsLibrary = false
        let held = Pending(audio: audio)
        pending = held
        let count = try? await store.dictationAudioCount(createdBefore: now().addingTimeInterval(-seconds))
        guard let count = resolvedCount(count, for: held.id) else { return }
        guard count > 0 else {
            pending = nil
            settings.audio = audio
            return
        }
        pending?.question =
            audio == .untilTranscribed
            ? PrivacySettingsViewState.shortenAudioUntilTranscribed(count: count)
            : PrivacySettingsViewState.shortenAudio(count: count, window: audio.title)
    }

    /// Reset Settings: the fineness line, 30 days and audio for 7 days. A reset from Forever can delete dictations older
    /// than 30 days, and a reset from a longer audio window (Same as dictations over 30 days or Forever, or 30 days)
    /// can delete the audio of dictations older than 7 days; either is held and asked like a picker change, naming both
    /// counts when both apply. From Don't keep or a shorter window it writes at once and turns history back on.
    /// Without an open library a reset that would delete keeps both windows, as a failed count does.
    func reset() async {
        settings.showFineness = true
        pending = nil
        needsLibrary = false
        let keep = DictationKeep.thirtyDays
        let audio = DictationAudioKeep.sevenDays
        let keepSeconds = keep.seconds ?? .infinity
        let audioSeconds = min(audio.seconds ?? keepSeconds, keepSeconds)
        let shortensKeep = keepSeconds < settings.keep.seconds ?? .infinity
        let shortensAudio = audioSeconds < settings.effectiveAudioSeconds ?? .infinity
        guard shortensKeep || shortensAudio else {
            settings.keep = keep
            settings.audio = audio
            return
        }
        guard let store else {
            needsLibrary = true
            return
        }
        let held = Pending(keep: keep, audio: audio)
        pending = held
        let counts = try? await Self.resetCounts(
            store: store, date: now(), keepSeconds: shortensKeep ? keepSeconds : nil,
            audioSeconds: shortensAudio ? audioSeconds : nil)
        guard let counts = resolvedCount(counts, for: held.id) else { return }
        let (dictations, audioOnly) = counts
        guard dictations > 0 || audioOnly > 0 else {
            pending = nil
            settings.keep = keep
            settings.audio = audio
            return
        }
        pending?.question =
            switch (dictations > 0, audioOnly > 0) {
            case (true, true):
                PrivacySettingsViewState.shortenDictationsAndAudio(
                    count: dictations, window: Self.words(keep), audioCount: audioOnly, audioWindow: audio.title)
            case (true, false):
                PrivacySettingsViewState.shortenDictations(count: dictations, window: Self.words(keep))
            default:
                PrivacySettingsViewState.shortenAudio(count: audioOnly, window: audio.title)
            }
    }

    /// What a reset would delete: dictations older than the shorter dictation window, and the audio of other dictations
    /// older than the shorter audio window. Audio of dictations the dictation window deletes anyway is counted with
    /// those dictations. A nil window does not shorten and counts nothing.
    private static func resetCounts(
        store: any HistorySettingsStore, date: Date, keepSeconds: TimeInterval?, audioSeconds: TimeInterval?
    ) async throws -> (dictations: Int, audioOnly: Int) {
        var dictations = 0
        if let keepSeconds {
            dictations = try await store.dictationCount(createdBefore: date.addingTimeInterval(-keepSeconds))
        }
        guard let audioSeconds else { return (dictations, 0) }
        let older = try await store.dictationAudioCount(createdBefore: date.addingTimeInterval(-audioSeconds))
        guard let keepSeconds, older > 0 else { return (dictations, older) }
        let deletedWithDictations = try await store.dictationAudioCount(
            createdBefore: date.addingTimeInterval(-keepSeconds))
        return (dictations, max(0, older - deletedWithDictations))
    }

    /// A failed count ends only its own request. A successful zero count allows the caller to save the choice.
    private func resolvedCount<Count>(_ count: Count?, for id: UUID) -> Count? {
        guard pending?.id == id else { return nil }
        if count == nil { pending = nil }
        return count
    }

    /// Delete Now: writes the held choice; the retention scheduler deletes what it no longer keeps.
    func confirm() {
        guard let held = pending, held.question != nil else { return }
        pending = nil
        if let keep = held.keep { settings.keep = keep }
        if let audio = held.audio { settings.audio = audio }
    }

    /// Cancel: drops the held choice, so the previous one shows again and nothing is deleted.
    func cancel() {
        guard pending?.question != nil else { return }
        pending = nil
    }

    /// Delete All Dictations, Move to Trash (the confirmation's default; add-trash-everywhere D8).
    func trashAll() async {
        guard store != nil else { return }
        switch await trashAllDictations() {
        case .moved(let result):
            deletion = .finished
            moved = result
        case .nothing:
            deletion = .finished
            moved = nil
        case .failed:
            deletion = .failed
            moved = nil
        }
    }

    /// The pane's Undo after Move to Trash: puts them back. When nothing came back the line and its Undo stay.
    func undoTrashAll() async {
        guard let pending = moved else { return }
        moved = nil
        if !(await undoTrash(pending.changeSetID)) { moved = pending }
    }

    /// Delete All Dictations, Erase Immediately, after the pane's confirmation.
    func deleteAll() async {
        guard store != nil else { return }
        moved = nil
        deletion = await deleteAllDictations()
    }

    /// Don't keep still keeps a dictation for the journal's 24 hours.
    private static func words(_ keep: DictationKeep) -> String {
        keep == .off ? DictationKeep.oneDay.title : keep.title
    }
}
