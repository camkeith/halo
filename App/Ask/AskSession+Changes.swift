import Foundation
import HaloCore
import HaloData
import HaloUI

/// The change cards under an answer (add-agent-tools D14): Open, Undo, Undo All, and one VoiceOver line per change.
extension AskSession {
    /// What the owner pressed on one answer's cards, until the store shows the result.
    struct ChangeChoice: Equatable {
        var busy: Set<String> = []
        var problems: [String: String] = [:]
        /// "Undid 3 of 4." after an Undo All that could not undo every change.
        var note: String?
    }

    static let undoProblem = "Couldn't undo. Try again."
    /// The store left the change in place because the owner rewrote Halo's lines (add-agent-tools D7).
    static let undoRewritten = "You changed these lines, so Halo left them. Edit the note to remove them."

    /// The cards of one answer, from the chat's details.
    func changeCards(for version: AskVersion) -> (cards: [AskChangeCard], note: String?) {
        guard let records = transcript?.replies[version.id]?.changes, !records.isEmpty else { return ([], nil) }
        let choice = changeChoices[version.id] ?? .init()
        let cards = records.map { record in
            AskViewInputs.changeCard(
                record, canOpen: openNote != nil, isBusy: choice.busy.contains(record.id),
                problem: choice.problems[record.id])
        }
        return (cards, choice.note)
    }

    func performChange(_ action: AskChangeAction, for version: AskVersion) async {
        guard let records = transcript?.replies[version.id]?.changes else { return }
        switch action {
        case .card(let id, .open):
            guard let record = records.first(where: { $0.id == id }), let note = record.step.itemID else { return }
            openNote?(note)
        case .card(let id, .undo):
            guard let record = records.first(where: { $0.id == id }) else { return }
            changeChoices[version.id, default: .init()].note = nil
            _ = await undo(record, in: version)
        case .card(_, .doIt), .card(_, .notNow):
            // Waiting cards come with the tools that ask first (slice 2).
            break
        case .undoAll:
            let undoable = records.filter { $0.step.undoState == .available }.reversed()
            guard !undoable.isEmpty else { return }
            var undone = 0
            for record in undoable {
                if await undo(record, in: version) { undone += 1 }
            }
            changeChoices[version.id, default: .init()].note =
                undone == undoable.count ? nil : "Undid \(undone) of \(undoable.count)."
            announceCopy(undone == undoable.count ? "Undone." : "Undid \(undone) of \(undoable.count).")
        }
    }

    /// What Retry does with the changes of the answer it replaces (D14).
    enum RetryChoice: Sendable {
        case undoAndRetry, keepAndRetry, cancel
    }

    /// The question before Retry: "This answer made 2 changes." `count` is at least 1.
    static func retryQuestion(_ count: Int) -> String {
        count == 1 ? "This answer made 1 change." : "This answer made \(count) changes."
    }

    /// Before Retry or an edit replaces an answer whose changes stand, asks what to do with them. False when the owner
    /// cancelled, or when a change could not be undone (its card says why). Without a host to ask, it keeps them.
    func settleChanges(before versionID: String) async -> Bool {
        let standing =
            transcript?.replies[versionID]?.changes.filter {
                $0.step.state == .applied && $0.step.undoState == .available
            } ?? []
        guard !standing.isEmpty, let confirmRetry else { return true }
        switch await confirmRetry(standing.count) {
        case .cancel: return false
        case .keepAndRetry: return true
        case .undoAndRetry:
            guard let version = transcript?.thread.version(id: versionID) else { return false }
            await performChange(.undoAll, for: version)
            return changeChoices[versionID]?.note == nil
                && changeChoices[versionID]?.problems.isEmpty != false
        }
    }

    func retryAsking(_ versionID: String) async {
        guard await settleChanges(before: versionID) else { return }
        await retry(versionID)
    }

    /// Undoes one step through the notes, so open editors are saved first and reload after. True when it was undone.
    private func undo(_ record: AskChangeRecord, in version: AskVersion) async -> Bool {
        guard let undoStep else { return false }
        changeChoices[version.id, default: .init()].busy.insert(record.id)
        defer { changeChoices[version.id]?.busy.remove(record.id) }
        do {
            let results = try await undoStep(record.id, record.step.itemID.map { [$0] } ?? [])
            if !results.isEmpty, results.allSatisfy({ $0.state == .available }) {
                changeChoices[version.id, default: .init()].problems[record.id] = Self.undoRewritten
                return false
            }
            guard results.contains(where: { $0.state == .undone }) else { throw StoreError.conflict }
            changeChoices[version.id]?.problems[record.id] = nil
            return true
        } catch {
            changeChoices[version.id, default: .init()].problems[record.id] = Self.undoProblem
            return false
        }
    }

    /// VoiceOver hears each finished change once ("Created note Harbor plan"), not again when the chat reloads.
    func announceNewChanges() {
        guard let transcript else { return }
        for version in transcript.thread.selectedPath() {
            for record in transcript.replies[version.id]?.changes ?? []
            where record.step.state == .applied && !announcedChanges.contains(record.id) {
                announcedChanges.insert(record.id)
                // A chat opened later shows its old cards without speaking them.
                guard record.step.createdAt > openedAt else { continue }
                announceCopy(AskViewInputs.changeAnnouncement(record))
            }
        }
    }
}

extension AskViewInputs {
    static func changeCard(_ record: AskChangeRecord, canOpen: Bool, isBusy: Bool, problem: String?)
        -> AskChangeCard
    {
        let step = record.step
        let kind: AskChangeCard.Kind = step.tool == AgentToolName.createNote.rawValue ? .createdNote : .addedToNote
        let title = record.title.map { $0.isEmpty ? "Note" : $0 }
        let sentence: String =
            switch kind {
            // A running step names its note only once it ends (`endStep` fills the item).
            case .createdNote where step.state == .running && title == nil: "Creating a note"
            case .addedToNote where step.state == .running && title == nil: "Adding to a note"
            case .createdNote:
                title.map { "Created \($0)" + (record.folder.map { " in \($0)" } ?? "") }
                    ?? "Created a note that was deleted"
            case .addedToNote: title.map { "Added to \($0)" } ?? "Added to a note that was deleted"
            }
        let state: AskChangeCard.State =
            switch step.state {
            case .running: .working
            case .proposed: .waiting
            case .declined: .declined
            case .failed: .failed
            case .applied, .read:
                step.undoState == .undone ? (record.editedSince ? .undoneKeptEdits : .undone) : .done
            }
        return AskChangeCard(
            id: step.id, kind: kind, sentence: sentence, difference: difference(record), state: state,
            canOpen: canOpen && record.title != nil && !record.isTrashed, canUndo: step.undoState == .available,
            isBusy: isBusy, problem: problem, forgotten: record.forgotten)
    }

    /// The lines that the step changed. A created note's text is all added.
    static func difference(_ record: AskChangeRecord) -> [DiffLine] {
        guard let before = record.before, let after = record.after else { return [] }
        if before.isEmpty { return after.components(separatedBy: "\n").map { DiffLine(.added, $0) } }
        return LineDiff.lines(before: before, after: after).map { line in
            switch line {
            case .unchanged(let text): DiffLine(.unchanged, text)
            case .added(let text): DiffLine(.added, text)
            case .removed(let text): DiffLine(.removed, text)
            }
        }
    }

    static func changeAnnouncement(_ record: AskChangeRecord) -> String {
        let title = record.title.map { $0.isEmpty ? "Note" : $0 } ?? "a note"
        return record.step.tool == AgentToolName.createNote.rawValue ? "Created note \(title)" : "Added to \(title)"
    }
}
