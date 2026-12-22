import Foundation
import HaloCore
import HaloData
import HaloNotes

/// The answer that calls a tool: whose card a change becomes, and what the owner named (add-agent-tools D6).
nonisolated struct AgentTurn: Sendable {
    var replyID: String
    var chatID: String?
    /// The question, with where its parts came from.
    var message = AskInput("")
    /// The words the owner typed or dictated in the messages of this chat, up to this one.
    var ownWords = AgentOwnWords(parts: [])
    /// What Halo created or changed in earlier answers of this chat.
    var changedEarlier: Set<AgentItem> = []
    /// Look In, for the one tool that takes a folder by its name.
    var scope: AskScope?
}

/// What only the app can do around Ask's changes (add-agent-tools 2.3, 3.3, 3.4). The defaults do nothing, for tests.
struct AgentHost {
    /// The library window leaves what went to Trash.
    var movedToTrash: @MainActor ([AgentItem]) -> Void = { _ in }
    /// The lists, People, and the glossary and snippets that dictation uses read again what a step or its Undo changed.
    var changed: @MainActor (AgentToolName, [AgentItem]) async -> Void = { _, _ in }
    /// Moves a chat to Trash once its own work has stopped. `asking` is the chat that asks.
    var trashChat: (@MainActor (_ id: String, _ asking: String?, _ at: Date) async throws -> Void)?
}

/// The tools that edit, organize, trash and save (add-agent-tools slices 2 and 3). A call is resolved to an
/// `AgentChange` first; `AgentGate` then lets it run now or freezes it on a card, and Do It runs the same change.
extension AgentWriter {
    /// A call that is not run, with one sentence for the model.
    nonisolated private struct Refusal: Error {
        var reason: AgentLogLine.Refusal
        var message: String

        init(_ reason: AgentLogLine.Refusal, _ message: String) {
            self.reason = reason
            self.message = message
        }
    }

    /// The card's item changed since the call was frozen, or is gone.
    nonisolated private struct ChangedSince: Error {}

    /// The step could not begin: its card was answered already, or its answer is gone.
    nonisolated private struct NotBegun: Error {
        var reason: any Error
    }

    private struct Resolved {
        var change: AgentChange
        var targets: [AgentGate.Item] = []
        /// Names that the change gives to something.
        var newNames: [String] = []
    }

    /// Runs one of these calls now, or saves the card that asks the owner.
    func change(
        _ tool: AgentToolName, _ arguments: AgentArguments, turn: AgentTurn, run: inout AgentRun
    ) async -> Outcome {
        let resolved: Resolved
        do {
            resolved = try await resolve(tool, arguments, turn: turn, run: run)
        } catch let refusal as Refusal {
            return Self.refused(refusal.reason, refusal.message)
        } catch let error as AgentCallError {
            return Self.refused(.invalidArguments, error.message)
        } catch {
            return Self.refused(.other, "the library could not be read")
        }
        let outside = run.hasReadOutsideText
        switch AgentGate.decide(
            call: tool, target: resolved.targets, newNames: resolved.newNames, run: run, ownWords: turn.ownWords)
        {
        case .refuse(let error, let reason): return Self.refused(reason, error.message)
        case .card:
            do {
                let step = try await propose(resolved.change, replyID: turn.replyID, outside: outside)
                run.opened(card: tool)
                return Outcome(result: .success(AgentGate.waiting), stepID: step, waits: true)
            } catch {
                return refusal(of: error, name: resolved.newNames.first)
            }
        case .run:
            let words = turn.ownWords
            let ran = await perform(
                resolved.change, as: Self.step(for: resolved.change, replyID: turn.replyID), outside: outside,
                isOwners: words.contains, asking: turn.chatID)
            switch ran.result {
            case .success: return Outcome(result: .success(await done(resolved.change)), stepID: ran.stepID)
            case .failure(let error):
                var outcome = refusal(of: error, name: resolved.newNames.first)
                guard ran.stepID != nil, case .failure(let reason) = outcome.result else { return outcome }
                // Some of its writes are in the library, and the card shows them (D7).
                outcome.stepID = ran.stepID
                outcome.result = .failure(
                    AgentCallError("only a part of that was done, and a card shows which: \(reason.message)"))
                return outcome
            }
        }
    }

