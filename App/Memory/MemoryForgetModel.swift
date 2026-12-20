import HaloData
import HaloUI
import SwiftUI

/// The one question before Forget, Remove This Version and Forget All Memories (add-agent-memory D6).
@MainActor @Observable
final class MemoryForgetModel {
    private let memories: MemoryModel
    var store: LocalStore { memories.store }
    private(set) var question: MemoryForgetQuestion
    /// What the title names, and the places with their names and where Open goes.
    private var words: String
    private var places: [String: MemoryModel.Place]
    /// What goes with it. The owner's own text and files start unticked (D6).
    var chosen: Set<MemoryForgetState.Choice>
    private(set) var isBusy = false
    private(set) var problem: String?
    /// Nothing is left to ask about.
    private var isGone = false

    init(id: String?, version: String?, memories: MemoryModel) async throws {
        self.memories = memories
        let asked = try await Self.ask(id, version, memories)
        (question, words, places) = asked
        chosen = Self.allowed(asked.0.startingChoices, asked.0)
    }

    /// A dictation that is still being saved cannot go yet.
    private static func allowed(
        _ chosen: Set<MemoryForgetState.Choice>, _ question: MemoryForgetQuestion
    ) -> Set<MemoryForgetState.Choice> {
        question.savingDictationIDs.isEmpty ? chosen : chosen.subtracting([.dictations])
    }

    private static func ask(_ id: String?, _ version: String?, _ memories: MemoryModel) async throws -> (
        MemoryForgetQuestion, String, [String: MemoryModel.Place]
    ) {
        let question = try await memories.store.memoryForgetQuestion(id: id, version: version)
        var words = ""
        if let id {
            let history = try await memories.store.memoryHistory(id: id)
            guard
                let shown = version.map({ v in history.first { $0.id == v } }) ?? memories.version(id) ?? history.first
            else { throw MemoryError.notFound }
            words = shown.words
        }
        let refs = question.alsoIn.map { ($0.kind, $0.id) } + question.dictationIDs.map { (.dictation, $0) }
        return (question, words, await memories.places(refs))
    }

    /// The same question again, for another memory or after the library changed.
    private func ask(_ id: String?, version: String?, problem: String? = nil) async {
        isBusy = true
        defer { isBusy = false }
        do {
            let isSame = question.memoryID == id
            let before = state.boxes
            (question, words, places) = try await Self.ask(id, version, memories)
            // A tick counts only for the box as it was read. One that is new or says something else starts unticked.
            let after = state.boxes
            chosen = Self.allowed(
                isSame
                    ? chosen.filter { choice in after.contains { $0.choice == choice && before.contains($0) } }
                    : question.startingChoices, question)
            self.problem = problem
        } catch {
            isGone = (error as? MemoryError) == .notFound
            self.problem = AskMemory.notForgotten(error)
        }
    }

    /// After words were erased somewhere else: the question again, as it is now. True when the sheet should close.
    func askAgain() async -> Bool {
        guard !isBusy else { return false }
        await ask(question.memoryID, version: question.version)
        return isGone
    }

    /// Open on a place, or Forget… on another memory. True when the sheet should close.
    func open(_ item: String) async -> Bool {
        if let similar = question.similar.first(where: { $0.id == item }) {
            await ask(similar.memoryID, version: similar.isOpen ? nil : similar.id)
            return false
        }
        guard let route = places[item]?.route else { return false }
        memories.library.state.open(route)
        return true
    }

    /// True when it is forgotten.
    func confirm() async -> Bool {
        isBusy = true
        problem = nil
        do {
            let isClean = try await memories.host.forget(question, chosen)
            memories.forgotten(question, isClean: isClean)
            return true
        } catch MemoryError.changed {
            await ask(
                question.memoryID, version: question.version, problem: "This changed while you read it. Check it again."
            )
            return isGone
        } catch {
            problem = AskMemory.notForgotten(error)
            isBusy = false
        }
        return false
    }

    var state: MemoryForgetState {
        let isAll = question.memoryID == nil
        let one = question.version != nil
        let it = isAll ? "them" : "it"
        return MemoryForgetState(
            title: isAll ? "Forget all memories?" : one ? "Remove “\(words)”?" : "Forget “\(words)”?",
            goes: goes(isAll), boxes: boxes(isAll), stays: stays(isAll),
            end: "This can’t be undone. Earlier backups, exports and answers in other words can still hold \(it).",
            confirm: one ? "Remove" : "Forget", problem: problem)
    }

