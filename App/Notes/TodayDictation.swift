import Foundation
import HaloCore
import HaloPlatform
import HaloUI
import Observation

/// A dictation with no text field also goes into today's note (add-notes-editor D17). The bar and the island ask
/// `destinations()` when they show the notice, before the append runs; when the append then fails, the answer drops
/// Today and the surfaces show the variant without it in place. The append runs after the outcome is published, on
/// the controller's `settled` signal, never on the insertion path. The text is copied either way, as before.
@MainActor @Observable final class TodayDictation {
    @ObservationIgnored private let settings: NotesSettings
    /// The open library's notes, or nil while it is closed or locked.
    @ObservationIgnored private let coordinator: @MainActor () -> NotesCoordinator?
    /// Whether dictation history keeps the dictation now (add-dictation-history D13).
    @ObservationIgnored private let keepsDictations: @MainActor () -> Bool
    /// The surfaces showing a notice redraw it after a failed append (the island; the bar observes).
    @ObservationIgnored var destinationsChanged: @MainActor () -> Void = {}

    /// The latest append failed: the current notice no longer names Today. Cleared when a dictation starts.
    private(set) var appendFailed = false
    /// The note the latest no-field dictation was added to, which the notice's Open Today shows (`noteToOpen`).
    /// Cleared when a dictation starts, so a notice never opens an earlier dictation's note.
    private(set) var todayNoteID: String?

    init(
        settings: NotesSettings, coordinator: @escaping @MainActor () -> NotesCoordinator?,
        keepsDictations: @escaping @MainActor () -> Bool
    ) {
        self.settings = settings
        self.coordinator = coordinator
        self.keepsDictations = keepsDictations
    }

    /// Where a dictation with no text field goes now: Dictations when history keeps it, Today when "Also add to
    /// Today" is on and the library is open, unless the append already failed.
    func destinations() -> NoFieldDestinations {
        var destinations: NoFieldDestinations = keepsDictations() ? .dictations : []
        if settings.dictationToToday, coordinator()?.canWriteNotes() == true, !appendFailed {
            destinations.insert(.today)
        }
        return destinations
    }

    /// Follows the controller's signals: a dictation that starts clears the last failure; one that settles with no
    /// text field and words adds them to Today. `text` reads the session's last transcript.
    func follow(_ signals: AsyncStream<DictationSignal>, text: @escaping @MainActor (UUID) -> String?) async {
        for await signal in signals {
            switch signal {
            case .keyDown:
                dictationStarted()
            case .settled(let id, let outcome, _, _, _):
                await settled(outcome, text: text(id), at: Date())
            }
        }
    }

    func dictationStarted() {
        appendFailed = false
        todayNoteID = nil
    }

    /// The note a no-field notice's Open Today shows: the daily note the words went to while it is still in the
    /// library (a dictation at 23:59 opened after midnight shows that day's note), else today's note at the time of
    /// the click, created when missing. Nil while the library is closed or locked.
    func noteToOpen() async throws -> String? {
        guard let coordinator = coordinator() else { return nil }
        if let id = todayNoteID, let record = try await coordinator.store.noteRecord(id: id), !record.isTrashed {
            return id
        }
        return try await coordinator.openToday()
    }

    /// Appends `text` to today's note when the session ended with no text field and the setting is on.
    func settled(_ outcome: DictationOutcome, text: String?, at time: Date) async {
        guard case .failed(.copiedInstead(.noTextField, _)) = outcome, let text,
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, settings.dictationToToday
        else { return }
        guard let coordinator = coordinator() else {
            HaloLog.notes.notice("today append failed reason=locked")
            return
        }
        guard coordinator.canWriteNotes() else {
            appendFailed = true
            destinationsChanged()
            return
        }
        do {
            todayNoteID = try await coordinator.appendToToday(text: text, at: time)
            HaloLog.notes.notice("today append ok")
        } catch {
            appendFailed = true
            destinationsChanged()
            HaloLog.notes.notice("today append failed reason=\(DictationHistory.reason(error), privacy: .public)")
        }
    }
}