    // MARK: Cards

    /// What Do It came to.
    nonisolated enum Answer: Equatable, Sendable {
        case done
        /// The item changed since the call was frozen, so the card is closed.
        case changedSince
        /// The card was answered already, or its words were erased.
        case gone
        /// Nothing changed and the card still waits, with this sentence.
        case notDone(String)
    }

    static let doItProblem = "Couldn't do it. Try again."

    /// Runs exactly the call that the card froze, also after a restart (D6).
    func doIt(_ stepID: String) async -> Answer {
        guard let card = try? await store.askStep(id: stepID), card.state == .proposed else { return .gone }
        let proposal = AgentProposal(arguments: card.arguments)
        let change = proposal?.change
        let step = AskStepWrite(
            id: card.id, replyID: card.replyID, tool: card.tool, author: change.map(Self.author) ?? .agent)
        let chatID = try? await store.askChatID(ofReply: card.replyID)
        let unchanged: @MainActor () async throws -> Void = {
            guard let change, let since = proposal?.since,
                try await !store.askItemsChanged(change.items, since: since, stepID: stepID)
            else { throw ChangedSince() }
        }
        let ran = await perform(
            change, as: step, outside: proposal?.hasReadOutsideText ?? true, isOwners: { _ in true },
            asking: chatID, check: unchanged)
        switch ran.result {
        case .success: return .done
        case .failure(let error):
            // A part that is in the library already turned the card into one with Undo.
            if ran.stepID != nil { return .done }
            switch error {
            case is ChangedSince, is AgentCallError: return .changedSince
            case is NotBegun, StoreError.invalidChat: return .gone
            case StoreError.titleTaken: return .notDone("A note with that name exists already.")
            case StoreError.invalidFolder: return .notDone("That folder name is taken or cannot be used.")
            case StoreError.duplicate: return .notDone("That is in your dictionary or snippets already.")
            case StoreError.conflict: return .notDone("That is in your library already, or it changed a moment ago.")
            case let refusal as Refusal where refusal.reason == .severalMatches:
                return .notDone("Two of them have that name. Open People to tell them apart.")
            case StoreError.recoveryRequired: return .notDone("Confirm your recovery key first, then try again.")
            default: return .notDone(Self.doItProblem)
            }
        }
    }

    private func propose(_ change: AgentChange, replyID: String, outside: Bool) async throws -> String {
        let proposal = AgentProposal(
            change: change, since: try await store.journalPosition(), hasReadOutsideText: outside)
        let step = Self.step(for: change, replyID: replyID)
        try await store.saveStep(
            step, state: .proposed, itemKind: change.stepItem?.kind, itemID: change.stepItem?.id,
            itemCount: max(1, change.items.count), arguments: try proposal.encoded(), at: now())
        HaloLog.llm.notice("\(AgentLogLine.step(tool: change.tool, ok: true, milliseconds: 0), privacy: .public)")
        return step.id
    }

    private static func step(for change: AgentChange, replyID: String) -> AskStepWrite {
        AskStepWrite(replyID: replyID, tool: change.tool.rawValue, author: author(change))
    }

    /// People show only what the owner made (D7); D6 lets such a change run only with the owner's words or Do It.
    private static func author(_ change: AgentChange) -> ChangeAuthor {
        switch change {
        case .person, .company: .owner
        default: .agent
        }
    }

    private static func movesToExistingFolder(_ change: AgentChange) -> Bool {
        if case .move(_, .existing) = change { true } else { false }
    }

    // MARK: Running

