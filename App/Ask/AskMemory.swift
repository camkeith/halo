import Foundation
import HaloCore
import HaloData
import HaloUI
import Observation
import Synchronization

/// Whether Ask remembers (add-agent-memory). Off: no request is read, no card appears, nothing is saved, and the prompt
/// is the one without memory. It turns on when the Memory section ships and the measurement passed (D9).
nonisolated enum MemoryOffer {
    /// The models that passed. Task 1.13 fills this in.
    static let models: Set<String> = []
    static var isEnabled: Bool { !models.isEmpty }
}

/// What Settings › Ask › Use memory says, for everything that asks (D7). The runner reads it off the main actor.
@Observable nonisolated final class MemorySwitch: Sendable, ExpressibleByBooleanLiteral {
    /// The section, the cards and the switch exist in this build.
    let isOffered: Bool
    @ObservationIgnored private let models: Set<String>?
    @ObservationIgnored private let used = Mutex(true)
    @ObservationIgnored private let removedText: RemovedText

    /// `models` nil is every model, for tests.
    init(
        isOffered: Bool = MemoryOffer.isEnabled, models: Set<String>? = MemoryOffer.models,
        removedText: RemovedText = .shared
    ) {
        self.isOffered = isOffered
        self.models = models
        self.removedText = removedText
    }

    convenience init(booleanLiteral value: Bool) { self.init(isOffered: value, models: nil) }

    /// The owner's choice. Off also takes memories out of what the model service keeps of earlier prompts, though the
    /// library loses nothing (speed-up-answers D6). The count rises after the change, so no prompt with the new count
    /// has read Memory.
    var isUsed: Bool {
        get {
            access(keyPath: \.isUsed)
            return used.withLock { $0 }
        }
        set {
            let wasOn = isOn
            withMutation(keyPath: \.isUsed) { used.withLock { $0 = newValue } }
            if wasOn, !isOn { removedText.raise() }
        }
    }

    /// Ask may save what it is asked to remember.
    var isOn: Bool { isOffered && isUsed }

    /// Answers with this model read Memory.
    func isRead(by model: String?) -> Bool { isOn && model.map { models?.contains($0) ?? true } == true }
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

    /// The reply to such a message. Only the exact form with a fact in the owner's own words saves here, while Use memory
    /// is on.
    static func reply(to plan: MemoryPlan, version: AskVersion, isOn: Bool, store: LocalStore) async throws -> String {
        switch plan {
        case .refuse: return refused
        case .card where !isOn && !isTooLong(plan, in: version), .save where !isOn: return isOff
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
        /// The highest label of the preferences, and of the facts, so words from outside mark an answer with tools
        /// (add-agent-tools D6).
        var preferenceTaint: TaintLabel = .firstParty
        var factTaint: TaintLabel = .firstParty
        var taint: TaintLabel { .highest([preferenceTaint, factTaint]) }
    }

    static let factLimit = 5

    /// Every wish about answers, and the facts that clearly match the question (D5). No model is called. Only a question
    /// about the past reads ended versions, and it gets the earlier ones of each memory that matches. `limit` and `tokens`
    /// are what every answer gets; `find_memories` has its own.
    static func recall(
        for question: String, asked: Date, store: LocalStore, tier: HardwareTier, calendar: Calendar,
        locale: Locale = .autoupdatingCurrent, limit: Int = factLimit, tokens: Int? = nil
    ) async throws -> Recalled {
        let query = AskQueryTerms.parse(question, now: asked, calendar: calendar)
        let question = MemoryQuestion(question, query: query)
        let read = try await store.memories(for: question)
        let all = read.versions.filter(\.isUsable)
        let wishes = all.filter { $0.kind == .preference && $0.isOpen }
        var recalled = Recalled(
            memory: .init(preferences: wishes.map(\.words), isOnTop: tier == .gigabytes48),
            preferences: wishes.map(\.id), preferenceTaint: .highest(wishes.map(\.taint)))
        // "As of" asks for what the library held then, and the answer may use nothing else.
        guard query.snapshot == nil else { return recalled }

        let memories = Dictionary(grouping: all.filter { $0.kind == .fact }, by: \.memoryID).values.compactMap {
            versions in
            versions.compactMap { read.held[$0.id] }.max().map { (count: $0, versions: versions) }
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
        let room = tokens ?? (recalled.memory.isOnTop ? 300 : 100)
        for version in matched.flatMap(\.versions) where recalled.sources.count < limit {
            let (who, day) = origin(of: version)
            let origin = "\(who) on \(said(day, locale))"
            var dates = dates(of: version) { said($0, locale) }
            if let days, !days.contains(where: { version.standing(on: $0) == .certain }) {
                dates += ", unknown for the time asked about"
            }
            // "Already true on November 12" already says the day it was told.
            let isSameDay = version.from.precision == .by && version.from.day == day.day
            let taint = version.taint == .firstParty ? "" : " · \(version.taint.rawValue) evidence"
            let fact = AskPrompt.Passage(
                source: "Memory · \(dates) · \(isSameDay ? who : origin)\(taint)", text: version.words)
            // Counted as the prompt holds them. The best fact always goes in, and one long fact then goes alone.
            let facts = recalled.memory.facts + [fact]
            guard facts.count == 1 || AskPrompt.tokens(AskPrompt.block(facts)) <= room else { continue }
            recalled.factTaint = .highest([recalled.factTaint, version.taint])
            recalled.memory.facts.append(fact)
            recalled.sources.append(
                AskSourceRecord(
                    number: recalled.sources.count + 1, kind: "memory", itemID: version.id, excerpt: version.words,
                    title: "\(origin)\(taint)"))
        }
        return recalled
    }

    /// "You told Halo", and the day.
    static func origin(of version: MemoryVersion) -> (who: String, day: MemoryDate) {
        let source = version.sources.first
        let day = MemoryDate(source?.observedAt ?? version.recordedAt)
        let who =
            switch (version.made, source?.kind) {
            case (.told, _): "You told Halo"
            case (.typed, _): "You wrote it"
            case (.taken, .note): "From a note"
            case (.taken, .meeting): "From a call"
            case (.taken, .dictation): "From a dictation"
            case (.taken, _): "Saved"
            }
        return (who, day)
    }

    /// "true since March 2024", or "true from March 2024, no longer true since November 12", in the prompt and on the
    /// memory's page. When nobody said when it began or ended, it was so on the day that was said: "already true on
    /// November 12". "By" would read like a deadline.
    static func dates(of version: MemoryVersion, day: (MemoryDate) -> String) -> String {
        let isBy = version.from.precision == .by
        let start = day(version.from)
        guard let until = version.until else { return (isBy ? "already true on " : "true since ") + start }
        return (isBy ? "already true on " : "true from ") + start
            + ", no longer true \(until.precision == .by ? "on" : "since") \(day(until))"
    }

    static func said(_ date: MemoryDate, _ locale: Locale, omitsYear: Bool = false) -> String {
        let parts = date.day.split(separator: "-").compactMap { Int($0) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        guard parts.count == 3,
            let day = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
        else { return date.day }
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: .gmt)
        if !omitsYear { style = style.year() }
        if date.precision != .year { style = style.month(.wide) }
        if date.precision == .day || date.precision == .by { style = style.day() }
        return day.formatted(style)
    }

    // MARK: Words

    static let refused = "Not remembered. It is still in this chat."
    static let needsSave = "Halo keeps this only after you choose Save."
    static let isOff = "Halo saves this only while Use memory is on."
    static let alreadySaved = "Already in Memory."

    static func replaceCard(_ words: String, problem: String? = nil, isBusy: Bool = false) -> AskMemoryCard {
        AskMemoryCard(
            title: "Replace what Halo remembered before?", words: words,
            note: problem ?? "Replace marks this sentence as no longer true. Halo keeps it in Memory.",
            actions: [.replace, .keepBoth], isBusy: isBusy)
    }

    static func savedLine(_ kind: MemoryKind) -> String {
        kind == .fact ? "Saved to Memory as a fact." : "Saved to Memory as how Halo answers."
    }

    static func reason(_ error: any Error) -> String {
        switch error as? MemoryError {
        case .refused: "Not remembered. Halo does not keep this in Memory."
        case .saidByAnother: "Not saved. Another memory already says this."
        case .tooManyMemories:
            "Not saved. Memory holds \(MemoryLimits.open.formatted()) sentences. Forget one to save another."
        case .tooManyPreferences: "Not saved. There is no more room for how Halo answers. Forget one to save another."
        case .notOwnWords: "Not saved. Only words you typed or dictated can change how Halo answers."
        case .stillSaving: "Not saved. Its dictation is still being saved. Try again in a moment."
        case .inFuture: "Not saved. Choose today or an earlier day. Memory cannot hold a day that has not come yet."
        case .notAYear: "Not saved. Check the year of that day."
        case .needsSave: needsSave
        case nil where (error as? StoreError) == .invalidText:
            "Not saved. A memory holds at most \(MemoryLimits.characters) characters."
        default: "Not saved. Try again."
        }
    }

    /// Why an open memory was not changed, ended, kept or forgotten.
    static func notChanged(_ error: any Error) -> String {
        switch error as? MemoryError {
        case .changed, .notFound: "Not changed. This memory is not the same any more. Look at it again."
        case .endsBeforeStart: "Not changed. It became true after that day."
        case .inFuture: "Not changed. Choose today or an earlier day. Memory cannot hold a day that has not come yet."
        default: reason(error).replacing("Not saved.", with: "Not changed.", maxReplacements: 1)
        }
    }

    static func notForgotten(_ error: any Error) -> String {
        switch error as? MemoryError {
        case .stillSaving: "Not forgotten. Its dictation is still being saved. Try again in a moment."
        case .notFound: "It is not in Memory any more."
        default: "Not forgotten. Try again."
        }
    }

    /// Replace: the old memory ends where the new one starts. Returns the change set.
    static func replace(_ old: MemoryVersion, with id: String, in store: LocalStore) async throws -> String {
        let now = Date()
        guard let new = try await store.memories().first(where: { $0.memoryID == id }) else {
            throw MemoryError.notFound
        }
        let change: String
        do {
            change = try await store.endMemory(version: old.id, on: new.from, at: now)
        } catch MemoryError.endsBeforeStart {
            change = try await store.endMemory(version: old.id, on: MemoryDate(now, .by), at: now)
        }
        // Without this, Halo only asks once more.
        try? await store.answerReplace(id: id)
        return change
    }

    /// A message with a certain secret is not sent, so neither a chat nor the log on disk ever holds it.
    static func notSent(_ refusal: MemoryRefusal) -> String {
        "Not sent. This looks like a \(refusal == .cardNumber ? "card number" : "secret key"), "
            + "and Halo does not keep those in Memory."
    }

    static let deletesDictation = "Delete the whole dictation where you said it, with its audio? This cannot be undone."

    /// What else a Delete in Ask takes, and whether it may. The deletion questions in windows say the same line.
    struct AlsoDeleted {
        let extra: DeletionExtra
        let line: DeletionExtra.Line
        var isTicked = true

        var box: AskMemoryCard.Box { .init(line.box, isOn: isTicked) }

        /// The facts that came only from the dictation. Nil when there are none.
        static func read(
            in store: LocalStore, isOffered: Bool,
            _ loss: @escaping @MainActor (LocalStore) async throws -> MemoryLoss
        ) async -> AlsoDeleted? {
            guard
                let extra = await DeletionExtra.memories(
                    from: "that dictation", in: store, isOffered: isOffered, loss: loss),
                let line = await extra.load()
            else { return nil }
            return AlsoDeleted(extra: extra, line: line)
        }

        /// An unticked box keeps the facts first. False stops the deletion.
        func keepsUnticked() async -> Bool {
            guard !isTicked else { return true }
            return await extra.keep()
        }
    }

    static let notKept = "Nothing was deleted. Halo could not keep them. Try again."

    // MARK: The card

    /// What the owner did on a card that no library row holds. It goes with the window.
    struct Choice {
        var kind: MemoryKind?
        var isDismissed = false
        /// Delete was chosen once and asks.
        var isDeleting = false
        var alsoDeleted: AlsoDeleted?
        var isBusy = false
        var problem: String?
        /// An older memory that says almost the same as the saved one. Nil once the owner chose.
        var closest: MemoryVersion?
        /// The memory that was looked for, so it is asked once.
        var asked: String?
        /// What Replace changed, for Undo.
        var replaced: String?
    }

    static func card(
        for version: AskVersion, plan: MemoryPlan, saved: AskSavedMemory?, isInDictations: Bool, choice: Choice,
        isLast: Bool, isOn: Bool = true, canOpen: Bool, canEdit: Bool = false
    ) -> AskMemoryCard? {
        switch plan {
        case .refuse(_, let isWholeMessage):
            if choice.isDeleting {
                let question =
                    "This erases it in every copy of this chat, with "
                    + (version.attachments.isEmpty ? "" : "its files, ") + "the answers after it"
                    + (isInDictations ? " and the whole dictation where you said it" : "") + ". This cannot be undone."
                return AskMemoryCard(
                    title: "Delete this message?",
                    note: [question, choice.alsoDeleted?.line.text, choice.problem].compactMap { $0 }
                        .joined(separator: " "),
                    box: choice.alsoDeleted?.box, actions: [.delete, .cancel], isBusy: choice.isBusy)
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
        case .save where saved == nil && !isOn, .card where saved == nil && !isOn && !isTooLong(plan, in: version):
            guard isLast, !choice.isDismissed else { return nil }
            return AskMemoryCard(title: "Turn on Use memory to save this", actions: [.turnOn, .notNow])
        case .save where saved == nil:
            // After Undo or Forget the reply above still says that Halo saved it.
            let wasSaved = version.reply?.text == savedLine(.fact)
            return AskMemoryCard(
                title: wasSaved ? "No longer in Memory" : "Not in Memory", note: choice.problem,
                actions: isLast ? [.save] : [], isBusy: choice.isBusy)
        case .card(let card) where saved == nil:
            guard isLast, !choice.isDismissed else { return nil }
            let words = words(card.words, in: version)
            let isTooLong = isTooLong(plan, in: version)
            return AskMemoryCard(
                title: "Not saved yet", words: words,
                kind: !card.isOwn ? nil : kind(of: card, choice) == .preference ? .howHaloAnswers : .fact,
                note: choice.problem
                    ?? (isTooLong
                        ? "A memory holds at most \(MemoryLimits.characters) characters."
                        : note(for: card)),
                actions: (isTooLong ? [] : [.save]) + (canEdit ? [.edit] : []) + [.notNow], isBusy: choice.isBusy)
        case .save, .card:
            guard let saved else { return nil }
            if isLast, saved.undo != nil, !saved.hasAnsweredReplace, let closest = choice.closest {
                return replaceCard(closest.words, problem: choice.problem, isBusy: choice.isBusy)
            }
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

    /// The reason the card asks, and for words the owner did not type or dictate, what Save keeps them as.
    private static func note(for card: MemoryPlan.Card) -> String? {
        let lines = [
            card.caution.map(why),
            card.isOwn ? nil : "Save keeps it as a fact. Only words you typed or dictated can change how Halo answers.",
        ].compactMap { $0 }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }

    /// Why the card asks. "May", because the same words name a talk, a band or a joke as often (D2).
    static func why(_ caution: MemoryCaution) -> String {
        switch caution {
        case .health: "This may be about somebody's health."
        case .privateTrait: "This may be about somebody's beliefs, sexuality, origin or union membership."
        }
    }

    /// No switch makes room for it, so the card only offers to shorten it.
    private static func isTooLong(_ plan: MemoryPlan, in version: AskVersion) -> Bool {
        guard case .card(let card) = plan else { return false }
        return words(card.words, in: version).unicodeScalars.count > MemoryLimits.characters
    }

    static func kind(of card: MemoryPlan.Card, _ choice: Choice) -> MemoryKind {
        guard card.isOwn else { return .fact }
        return choice.kind ?? (card.isAboutAnswers ? .preference : .fact)
    }
}