    private func goes(_ isAll: Bool) -> [MemoryForgetState.Line] {
        let answers = question.answers(chosen)
        var lines: [MemoryForgetState.Line] = []
        if let messages = MemoryWords.messages(question.messages, isAll: isAll) { lines.append(.init(messages)) }
        if answers > 0 { lines.append(.init("\(MemoryWords.answers(answers)) will be cleared.")) }
        let earlier = question.sentences.filter { $0.words != words }
        if !isAll, question.version == nil, !earlier.isEmpty {
            lines.append(
                .init(
                    "\(earlier.count == 1 ? "1 earlier version" : "\(earlier.count.formatted()) earlier versions") "
                        + "of this memory.", items: earlier.map { .init(id: $0.id, text: $0.words) }))
        }
        return lines
    }

    private func boxes(_ isAll: Bool) -> [MemoryForgetState.Box] {
        let own = question.alsoIn.filter { $0.earlier?.form == .own }
        let halo = question.alsoIn.filter { $0.earlier?.form == .halo }
        var boxes: [MemoryForgetState.Box] = []
        if !question.dictationIDs.isEmpty { boxes.append(dictations(isAll)) }
        if !own.isEmpty {
            let stillSaying = question.alsoIn.filter { now in
                !now.isEarlier && own.contains { $0.kind == now.kind && $0.id == now.id }
            }
            let now =
                stillSaying.isEmpty
                ? nil
                : "\(MemoryWords.count(stillSaying.map(\.kind))) still \(stillSaying.count == 1 ? "says" : "say") it now."
            boxes.append(
                .init(
                    .ownEarlier,
                    title: MemoryWords.ownEarlier(
                        own.compactMap { place in place.earlier.map { (place.kind, $0) } }, question.attachments),
                    items: own.map(item)
                        + question.attachments.map {
                            .init(id: $0.id, text: "\($0.isPicture ? "Picture" : "File"): \($0.name)")
                        },
                    detail: Self.sentences([
                        MemoryWords.named(
                            own.flatMap { $0.earlier?.names ?? [] },
                            of: own.reduce(0) { $0 + ($1.earlier?.versions.count ?? 0) }), now,
                    ])))
        }
        if !halo.isEmpty {
            let earlier = halo.compactMap(\.earlier)
            let keepsLines = earlier.contains { $0.lineCount > $0.removedLineCount }
            boxes.append(
                .init(
                    .haloEarlier, title: MemoryWords.haloEarlier(earlier), items: halo.map(item),
                    detail: keepsLines ? "Your words stay. Only Undo back to Halo’s sentence goes." : nil))
        }
        if !question.files.isEmpty {
            let pasted = question.files.count(where: \.isPasted)
            let (title, detail) = MemoryWords.files(
                question.files.count - pasted, pasted: pasted,
                in: question.messages.count == 0
                    ? "already forgotten messages"
                    : isAll || question.messages.count > 1 ? "those messages" : "that message",
                areOnlyHere: question.filesAreOnlyHere)
            boxes.append(
                .init(
                    .files, title: title, items: question.files.map { .init(id: $0.id, text: $0.name) },
                    detail: detail))
        }
        return boxes
    }

    /// What goes with the dictations is said here, because it stays when they do.
    private func dictations(_ isAll: Bool) -> MemoryForgetState.Box {
        let count = question.dictationIDs.count
        let (it, they) = count == 1 ? ("it", "it") : ("them", "they")
        let learned = question.withDictations.learnedWords
        // A memory has one row for each of its versions.
        var seen: Set<String> = []
        let facts = question.withDictations.memories.filter { seen.insert($0.memoryID).inserted }
        var parts: [String] = []
        if !question.dictationsAreOnlyRequests { parts.append("everything else you said in \(it)") }
        if !facts.isEmpty {
            parts.append(
                "\(facts.count.formatted()) other \(facts.count == 1 ? "fact" : "facts") that came only from \(it)")
        }
        if !learned.isEmpty {
            parts.append("\(learned.count.formatted()) \(learned.count == 1 ? "word" : "words") \(they) taught Halo")
        }
        let saving = question.savingDictationIDs.count
        return .init(
            .dictations,
            title: count == 1
                ? "The dictation where you said \(isAll ? "one of them" : "it"), with its audio."
                : "The \(count.formatted()) dictations where you said \(isAll ? "them" : "it"), with their audio.",
            items: question.dictationIDs.map { .init(id: key(.dictation, $0), text: title(.dictation, $0)) }
                + facts.map { .init(id: $0.id, text: "Fact: \($0.words)") }
                + learned.enumerated().map { .init(id: "learned-\($0.offset)", text: "Word: \($0.element)") },
            detail: parts.isEmpty ? nil : "This also deletes \(parts.formatted(.list(type: .and))).",
            blocked: saving == 0 ? nil : Self.saving(saving))
    }

