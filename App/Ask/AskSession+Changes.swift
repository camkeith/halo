import Foundation
import HaloCore
import HaloData
import HaloUI

/// The change cards under an answer (add-agent-tools D6, D14): Do It and Not Now on one that waits, Open, Undo, Undo All,
/// and one VoiceOver line per change.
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
        let records = changeRecords(for: version.id)
        guard !records.isEmpty else { return ([], nil) }
        let choice = changeChoices[version.id] ?? .init()
        let canDo = changesLibrary()
        let cards = records.map { record in
            AskViewInputs.changeCard(
                record, canOpen: openItem != nil, canDo: canDo, isBusy: choice.busy.contains(record.id),
                problem: choice.problems[record.id])
        }
        return (cards, choice.note)
    }

    /// An offer to remember is a memory card, not a change (add-agent-tools D10).
    private func changeRecords(for versionID: String) -> [AskChangeRecord] {
        (transcript?.replies[versionID]?.changes ?? []).filter {
            $0.step.tool != AgentToolName.offerToRemember.rawValue
        }
    }

    func performChange(_ action: AskChangeAction, for version: AskVersion) async {
        let records = changeRecords(for: version.id)
        switch action {
        case .card(let id, .open):
            guard let item = records.first(where: { $0.id == id }).flatMap(AskViewInputs.openedItem) else { return }
            openItem?(item)
        case .card(let id, .undo):
            guard let record = records.first(where: { $0.id == id }) else { return }
            changeChoices[version.id, default: .init()].note = nil
            _ = await undo(record, in: version)
        case .card(let id, .doIt):
            guard records.first(where: { $0.id == id })?.step.state == .proposed else { return }
            await answerCard(id, in: version) { [doIt] in await doIt?(id) ?? .notDone(AgentWriter.doItProblem) }
        case .card(let id, .notNow):
            guard records.first(where: { $0.id == id })?.step.state == .proposed else { return }
            await answerCard(id, in: version) { [store] in
                do {
                    try await store.closeCard(id: id, as: .declined)
                    return nil
                } catch StoreError.conflict {
                    return .gone
                } catch {
                    return .notDone(Self.notNowProblem)
                }
            }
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

    static let notNowProblem = "Couldn't close this. Try again."

    /// Answers a waiting card once: a second press while the first runs does nothing. `answer` is nil for Not Now.
    private func answerCard(
        _ id: String, in version: AskVersion, _ answer: () async -> AgentWriter.Answer?
    ) async {
        guard changeChoices[version.id]?.busy.contains(id) != true else { return }
        changeChoices[version.id, default: .init()].busy.insert(id)
        changeChoices[version.id]?.problems[id] = nil
        defer { changeChoices[version.id]?.busy.remove(id) }
        switch await answer() {
        case .done?:
            announcedChanges.insert(Self.announcement(of: id, .applied))
            announceCopy("Done.")
        case .changedSince?: announceCopy(AskChangeCard.changedSinceText)
        case .notDone(let problem)?:
            changeChoices[version.id]?.problems[id] = problem
            announceCopy(problem)
        case nil: announceCopy("Not done.")
        case .gone?: break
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
            let results = try await undoStep(record.id)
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

    /// One announcement for a card that waits and one for its change.
    private static func announcement(of id: String, _ state: AskStepState) -> String { "\(id) \(state.rawValue)" }

    /// VoiceOver hears each finished change and each waiting card once ("Created note Harbor plan"), not again when the
    /// chat reloads.
    func announceNewChanges() {
        guard let transcript else { return }
        for version in transcript.thread.selectedPath() {
            for record in changeRecords(for: version.id)
            where [.applied, .proposed].contains(record.step.state)
                && announcedChanges.insert(Self.announcement(of: record.id, record.step.state)).inserted
            {
                // A chat opened later shows its old cards without speaking them.
                guard record.step.createdAt > openedAt else { continue }
                announceCopy(AskViewInputs.changeAnnouncement(record))
            }
        }
    }
}

extension AskViewInputs {
    static func changeCard(
        _ record: AskChangeRecord, canOpen: Bool, canDo: Bool = true, isBusy: Bool, problem: String?
    ) -> AskChangeCard {
        let step = record.step
        let sentence = AskChangeSentence(record)
        let state: AskChangeCard.State =
            switch step.state {
            case .running: .working
            case .proposed: .waiting
            case .declined: .declined
            // A step fails only when Do It found its item changed (`LocalStore.closeCard`).
            case .failed: .changedSince
            case .applied, .read:
                step.undoState == .undone ? (record.editedSince ? .undoneKeptEdits : .undone) : .done
            }
        return AskChangeCard(
            id: step.id, kind: sentence.kind, sentence: sentence.text, names: sentence.names, count: step.itemCount,
            difference: difference(record), state: state, canOpen: canOpen && openedItem(record) != nil,
            canUndo: step.undoState == .available, canDo: canDo, isBusy: isBusy, problem: problem,
            forgotten: record.forgotten)
    }

    /// What Open shows: the one item of the change while it exists outside Trash. A person whose card was undone is
    /// hidden, so only a standing change opens one.
    static func openedItem(_ record: AskChangeRecord) -> AgentItem? {
        let step = record.step
        guard step.itemCount <= 1, record.title != nil, !record.isTrashed, let kind = step.itemKind,
            let id = step.itemID
        else { return nil }
        switch kind {
        case "note", "meeting": return AgentItem(kind: kind, id: id)
        case "graph_identity" where step.undoState == .available: return AgentItem(kind: "person", id: "entity:" + id)
        default: return nil
        }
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
        guard record.step.tool == AgentToolName.createNote.rawValue, record.step.state == .applied else {
            return AskChangeSentence(record).text
        }
        return "Created note \(record.title.map { $0.isEmpty ? "Note" : $0 } ?? "a note")"
    }
}
