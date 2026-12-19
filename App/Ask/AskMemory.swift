import Foundation
import HaloCore
import HaloData
import HaloUI

/// Whether Ask remembers (add-agent-memory). Off: no request is read, no card appears, nothing is saved, and the prompt
/// is the one without memory. It turns on when the Memory section ships and the measurement passed (D9).
nonisolated enum MemoryOffer {
    static let isEnabled = false
}

/// A request to remember, as the runner answers it and the card under the reply shows it (D4). The library decides what
/// is saved; the stored reply only says what stays true.
nonisolated enum AskMemory {
    static func plan(for version: AskVersion) -> MemoryPlan? {
        MemoryPlan.read(AskInput(version.text, origins: version.origins))
    }

    /// The whole message is the request, so no search and no model answers it. One with files is also a question.
    static func wholeRequest(_ version: AskVersion) -> MemoryPlan? {
        guard version.attachments.isEmpty, let plan = plan(for: version), plan.isWholeMessage else { return nil }
        return plan
    }

    /// The reply to such a message. Only the exact form with a fact in the owner's own words saves here.
    static func reply(to plan: MemoryPlan, version: AskVersion, store: LocalStore) async throws -> String {
        switch plan {
        case .refuse: return refused
        case .card: return needsSave
        case .save(let range):
            do {
                let saved = try await store.saveMemory(
                    words(range, in: version), kind: .fact, from: .asked(versionID: version.id, range: range),
                    confirmed: false, at: .now)
                return switch saved {
                case .saved: savedLine(.fact)
                case .alreadySaved: alreadySaved
                }
            } catch let error as MemoryError {
                return reason(error)
            }
        }
    }

    static func words(_ range: Range<Int>, in version: AskVersion) -> String {
        (version.text as NSString).substring(with: NSRange(range))
    }

    // MARK: Words

    static let refused = "Not remembered. It is still in this chat."
    static let needsSave = "Halo keeps this only after you choose Save."
    static let alreadySaved = "Already in Memory."

    static func savedLine(_ kind: MemoryKind) -> String {
        kind == .fact ? "Saved to Memory as a fact." : "Saved to Memory as how Halo answers."
    }

    static func reason(_ error: any Error) -> String {
        switch error as? MemoryError {
        case .refused: "Not remembered. Halo does not keep this in Memory."
        case .tooManyMemories:
            "Not saved. Memory holds \(MemoryLimits.open.formatted()) sentences. Forget one to save another."
        case .tooManyPreferences: "Not saved. There is no more room for how Halo answers. Forget one to save another."
        case .notOwnWords: "Not saved. Only words you typed or dictated can change how Halo answers."
        case .stillSaving: "Not saved. Its dictation is still being saved. Try again in a moment."
        case .needsSave: needsSave
        case nil where (error as? StoreError) == .invalidText:
            "Not saved. A memory holds at most \(MemoryLimits.characters) characters."
        default: "Not saved. Try again."
        }
    }

    /// A message with a certain secret is not sent, so neither a chat nor the log on disk ever holds it.
    static func notSent(_ refusal: MemoryRefusal) -> String {
        "Not sent. This looks like a \(refusal == .cardNumber ? "card number" : "secret key"), "
            + "and Halo does not keep those in Memory."
    }

    static let deletesDictation = "Delete the whole dictation where you said it, with its audio? This cannot be undone."

    // MARK: The card

    /// What the owner did on a card that no library row holds. It goes with the window.
    struct Choice {
        var kind: MemoryKind?
        var isDismissed = false
        /// Delete was chosen once and asks.
        var isDeleting = false
        var isBusy = false
        var problem: String?
    }

    static func card(
        for version: AskVersion, plan: MemoryPlan, saved: AskSavedMemory?, isInDictations: Bool, choice: Choice,
        isLast: Bool, canOpen: Bool, canEdit: Bool = false
    ) -> AskMemoryCard? {
        switch plan {
        case .refuse(_, let isWholeMessage):
            if choice.isDeleting {
                return AskMemoryCard(
                    title: "Delete this message?",
                    note: "This erases it in every copy of this chat, with the answers after it"
                        + (isInDictations ? " and the whole dictation where you said it" : "")
                        + ". This cannot be undone.",
                    actions: [.delete, .cancel], isBusy: choice.isBusy)
            }
            // The reply to a whole request already says that it is still in this chat.
            let place =
                switch (isWholeMessage, isInDictations) {
                case (true, false): ""
                case (true, true): "It is also in Dictations."
                case (false, false): "It is still in this chat."
                case (false, true): "It is still in this chat and in Dictations."
                }
            return AskMemoryCard(
                title: isWholeMessage ? nil : "Not remembered", note: choice.problem ?? (place.isEmpty ? nil : place),
                actions: [.delete], isBusy: choice.isBusy)
        case .save where saved == nil:
            return AskMemoryCard(
                title: "Not in Memory", note: choice.problem, actions: isLast ? [.save] : [], isBusy: choice.isBusy)
        case .card(let card) where saved == nil:
            guard isLast, !choice.isDismissed else { return nil }
            let words = words(card.words, in: version)
            let isTooLong = words.unicodeScalars.count > MemoryLimits.characters
            return AskMemoryCard(
                title: "Not saved yet", words: words,
                kind: !card.isOwn ? nil : kind(of: card, choice) == .preference ? .howHaloAnswers : .fact,
                note: choice.problem
                    ?? (isTooLong
                        ? "A memory holds at most \(MemoryLimits.characters) characters."
                        : card.isOwn
                            ? nil
                            : "Save keeps it as a fact. Only words you typed or dictated can change how Halo answers."),
                actions: (isTooLong ? [] : [.save]) + (canEdit ? [.edit] : []) + [.notNow], isBusy: choice.isBusy)
        case .save, .card:
            guard let saved else { return nil }
            let actions: [AskMemoryCard.Action] =
                (isLast && saved.undo != nil ? [.undo] : []) + (canOpen ? [.open] : [])
            // The reply to the exact form already says what was saved.
            if case .save = plan {
                return actions.isEmpty && choice.problem == nil
                    ? nil : AskMemoryCard(title: nil, note: choice.problem, actions: actions, isBusy: choice.isBusy)
            }
            return AskMemoryCard(
                title: savedLine(saved.kind), note: choice.problem, actions: actions, isBusy: choice.isBusy)
        }
    }

    static func kind(of card: MemoryPlan.Card, _ choice: Choice) -> MemoryKind {
        guard card.isOwn else { return .fact }
        return choice.kind ?? (card.isAboutAnswers ? .preference : .fact)
    }
}