    /// What Halo may still answer from comes first.
    private func stays(_ isAll: Bool) -> [MemoryForgetState.Line] {
        func places(_ isShown: (MemoryForgetQuestion.Place) -> Bool) -> [MemoryForgetQuestion.Place] {
            question.alsoIn.filter(isShown)
        }
        var lines: [MemoryForgetState.Line] = []
        if isAll {
            lines.append(
                .init(
                    "Notes, calls, dictations and messages that say the same, or said it before. "
                        + "Halo may answer from them."))
        }
        let kept = places { !$0.isEarlier && !$0.isInTrash }
        if !kept.isEmpty {
            let (says, them) = kept.count == 1 ? ("says", "it") : ("say", "them")
            lines.append(
                .init(
                    "\(MemoryWords.count(kept.map(\.kind))) \(says) it too. Halo may answer from \(them), "
                        + "so change or delete \(them) first if you don’t want that.", items: kept.map(item)))
        }
        if !question.dictationIDs.isEmpty, !chosen.contains(.dictations) {
            lines.append(
                .init(
                    question.dictationIDs.count == 1
                        ? "The dictation you don’t tick. Halo may answer from it."
                        : "The dictations you don’t tick. Halo may answer from them."))
        }
        let near = places { $0.earlier?.form == .near }
        if !near.isEmpty {
            lines.append(
                .init(
                    "Earlier text of \(MemoryWords.count(near.map(\.kind))) that comes close. Halo may answer from it.",
                    items: near.map(item)))
        }
        if !question.similar.isEmpty {
            let count = question.similar.count
            lines.append(
                .init(
                    count == 1 ? "A similar memory." : "\(count.formatted()) similar memories.",
                    items: question.similar.map {
                        $0.isOpen
                            ? .init(id: $0.id, text: $0.words, action: "Forget…")
                            : .init(id: $0.id, text: "Before: \($0.words)", action: "Remove…")
                    }))
        }
        let trashed = places { !$0.isEarlier && $0.isInTrash }
        if !trashed.isEmpty {
            lines.append(
                .init(
                    "\(MemoryWords.count(trashed.map(\.kind))) in Trash. Putting \(trashed.count == 1 ? "it" : "them") back "
                        + "brings the words back.", items: trashed.map(item)))
        }
        let unticked = places {
            $0.earlier?.form == .own && !chosen.contains(.ownEarlier)
                || $0.earlier?.form == .halo && !chosen.contains(.haloEarlier)
        }
        if !unticked.isEmpty { lines.append(.init("The earlier text you don’t tick. Ask does not read it.")) }
        if !question.files.isEmpty, !chosen.contains(.files) {
            lines.append(
                .init(
                    question.files.count == 1
                        ? "The file you don’t tick. It stays in its chat."
                        : "The files you don’t tick. They stay in their chat."))
        }
        return lines
    }

    private static func sentences(_ parts: [String?]) -> String? {
        let said = parts.compactMap(\.self)
        return said.isEmpty ? nil : said.joined(separator: " ")
    }

    static func saving(_ count: Int) -> String {
        "\(count == 1 ? "This dictation is" : "\(count.formatted()) dictations are") still being saved. "
            + "Try again in a moment, or keep \(count == 1 ? "it" : "them") and forget the rest. "
            + "If this stays, reopen Halo."
    }

    private func key(_ kind: MemorySource.Kind, _ id: String) -> String { MemoryModel.key(kind, id) }

    private func title(_ kind: MemorySource.Kind, _ id: String) -> String {
        places[key(kind, id)]?.title ?? MemoryWords.noun(kind).capitalized
    }

