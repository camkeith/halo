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

    /// Reset Settings: the fineness line, 30 days and Same as dictations. Only a shorter dictation window can delete
    /// anything (Same as dictations is the longest audio choice), so a reset from Forever with older dictations is held
    /// and asked like a picker change; from Don't keep or a shorter window it writes at once and turns history back on.
    /// Without an open library a reset from Forever keeps both windows, as a failed count does.
    func reset() async {
        settings.showFineness = true
        pending = nil
        needsLibrary = false
        let keep = DictationKeep.thirtyDays
        let audio = DictationAudioKeep.sameAsDictations
        guard let seconds = keep.seconds, seconds < settings.keep.seconds ?? .infinity else {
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
        let count = try? await store.dictationCount(createdBefore: now().addingTimeInterval(-seconds))
        guard let count = resolvedCount(count, for: held.id) else { return }
        guard count > 0 else {
            pending = nil
            settings.keep = keep
            settings.audio = audio
            return
        }
        pending?.question = PrivacySettingsViewState.shortenDictations(count: count, window: Self.words(keep))
    }

    /// A failed count ends only its own request. A successful zero count allows the caller to save the choice.
    private func resolvedCount(_ count: Int?, for id: UUID) -> Int? {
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