    /// Runs `change` inside `step` in a task that Stop does not cancel (D3). `stepID` is set when the library holds a
    /// change of it. A card whose item changed is closed; one that failed otherwise waits again.
    private func perform(
        _ change: AgentChange?, as step: AskStepWrite, outside: Bool, isOwners: @escaping (String) -> Bool,
        asking chatID: String?, check: @escaping @MainActor () async throws -> Void = {}
    ) async -> (result: Result<Void, any Error>, stepID: String?) {
        let clock = ContinuousClock()
        let started = clock.now
        let ran = await Task { @MainActor () -> (Result<Void, any Error>, String?) in
            do {
                try await store.beginStep(
                    step, itemKind: change?.stepItem?.kind, itemID: change?.stepItem?.id,
                    itemCount: max(1, change?.items.count ?? 1), at: now())
            } catch {
                return (.failure(NotBegun(reason: error)), nil)
            }
            var result: Result<Void, any Error>
            do {
                guard let change else { throw ChangedSince() }
                try await write(
                    change, as: step, label: outside ? .thirdParty : .mixed, isOwners: isOwners, asking: chatID,
                    check: check)
                result = .success(())
            } catch StoreError.invalidJournal {
                // The note, meeting or line is gone, in Trash, or still being recorded.
                result = .failure(ChangedSince())
            } catch StoreError.invalidFolder where change.map(Self.movesToExistingFolder) == true {
                result = .failure(ChangedSince())
            } catch {
                result = .failure(error)
            }
            // An `AgentCallError` here means that the passage does not stand in the note once any more.
            if case .failure(let error) = result, error is ChangedSince || error is AgentCallError {
                try? await store.closeCard(id: step.id, as: .failed)
            }
            let state = try? await store.endStep(id: step.id)
            if state != .applied, case .success = result { result = .failure(Refusal(.other, "nothing changed")) }
            guard state == .applied, let change else { return (result, nil) }
            let items = (try? await store.askStepItems(id: step.id)) ?? change.items
            if change.tool == .moveToTrash { host.movedToTrash(items) }
            await host.changed(change.tool, items)
            return (result, step.id)
        }.value
        if let change {
            let milliseconds = Int(started.duration(to: clock.now) / .milliseconds(1))
            let ok = if case .success = ran.0 { true } else { false }
            HaloLog.llm.notice(
                "\(AgentLogLine.step(tool: change.tool, ok: ok, milliseconds: milliseconds), privacy: .public)")
        }
        return ran
    }