    private func item(_ place: MemoryForgetQuestion.Place) -> MemoryForgetState.Line.Item {
        .init(
            id: key(place.kind, place.id),
            text: "\(MemoryWords.noun(place.kind).capitalized): \(title(place.kind, place.id))",
            action: places[key(place.kind, place.id)]?.route == nil || place.isInTrash ? nil : "Open")
    }
}

/// Finds the question. It reads every earlier version, which takes seconds in a large library, so the sheet opens after a
/// moment and shows that Halo is looking. The reading is not on the main thread.
@MainActor @Observable
final class MemoryForgetSearch {
    private(set) var model: MemoryForgetModel?
    private(set) var error: (any Error)?
    private let pause = Task { try? await Task.sleep(for: .milliseconds(300)) }
    private var task: Task<Void, Never>?

    init(_ find: @escaping @MainActor () async throws -> MemoryForgetModel) {
        task = Task {
            do { model = try await find() } catch { self.error = error }
            pause.cancel()
        }
    }

    /// Until it is found, and at most 300 ms.
    func waitAMoment() async { await pause.value }

    func cancel() { task?.cancel() }
}

struct MemoryForgetSearchRoot: View {
    let search: MemoryForgetSearch
    var failed: @MainActor (any Error) -> Void = { _ in }
    let close: @MainActor () -> Void

    var body: some View {
        if let model = search.model {
            MemoryForgetRoot(model: model, close: close)
        } else {
            MemoryForgetSearchingView {
                search.cancel()
                close()
            }
            .onChange(of: search.error != nil, initial: true) {
                guard let error = search.error, !(error is CancellationError) else { return }
                failed(error)
                close()
            }
        }
    }
}

struct MemoryForgetRoot: View {
    let model: MemoryForgetModel
    var shown: Set<String> = []
    let close: @MainActor () -> Void

    var body: some View {
        @Bindable var model = model
        MemoryForgetSheet(
            state: model.state, chosen: $model.chosen, isBusy: model.isBusy, shown: shown,
            open: { item in Task { if await model.open(item) { close() } } }, cancel: close,
            confirm: { Task { if await model.confirm() { close() } } }
        )
        .task {
            await followErasedWords(in: model.store) {
                if await model.askAgain(), !Task.isCancelled { close() }
            }
        }
    }
}

/// The Memory section over the live model.
struct MemorySectionRoot: View {
    let model: MemoryModel

    var body: some View {
        @Bindable var model = model
        let query = model.library.state.lens.query
        let state = model.state(query: query)
        MemoryListView(state: state, selection: $model.selection, actions: model.listActions)
            .task { model.open() }
            .onChange(of: MemoryModel.subtitle(state), initial: true) { _, subtitle in
                if state.isSearching {
                    model.library.state.ownerSearchSubtitles[.memory] = subtitle
                } else {
                    model.library.state.ownerSubtitles[.memory] = subtitle
                }
            }
    }
}

/// One memory's page. It reads again when the list changes, and leaves the stack when the memory is gone.
struct MemoryItemRoot: View {
    let model: MemoryModel
    let id: String
    @State private var shown: MemoryModel.Detail?

    private func actions(_ routes: [String: LibraryRoute]) -> MemoryDetailActions {
        var actions = MemoryDetailActions()
        actions.edit = { model.edit(id) }
        actions.end = { model.end(id) }
        actions.forget = { model.forget(id) }
        actions.keep = { Task { await model.keep(id) } }
        actions.open = { place in routes[place].map { model.library.state.open($0) } }
        actions.removeVersion = { model.forget(id, version: $0) }
        return actions
    }

    var body: some View {
        Group {
            if let shown {
                MemoryDetailView(
                    state: shown.state,
                    actions: actions(shown.routes))
            } else {
                ScrollView { Color.clear.frame(height: 1) }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
            }
        }
        .navigationTitle(LibrarySection.memory.title)
        .task { model.open() }
        .task(id: model.pageKey) {
            guard model.load == .ready else { return }
            do {
                try await model.follow(id) { page in
                    shown = page
                    if page == nil { model.library.state.path.removeAll { $0 == .memory(id) } }
                }
            } catch {
                // A library that closes ends the reading without news for anybody.
                guard !Task.isCancelled, (error as? StoreError) != .notOpen else { return }
                model.host.post(
                    .init(key: MemoryModel.toast, title: "Halo can’t read this memory right now.", role: .warning))
            }
        }
    }
}
