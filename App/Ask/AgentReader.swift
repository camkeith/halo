import Foundation
import HaloCore
import HaloData
import HaloUI

/// Runs Ask's read tools, `search_library`, `open_item` and `list_items`, inside the question's Look In
/// (add-agent-tools D5). Each new number is registered with the reply before its text joins the prompt, and so is each
/// note or meeting whose title `list_items` shows, so Delete Now, Redact and Trash reach the answer as they reach a
/// passage of the first search (D8).
nonisolated struct AgentReader: Sendable {
    let store: LocalStore
    let retriever: AskRetriever
    let scope: AskScope
    let replyID: String
    let chatID: String?
    var now: Date
    var calendar: Calendar
    var locale: Locale = .autoupdatingCurrent
    /// Whether this answer's model reads Memory now (`MemorySwitch`).
    var readsMemory: @Sendable () -> Bool = { false }
    /// How many rows `list_items` gives.
    static let rowLimit = 20

    struct Outcome: Sendable {
        var result: Result<String, AgentCallError>
        /// The new numbers' sources, for the reply's citations.
        var sources: [AskSourceRecord] = []
        /// The highest label of what was read.
        var label: TaintLabel = .firstParty
    }

    private var time: AskTimeFormat { AskTimeFormat(locale: locale, calendar: calendar) }

    func read(_ tool: AgentToolName, _ arguments: AgentArguments, run: inout AgentRun) async throws -> Outcome {
        let outcome: Outcome
        switch tool {
        case .searchLibrary: outcome = try await search(arguments, run: &run)
        case .openItem: outcome = try await open(arguments, run: &run)
        case .listItems: outcome = try await list(arguments, run: &run)
        case .findMemories: outcome = try await findMemories(arguments, run: &run)
        case .createNote, .addToNote, .editNote, .rename, .moveNotes, .tagNotes, .moveToTrash, .changeActionItem,
            .savePerson, .saveWord, .offerToRemember:
            return Self.error("\(tool.rawValue) does not read the library")
        }
        run.read(outside: outcome.label != .firstParty)
        return outcome
    }

    // MARK: search_library

    private func search(_ arguments: AgentArguments, run: inout AgentRun) async throws -> Outcome {
        let words = (arguments.text("words") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return Self.error("words is empty") }
        var scope = scope
        if let name = arguments.text("kind") {
            guard let kind = AskScope.Kind(rawValue: name), let narrowed = scope.narrowed(to: kind) else {
                return Self.error("\(name) are outside Look In for this question")
            }
            scope = narrowed
        }
        let found = try await retriever.retrieve(
            words, scope: scope, excluding: chatID, now: now, calendar: calendar, locale: locale)
        guard !found.passages.isEmpty else { return Outcome(result: .success(AgentResults.nothing)) }
        var lines: [String] = []
        var new: [AskSourceRecord] = []
        for (passage, source) in zip(found.passages, found.sources) {
            let span = source.spanStart.flatMap { start in source.spanEnd.map { start..<max(start, $0) } }
            let (number, isNew) = run.number(for: .init(kind: source.kind, id: source.itemID, span: span))
            if isNew {
                var source = source
                source.number = number
                new.append(source)
            }
            lines.append(AgentResults.passage(number: number, source: passage.source, text: passage.text))
        }
        // An old number keeps what it was registered with: the item behind it may have changed since.
        try await store.registerAskMeetingInputs(replyID: replyID, sources: new, previousReplies: [])
        return Outcome(result: .success(lines.joined(separator: "\n")), sources: new, label: found.taint)
    }

    // MARK: open_item

    private func open(_ arguments: AgentArguments, run: inout AgentRun) async throws -> Outcome {
        guard let number = arguments.integer("item"), let item = run.source(number) else {
            return Self.error(
                "there is no item \(arguments.integer("item").map(String.init) ?? ""). Use a number from the passages or a result"
            )
        }
        let page = arguments.integer("page") ?? 1
        guard page >= 1 else { return Self.error("page starts at 1") }
        let gone = Self.error("item \(number) is gone or outside Look In for this question")
        let text: String
        let label: (Range<Int>) -> TaintLabel
        let title: String
        let date: Date?
        var generation: Int?
        switch item.kind {
        case "note":
            guard let note = try await store.noteRecord(id: item.id), !note.isTrashed,
                scope.allowsNote(inFolder: note.folderID), let stored = try await store.askNoteText(id: item.id)
            else { return gone }
            text = stored.body
            label = stored.taint(in:)
            title = note.title.flatMap { $0.isEmpty ? nil : $0 } ?? "Note"
            date = note.createdAt
        case "meeting":
            guard scope.kinds.contains(.meetings), let meeting = try await store.askMeetingTranscript(id: item.id),
                let words = AskRetriever.meetingText(meeting)
            else { return gone }
            text = words
            label = { _ in meeting.taint }
            title = meeting.title.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } ?? "Meeting"
            date = nil
            generation = meeting.redactionGeneration
        case "dictation":
            guard scope.kinds.contains(.dictations),
                let words = try await store.dictationTexts(ids: [item.id])[item.id]
            else { return gone }
            text = words
            label = { _ in .firstParty }
            title = "Dictation"
            date = nil
        case "folder":
            return Self.error("item \(number) is a folder. Call list_items with kind notes and its name")
        case "action", "person":
            return Self.error("item \(number) cannot be opened. Its row is all there is")
        default:
            return Self.error("item \(number) cannot be opened. Its passage is all there is")
        }
        let pages = AgentResults.pages(text)
        guard page <= pages.count else { return Self.error("item \(number) has \(pages.count) pages") }
        if item.kind != "dictation" {
            // Its current chunks become inputs of the reply. A note edited a moment ago has none until the index
            // catches up; its words are not read until then, so a later Delete Now cannot miss them.
            guard try await store.registerAskOpenedItem(replyID: replyID, kind: item.kind, itemID: item.id) else {
                return Self.error(
                    "item \(number) changed a moment ago and cannot be opened yet. Answer from what you have")
            }
        }
        let range = pages[page - 1]
        let words = String(decoding: Array(text.utf16)[range], as: UTF16.self)
        let taint = label(range)
        let (opened, isNew) = run.number(for: .init(kind: item.kind, id: item.id, span: range))
        var sources: [AskSourceRecord] = []
        if isNew {
            sources.append(
                AskSourceRecord(
                    number: opened, kind: item.kind, itemID: item.id, spanStart: range.lowerBound,
                    spanEnd: range.upperBound, excerpt: words, title: title, itemDate: date,
                    meetingGeneration: generation))
            try await store.registerAskMeetingInputs(replyID: replyID, sources: sources, previousReplies: [])
        }
        let source =
            "\(title)\(date.map { " · " + time.time($0, now: now) } ?? "")"
            + AskRetriever.suffix(taint)
        return Outcome(
            result: .success(AgentResults.page(page, of: pages.count, number: opened, source: source, text: words)),
            sources: sources, label: taint)
    }

    // MARK: list_items

    private func list(_ arguments: AgentArguments, run: inout AgentRun) async throws -> Outcome {
        let name = arguments.text("kind") ?? ""
        var range: DateInterval?
        if let when = arguments.text("when")?.trimmingCharacters(in: .whitespaces), !when.isEmpty {
            guard let resolved = DateResolver(calendar: calendar).resolveRange(when, now: now, preference: .recent)
            else { return Self.error("\(when) is not a time Halo can read. Try a day, a week or a month") }
            range = resolved
        }
        if name == "folders" {
            guard scope.kinds.contains(.notes) || !scope.items.isEmpty else {
                return Self.error("notes are outside Look In for this question")
            }
            let folders = try await store.folders().filter { scope.allowsNote(inFolder: $0.id) }
            let rows = folders.prefix(Self.rowLimit).map { folder in
                AgentResults.row(
                    number: run.number(for: .init(kind: "folder", id: folder.id)).number, kind: "folder",
                    title: folder.name, date: nil)
            }
            return Outcome(result: .success(rows.isEmpty ? AgentResults.nothing : rows.joined(separator: "\n")))
        }
        if name == "action items" || name == "people" {
            let folder = arguments.text("folder")?.trimmingCharacters(in: .whitespaces) ?? ""
            guard folder.isEmpty else { return Self.error("only notes are in folders") }
            return name == "people" ? try await listPeople(run: &run) : try await listActionItems(range, run: &run)
        }
        guard let kind = AskScope.Kind(rawValue: name), kind != .chats, let narrowed = scope.narrowed(to: kind) else {
            return Self.error("\(name) are outside Look In for this question")
        }
        var folderIDs: [String]? = narrowed.kinds.contains(.notes) || kind != .notes ? nil : narrowed.items.map(\.id)
        if let folder = arguments.text("folder")?.trimmingCharacters(in: .whitespaces), !folder.isEmpty {
            guard kind == .notes else { return Self.error("only notes are in folders") }
            let key = folder.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            guard
                let match = try await store.folders().first(where: {
                    $0.name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) == key
                }), narrowed.allowsNote(inFolder: match.id)
            else { return Self.error("there is no folder \(folder) inside Look In") }
            folderIDs = [match.id]
        }
        let scopeKind: SearchScope =
            switch kind {
            case .notes: .note
            case .meetings: .meeting
            case .dictations, .chats: .dictation
            }
        let rows = try await store.askItemRows(
            kind: scopeKind, folderIDs: folderIDs, range: range, limit: Self.rowLimit)
        // A title joins the prompt only once its item is an input of the reply, as `open_item` records it, so Delete
        // Now, Redact and Trash of a listed note or meeting reach an answer that repeats the title (D8). An item the
        // index has not caught up with shows its kind instead. A dictation row has no title of its own.
        var lines: [String] = []
        var labels: [TaintLabel] = []
        for row in rows {
            var title = row.title + AskRetriever.suffix(row.label)
            if row.kind == .note || row.kind == .meeting,
                try await !store.registerAskOpenedItem(replyID: replyID, kind: row.kind.rawValue, itemID: row.id)
            {
                title = row.kind == .note ? "Note" : "Meeting"
            } else {
                labels.append(row.label)
            }
            lines.append(
                AgentResults.row(
                    number: run.number(for: .init(kind: row.kind.rawValue, id: row.id)).number,
                    kind: row.kind.rawValue,
                    title: title,
                    date: row.date.map { time.time($0, now: now) }))
        }
        let label = TaintLabel.highest(labels)
        return Outcome(
            result: .success(lines.isEmpty ? AgentResults.nothing : lines.joined(separator: "\n")), label: label)
    }

    /// The action items of the meetings' summaries, newest meeting first, the suggested ones included: Ask can take one
    /// on. `range` is the meeting's time. Each row is bound to its meeting as a passage is.
    private func listActionItems(_ range: DateInterval?, run: inout AgentRun) async throws -> Outcome {
        guard scope.kinds.contains(.meetings) else {
            return Self.error("meetings are outside Look In for this question")
        }
        var lines: [String] = []
        var labels: [TaintLabel] = []
        var bound: [String: Bool] = [:]
        for item in try await store.actionItems(includingSuggested: true) where lines.count < Self.rowLimit {
            if let range, !(range.start..<range.end).contains(item.meetingDate) { continue }
            if bound[item.meetingID] == nil {
                bound[item.meetingID] = try await store.registerAskOpenedItem(
                    replyID: replyID, kind: "meeting", itemID: item.meetingID)
            }
            // A meeting that the index has not reached yet cannot be bound, so its words are not read.
            guard bound[item.meetingID] == true else { continue }
            labels.append(item.line.taint)
            let details = [
                item.line.status?.rawValue, item.line.owner.map { "owner \($0)" },
                item.line.dueDay.map { "due \($0)" },
            ].compactMap { $0 }.joined(separator: ", ")
            lines.append(
                AgentResults.row(
                    number: run.number(for: .init(kind: "action", id: item.id)).number, kind: "action item",
                    title: item.line.text + " (\(details))" + AskRetriever.suffix(item.line.taint),
                    date: time.time(item.meetingDate, now: now)))
        }
        return Outcome(
            result: .success(lines.isEmpty ? AgentResults.nothing : lines.joined(separator: "\n")),
            label: .highest(labels))
    }

    /// The people the owner added, by name. They are the owner's own words, so they mark nothing.
    private func listPeople(run: inout AgentRun) async throws -> Outcome {
        let people = try await store.ownerGraphDirectory(kind: .person, limit: Self.rowLimit).entries
        let rows = people.map { person in
            AgentResults.row(
                number: run.number(for: .init(kind: "person", id: person.id)).number, kind: "person",
                title: person.displayName, date: nil)
        }
        return Outcome(result: .success(rows.isEmpty ? AgentResults.nothing : rows.joined(separator: "\n")))
    }

    static func error(_ message: String) -> Outcome {
        Outcome(result: .failure(AgentCallError(message)))
    }
}