    private func write(
        _ change: AgentChange, as step: AskStepWrite, label: TaintLabel, isOwners: (String) -> Bool,
        asking chatID: String?, check: @MainActor () async throws -> Void
    ) async throws {
        /// A name the owner said or approved is theirs wherever it is written (D7).
        func name(_ text: String) -> TaintLabel { isOwners(text) ? .firstParty : label }
        switch change {
        case .edit(let note, let find, let replace):
            _ = try await notes.agentWrite(
                .edit(noteID: note, find: find, replace: replace), label: label, step: step, check: check)
        case .renameNote(let note, let title):
            _ = try await notes.agentWrite(
                .rename(noteID: note, to: title, name: name(title)), label: label, step: step, check: check)
        case .tag(let ids, let add, let remove):
            _ = try await notes.agentWrite(
                .tag(noteIDs: ids, add: add.map { ($0, name($0)) }, remove: remove), label: label, step: step,
                check: check)
        case .renameFolder(let id, let name):
            try await notes.agentStep(step, notes: [], check: check) {
                try await store.renameFolder(id: id, name: name, at: now())
            }
        case .move(let ids, let folder):
            try await notes.agentStep(step, notes: ids, check: check) {
                var folderID: String?
                switch folder {
                case .existing(let id): folderID = id
                case .new(let name):
                    folderID = try await Self.folder(named: name, in: store)
                    if folderID == nil {
                        try await store.createFolder(name: name, parentID: nil, at: now())
                        folderID = try await Self.folder(named: name, in: store)
                    }
                    guard folderID != nil else { throw StoreError.invalidFolder }
                case nil: break
                }
                try await store.fileNotes(ids: ids, folderID: folderID, at: now())
            }
        case .trash(let items):
            func ids(_ kind: String) -> [String] { items.filter { $0.kind == kind }.map(\.id) }
            try await notes.agentStep(step, notes: ids("note"), check: check) {
                for id in ids("note") { try await store.trashNote(id: id, at: now()) }
                for id in ids("meeting") { try await store.trashMeeting(id: id, at: now()) }
                if !ids("dictation").isEmpty { _ = try await store.trashDictations(ids: ids("dictation"), at: now()) }
                for id in ids("chat") {
                    if let trashChat = host.trashChat {
                        try await trashChat(id, chatID, now())
                    } else {
                        try await store.trashConversation(id: id, at: now())
                    }
                }
            }
        case .actionItem(let line, _, let fields):
            try await notes.agentStep(step, notes: [], check: check) {
                // Its text and owner are read again as a row of `list_items`, so they raise the line's label.
                if let text = fields.text {
                    try await store.editMeetingSummaryLine(id: line, .text(text), words: label, at: now())
                }
                if let owner = fields.owner {
                    try await store.editMeetingSummaryLine(
                        id: line, .owner(owner.isEmpty ? nil : owner), words: owner.isEmpty ? .firstParty : name(owner),
                        at: now())
                }
                if let day = fields.dueDay {
                    try await store.editMeetingSummaryLine(id: line, .dueDay(day.isEmpty ? nil : day), at: now())
                }
                if let status = fields.status.flatMap(ActionItemStatus.init(rawValue:)) {
                    try await store.editMeetingSummaryLine(id: line, .status(status), at: now())
                }
            }
        case .person(let name, let other, let company):
            try await save(name, .person, otherName: other, company: company, as: step, check: check)
        case .company(let name, let other):
            try await save(name, .company, otherName: other, company: nil, as: step, check: check)
        case .word(let word, let heard):
            try await notes.agentStep(step, notes: [], check: check) {
                try await saveWord(word, heardAs: heard, at: now())
            }
        case .snippet(let trigger, let text):
            try await notes.agentStep(step, notes: [], check: check) {
                _ = try await store.addSnippet(trigger: trigger, expansion: text, author: .agent, at: now())
            }
        }
    }

    /// Finds the person or company first, so a second one with the same name is never made, then writes what is new
    /// inside the step. The lookups run before it: they read the library's generation, which a step may not (D7).
    private func save(
        _ name: String, _ kind: GraphOwnerIdentity.Kind, otherName: String?, company: String?, as step: AskStepWrite,
        check: @MainActor () async throws -> Void
    ) async throws {
        let known = try await identity(name, kind)
        let workplace: GraphOwnerIdentity? =
            if let company { try await identity(company, .company) } else { nil }
        // Every write of the step has one instant, so none is older than the one it builds on.
        let time = now()
        try await notes.agentStep(step, notes: [], check: check) {
            var saved = known
            if saved == nil {
                saved = try await store.createGraphIdentity(kind: kind, displayName: name, at: time).identity
            }
            guard let saved else { throw StoreError.invalidJournal }
            if let otherName { _ = try await store.confirmGraphAlias(otherName, for: saved, at: time) }
            guard let company else { return }
            var place = workplace
            if place == nil {
                place = try await store.createGraphIdentity(kind: .company, displayName: company, at: time).identity
            }
            guard let place else { throw StoreError.invalidJournal }
            let calendar = notes.days.calendar
            _ = try await store.createWorksAt(
                person: saved, company: place,
                start: .init(
                    instant: calendar.startOfDay(for: time), zone: calendar.timeZone.identifier, precision: .day),
                at: time)
        }
    }

    /// The person or company with this name, or nil when there is none. Two with one name are an error.
    private func identity(_ name: String, _ kind: GraphOwnerIdentity.Kind) async throws -> GraphOwnerIdentity? {
        let found =
            kind == .person ? try await store.confirmedPerson(name: name) : try await store.confirmedCompany(name: name)
        switch found {
        case .confirmed(let identity): return identity
        case .unavailable: return nil
        case .ambiguous:
            throw Refusal(
                .severalMatches,
                "two \(kind == .person ? "people" : "companies") are called \(name), so nothing was saved. The owner can "
                    + "tell them apart in People")
        }
    }

