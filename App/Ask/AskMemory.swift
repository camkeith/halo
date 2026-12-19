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

    // MARK: Reading

    /// What an answer reads from Memory. `memory.facts` and `sources` have the same order.
    struct Recalled: Sendable {
        var memory: AskPrompt.Memory
        var preferences: [String] = []
        var sources: [AskSourceRecord] = []
    }

    static let factLimit = 5

    /// Every wish about answers, and the facts that clearly match the question (D5). No model is called. Only a question
    /// about the past reads ended versions, and it gets the earlier ones of each memory that matches.
    static func recall(
        for question: String, asked: Date, store: LocalStore, tier: HardwareTier, calendar: Calendar,
        locale: Locale = .autoupdatingCurrent
    ) async throws -> Recalled {
        let query = AskQueryTerms.parse(question, now: asked, calendar: calendar)
        let question = MemoryQuestion(question, query: query)
        let all = try await store.memories(includingPast: question.isAboutPast).filter(\.isUsable)
        let wishes = all.filter { $0.kind == .preference && $0.isOpen }
        var recalled = Recalled(
            memory: .init(preferences: wishes.map(\.words), isOnTop: tier == .gigabytes48),
            preferences: wishes.map(\.id))
        // "As of" asks for what the library held then, and the answer may use nothing else.
        guard query.snapshot == nil else { return recalled }

        let memories = Dictionary(grouping: all.filter { $0.kind == .fact }, by: \.memoryID).values.compactMap {
            versions in
            versions.compactMap { question.matches($0.words) }.max().map { (count: $0, versions: versions) }
        }
        guard !memories.isEmpty else { return recalled }
        // Every day the question names. Swift decides which versions may have been true then, and the model is told (D3).
        let days = query.range.map { range in
            Array(
                sequence(first: range.start) { calendar.date(byAdding: .day, value: 1, to: $0) }
                    .prefix { $0 < range.end }.map { MemoryDate.day(of: $0, in: calendar.timeZone) })
        }
        let matched = memories.compactMap { count, versions -> (count: Int, versions: [MemoryVersion])? in
            let then = versions.filter { version in
                guard let first = days?.first, let last = days?.last else { return true }
                return version.touches(first...last)
            }
            guard !then.isEmpty else { return nil }
            return (count, then.sorted { ($0.isOpen ? 1 : 0, $0.from.day) > ($1.isOpen ? 1 : 0, $1.from.day) })
        }.sorted {
            ($0.count, $0.versions[0].recordedAt, $0.versions[0].id)
                > ($1.count, $1.versions[0].recordedAt, $1.versions[0].id)
        }
        let room = recalled.memory.isOnTop ? 300 : 100
        for version in matched.flatMap(\.versions) where recalled.sources.count < factLimit {
            let (who, day) = origin(of: version)
            let origin = "\(who) on \(said(day, locale))"
            var dates = dates(of: version, locale: locale)
            if let days, !days.contains(where: { version.standing(on: $0) == .certain }) {
                dates += ", unknown for the time asked about"
            }
            // "True by November 12" already says the day it was told.
            let isSameDay = version.from.precision == .by && version.from.day == day.day
            let taint = version.taint == .firstParty ? "" : " · \(version.taint.rawValue) evidence"
            let fact = AskPrompt.Passage(
                source: "Memory · \(dates) · \(isSameDay ? who : origin)\(taint)", text: version.words)
            // Counted as the prompt holds them. The best fact always goes in, and one long fact then goes alone.
            let facts = recalled.memory.facts + [fact]
            guard facts.count == 1 || AskPrompt.tokens(AskPrompt.block(facts)) <= room else { continue }
            recalled.memory.facts.append(fact)
            recalled.sources.append(
                AskSourceRecord(
                    number: recalled.sources.count + 1, kind: "memory", itemID: version.id, excerpt: version.words,
                    title: "\(origin)\(taint)"))
        }
        return recalled
    }

    /// "You told Halo", and the day.
    private static func origin(of version: MemoryVersion) -> (who: String, day: MemoryDate) {
        let source = version.sources.first
        let day = MemoryDate(source?.observedAt ?? version.recordedAt)
        let who =
            switch (version.made, source?.kind) {
            case (.told, _): "You told Halo"
            case (.typed, _): "You wrote it"
            case (.taken, .note): "From a note"
            case (.taken, .meeting): "From a meeting"
            case (.taken, .dictation): "From a dictation"
            case (.taken, _): "Saved"
            }
        return (who, day)
    }

    /// "true since March 2024", or "true from March 2024, no longer true from November 12, 2026". "By" a day means that
    /// nobody said when, and it was so on that day.
    private static func dates(of version: MemoryVersion, locale: Locale) -> String {
        let start = said(version.from, locale)
        guard let until = version.until else {
            return version.from.precision == .by ? "true by \(start)" : "true since \(start)"
        }
        return "true \(version.from.precision == .by ? "by" : "from") \(start), "
            + "no longer true \(until.precision == .by ? "by" : "from") \(said(until, locale))"
    }

    private static func said(_ date: MemoryDate, _ locale: Locale) -> String {
        let parts = date.day.split(separator: "-").compactMap { Int($0) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        guard parts.count == 3,
            let day = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
        else { return date.day }
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: .gmt).year()
        if date.precision != .year { style = style.month(.wide) }
        if date.precision == .day || date.precision == .by { style = style.day() }
        return day.formatted(style)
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
        case .inFuture: "Not saved. Choose today or an earlier day. Memory cannot hold a day that has not come yet."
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