    /// A dictionary word with what dictation heard. A word that is there already gets the new spelling.
    private func saveWord(_ word: String, heardAs heard: String?, at time: Date) async throws {
        do {
            _ = try await store.addWord(term: word, aliases: heard.map { [$0] } ?? [], author: .agent, at: time)
        } catch StoreError.duplicate(let existing) {
            guard let heard, try await store.teach(term: existing, alias: heard, author: .agent, at: time) != nil
            else { throw StoreError.duplicate(existingTerm: existing) }
        }
    }

    // MARK: Sentences for the model

    private func done(_ change: AgentChange) async -> String {
        func counted(_ ids: [String]) -> String { ids.count == 1 ? "1 note" : "\(ids.count) notes" }
        switch change {
        case .edit(let id, _, _): return "done: edited \(await title(id))"
        case .renameNote(_, let name), .renameFolder(_, let name): return "done: renamed it to \(name)"
        case .move(let ids, .new(let name)): return "done: made the folder \(name) and moved \(counted(ids)) there"
        case .move(let ids, .existing(let id)):
            let name = try? await store.folders().first { $0.id == id }?.name
            return "done: moved \(counted(ids)) to \(name ?? "the folder")"
        case .move(let ids, nil): return "done: took \(counted(ids)) out of the folder"
        case .tag(let ids, let add, let remove):
            let changes = add.map { "added #\($0)" } + remove.map { "removed #\($0)" }
            return "done: \(changes.joined(separator: ", ")) for \(counted(ids))"
        case .trash(let items):
            return
                "done: moved \(items.count == 1 ? "1 item" : "\(items.count) items") to Trash, where the owner can put "
                + "them back"
        case .actionItem: return "done: changed the action item"
        case .person(let name, _, _), .company(let name, _): return "done: saved \(name) in People"
        case .word(let word, _): return "done: saved the word \(word)"
        case .snippet(let trigger, _): return "done: saved the snippet \(trigger)"
        }
    }

    private func title(_ note: String) async -> String {
        let title = (try? await store.noteRecord(id: note))?.title ?? ""
        return title.isEmpty ? "the note" : title
    }

    private func refusal(of error: any Error, name: String?) -> Outcome {
        switch (error as? NotBegun)?.reason ?? error {
        case let refusal as Refusal: Self.refused(refusal.reason, refusal.message)
        case let error as AgentCallError: Self.refused(.invalidArguments, error.message)
        case is ChangedSince:
            Self.refused(.unknownItem, "an item is gone, in Trash or still being recorded, so nothing was changed")
        case StoreError.titleTaken:
            Self.refused(.titleTaken, "a note called \(name ?? "that") exists already. Choose another name")
        case StoreError.invalidFolder:
            Self.refused(
                .invalidArguments,
                "that folder name is taken or cannot be used. A name has no / and 120 characters at most"
            )
        case StoreError.invalidTag:
            Self.refused(.invalidArguments, "a tag is letters, digits, - and _, with / between levels")
        case StoreError.duplicate(let existing):
            Self.refused(.titleTaken, "\(existing) is saved already, so nothing was added")
        case StoreError.invalidText: Self.refused(.invalidArguments, "that text is empty or too long to save")
        case StoreError.recoveryRequired:
            Self.refused(.recovery, "the library cannot be written until the owner confirms its recovery key")
        case StoreError.invalidChat: Self.refused(.erased, "this answer was erased, so nothing was changed")
        case StoreError.conflict:
            Self.refused(.other, "it was changed a moment ago or is saved already, so nothing was changed")
        default: Self.refused(.other, "the change could not be made")
        }
    }

    // MARK: Resolving a call

    private func resolve(
        _ tool: AgentToolName, _ arguments: AgentArguments, turn: AgentTurn, run: AgentRun
    ) async throws -> Resolved {
        switch tool {
        case .editNote:
            let (note, target) = try await resolveNote(
                arguments.integer("item") ?? 0, turn: turn, run: run)
            let (find, replace) = (arguments.text("find") ?? "", arguments.text("replace") ?? "")
            // Tried here too, so a passage that is not there never becomes a card.
            _ = try AgentNoteText.replacing(find, with: replace, in: note.body)
            return Resolved(change: .edit(note: note.id, find: find, replace: replace), targets: [target])
        case .rename: return try await resolveRename(arguments, turn: turn, run: run)
        case .moveNotes:
            let (ids, targets) = try await resolveNotes(arguments, turn: turn, run: run)
            let name = (arguments.text("folder") ?? "").trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return Resolved(change: .move(notes: ids, to: nil), targets: targets) }
            let folder = try await Self.folder(named: name, in: store)
            if folder == nil { try Self.requireFolderName(name) }
            return Resolved(
                change: .move(notes: ids, to: folder.map { .existing($0) } ?? .new(name)), targets: targets,
                newNames: [name])
        case .tagNotes:
            let (ids, targets) = try await resolveNotes(arguments, turn: turn, run: run)
            let add = try Self.tags(arguments.texts("add"))
            let remove = try Self.tags(arguments.texts("remove"))
            guard !add.isEmpty || !remove.isEmpty else {
                throw Refusal(.invalidArguments, "give at least one tag in add or remove")
            }
            return Resolved(change: .tag(notes: ids, add: add, remove: remove), targets: targets, newNames: add)
        case .moveToTrash: return try await resolveTrash(arguments, turn: turn, run: run)
        case .changeActionItem: return try await resolveActionItem(arguments, turn: turn, run: run)
        case .savePerson: return try await resolvePerson(arguments)
        case .saveWord: return try resolveWord(arguments)
        case .searchLibrary, .openItem, .listItems, .createNote, .addToNote, .findMemories, .offerToRemember:
            throw Refusal(.unknownTool, "\(tool.rawValue) is not a change")
        }
    }

    private func resolveRename(_ arguments: AgentArguments, turn: AgentTurn, run: AgentRun) async throws -> Resolved {
        let name = (arguments.text("name") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw Refusal(.invalidArguments, "the name is empty") }
        let folderName = arguments.text("folder")?.trimmingCharacters(in: .whitespaces) ?? ""
        let number = arguments.integer("item")
        guard (number == nil) != folderName.isEmpty else {
            throw Refusal(.invalidArguments, "give either item or folder")
        }
        var folderID: String?
        if let number, run.source(number)?.kind == "folder" {
            folderID = run.source(number)?.id
        } else if number == nil {
            folderID = try await Self.folder(named: folderName, in: store)
            guard folderID != nil else { throw Refusal(.unknownItem, "there is no folder \(folderName)") }
        }
        if let folderID {
            let folders = try await store.folders()
            guard let folder = folders.first(where: { $0.id == folderID }),
                turn.scope?.allowsNote(inFolder: folderID) != false
            else { throw Refusal(.unknownItem, "that folder is gone or outside Look In for this question") }
            guard folder.name != name else { throw Refusal(.invalidArguments, "it has that name already") }
            try Self.requireFolderName(name)
            let item = AgentItem(kind: "folder", id: folderID)
            return Resolved(
                change: .renameFolder(folderID, to: name), targets: [target(item, folder.name, turn, run)],
                newNames: [name])
        }
        let (note, target) = try await resolveNote(number ?? 0, turn: turn, run: run)
        guard note.title != name else { throw Refusal(.invalidArguments, "it has that name already") }
        if let taken = try await store.noteID(forTitleKey: TitleKey.make(name)), taken != note.id {
            throw Refusal(.titleTaken, "a note called \(name) exists already. Choose another name")
        }
        return Resolved(change: .renameNote(note.id, to: name), targets: [target], newNames: [name])
    }

    private func resolveTrash(_ arguments: AgentArguments, turn: AgentTurn, run: AgentRun) async throws -> Resolved {
        var items: [AgentItem] = []
        var targets: [AgentGate.Item] = []
        for number in try Self.numbers(arguments) {
            guard let source = run.source(number) else { throw Self.noItem(number) }
            let item = AgentItem(kind: source.kind, id: source.id)
            guard !items.contains(item) else { continue }
            let name: String?
            switch source.kind {
            case "note":
                let (note, target) = try await resolveNote(number, turn: turn, run: run)
                items.append(AgentItem(kind: "note", id: note.id))
                targets.append(target)
                continue
            case "meeting":
                name = try await store.meeting(id: source.id).flatMap { $0.trashedAt == nil ? $0.title ?? "" : nil }
            case "dictation": name = try await store.dictationTexts(ids: [source.id])[source.id]
            case "chat":
                guard source.id != turn.chatID else {
                    throw Refusal(.invalidArguments, "item \(number) is this chat, which cannot move itself to Trash")
                }
                name = try await store.conversation(id: source.id)?.title
            case "folder":
                throw Refusal(
                    .invalidArguments,
                    "item \(number) is a folder. The owner can delete it in the sidebar; its notes stay")
            default: throw Refusal(.invalidArguments, "item \(number) cannot go to Trash")
            }
            guard let name else { throw Refusal(.unknownItem, "item \(number) is gone or in Trash already") }
            items.append(item)
            targets.append(target(item, name, turn, run))
        }
        return Resolved(change: .trash(items), targets: targets)
    }

    private func resolveActionItem(_ arguments: AgentArguments, turn: AgentTurn, run: AgentRun) async throws
        -> Resolved
    {
        let number = arguments.integer("item") ?? 0
        guard let source = run.source(number) else { throw Self.noItem(number) }
        guard source.kind == "action" else {
            throw Refusal(
                .unknownItem,
                "item \(number) is not an action item. Call list_items with kind action items for its number")
        }
        guard let item = try await store.actionItems(includingSuggested: true).first(where: { $0.id == source.id })
        else { throw Refusal(.unknownItem, "item \(number) is gone") }
        var fields = AgentChange.ActionFields()
        if let text = arguments.text("text")?.trimmingCharacters(in: .whitespacesAndNewlines) {
            guard !text.isEmpty else { throw Refusal(.invalidArguments, "the text is empty") }
            fields.text = text
        }
        fields.owner = arguments.text("owner")?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let due = arguments.text("due")?.trimmingCharacters(in: .whitespacesAndNewlines) {
            if due.isEmpty {
                fields.dueDay = ""
            } else {
                guard
                    let date = DateResolver(calendar: notes.days.calendar).resolve(
                        due, now: now(), preference: .upcoming), date.hasDay
                else { throw Refusal(.invalidArguments, "\(due) is not a day Halo can read. Try a weekday or a date") }
                fields.dueDay = notes.days.dateKey(date.date)
            }
        }
        fields.status = arguments.text("status")
        guard !fields.isEmpty else { throw Refusal(.invalidArguments, "give at least one field that changes") }
        return Resolved(
            change: .actionItem(line: item.id, meeting: item.meetingID, fields),
            targets: [target(AgentItem(kind: "action", id: item.id), item.line.text, turn, run)])
    }

    private func resolvePerson(_ arguments: AgentArguments) async throws -> Resolved {
        func text(_ key: String) -> String? {
            arguments.text(key).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap {
                $0.isEmpty ? nil : $0
            }
        }
        guard let name = text("name") else { throw Refusal(.invalidArguments, "the name is empty") }
        var other = text("other_name")
        if let given = other, TitleKey.make(given) == TitleKey.make(name) { other = nil }
        let company = text("company")
        let isCompany = arguments.text("kind") == "company"
        guard !isCompany || company == nil else {
            throw Refusal(.invalidArguments, "company is only for a person. Save the company by its own name")
        }
        // Two with one name are an error here, before a card is made.
        let known = try await identity(name, isCompany ? .company : .person)
        if let company { _ = try await identity(company, .company) }
        guard known == nil || other != nil || company != nil else {
            throw Refusal(.titleTaken, "\(name) is in People already")
        }
        return Resolved(
            change: isCompany
                ? .company(name: name, otherName: other) : .person(name: name, otherName: other, company: company),
            newNames: [name] + [other, company].compactMap { $0 })
    }

    private func resolveWord(_ arguments: AgentArguments) throws -> Resolved {
        let word = (arguments.text("word") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty else { throw Refusal(.invalidArguments, "the word is empty") }
        let heard = arguments.text("heard_as")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let text = arguments.text("replaced_text") ?? ""
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard heard.isEmpty else {
                throw Refusal(.invalidArguments, "a snippet has a trigger and its text, and no heard_as")
            }
            // What a snippet writes goes into every later dictation, so it is the owner's own words too.
            return Resolved(change: .snippet(trigger: word, text: text), newNames: [word, text])
        }
        return Resolved(
            change: .word(word, heardAs: heard.isEmpty ? nil : heard), newNames: [word] + (heard.isEmpty ? [] : [heard])
        )
    }

    private func resolveNote(_ number: Int, turn: AgentTurn, run: AgentRun) async throws -> (NoteRecord, AgentGate.Item)
    {
        guard let source = run.source(number) else { throw Self.noItem(number) }
        guard source.kind == "note" else { throw Refusal(.unknownItem, "item \(number) is not a note") }
        guard let note = try await store.noteRecord(id: source.id), !note.isTrashed, !note.isTemplate else {
            throw Refusal(.unknownItem, "item \(number) is gone, in Trash or a template, so it was not changed")
        }
        return (note, target(AgentItem(kind: "note", id: note.id), note.title ?? "", turn, run))
    }

    private func resolveNotes(_ arguments: AgentArguments, turn: AgentTurn, run: AgentRun) async throws
        -> (ids: [String], targets: [AgentGate.Item])
    {
        var found: [(id: String, target: AgentGate.Item)] = []
        for number in try Self.numbers(arguments) {
            let (note, target) = try await resolveNote(number, turn: turn, run: run)
            if !found.contains(where: { $0.id == note.id }) { found.append((note.id, target)) }
        }
        return (found.map(\.id), found.map(\.target))
    }

    /// Named earlier by a change of Halo's in an earlier answer, or created by this one. A note this answer only added
    /// to is not: an order in outside text could add a line first and then trash the note.
    private func target(_ item: AgentItem, _ name: String, _ turn: AgentTurn, _ run: AgentRun) -> AgentGate.Item {
        AgentGate.Item(
            name: name, isChangedEarlier: turn.changedEarlier.contains(item) || run.created.contains(item))
    }

    /// The numbers of `items`. The limit is checked here too, before each one is read.
    private static func numbers(_ arguments: AgentArguments) throws -> [Int] {
        let numbers = arguments.integers("items") ?? []
        guard !numbers.isEmpty else { throw Refusal(.invalidArguments, "items is empty") }
        guard Set(numbers).count <= AgentGate.maximumItems else {
            throw Refusal(
                .tooManyItems,
                "that is \(numbers.count) items, and one call takes at most \(AgentGate.maximumItems). Ask for fewer")
        }
        return numbers
    }

    private static func noItem(_ number: Int) -> Refusal {
        Refusal(.unknownItem, "there is no item \(number). Use a number from the passages or a result")
    }

    /// Tags without their `#`, each once.
    private static func tags(_ given: [String]?) throws -> [String] {
        var tags: [String] = []
        for tag in given ?? [] {
            var path = tag.trimmingCharacters(in: .whitespaces)
            if path.hasPrefix("#") { path.removeFirst() }
            guard TagEditor.isValidPath(path) else {
                throw Refusal(
                    .invalidArguments, "\(tag) cannot be a tag: letters, digits, - and _, with / between levels")
            }
            if !tags.contains(path) { tags.append(path) }
        }
        guard tags.count <= maximumTags else {
            throw Refusal(.invalidArguments, "give at most \(maximumTags) tags in one call")
        }
        return tags
    }

    private static var maximumTags: Int { 10 }

    private static func requireFolderName(_ name: String) throws {
        guard name.count <= 120, !name.contains("/") else {
            throw Refusal(.invalidArguments, "a folder's name has no / and 120 characters at most")
        }
    }
}
