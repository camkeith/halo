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
            (question, words, places) = try await Self.ask(id, version, memories)
            chosen = Self.allowed(isSame ? chosen : question.startingChoices, question)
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
        let count = question.dictationIDs.count
        let erases = chosen.contains(.dictations) && count > 0
        let current = question.alsoIn.filter { !$0.isEarlier }
        let own = question.alsoIn.filter { $0.earlier?.form == .own }
        let halo = question.alsoIn.filter { $0.earlier?.form == .halo }
        let isAll = question.memoryID == nil
        let one = question.version != nil

        let answers = question.answers(chosen)
        var intro: [String] = []
        let stillSaying = current.filter { now in own.contains { $0.kind == now.kind && $0.id == now.id } }
        if !stillSaying.isEmpty {
            intro.append(
                "\(MemoryWords.count(stillSaying.map(\.kind))) still \(stillSaying.count == 1 ? "says" : "say") it now. "
                    + "Deleting earlier text does not remove it from there.")
        }
        if question.erasesMessages {
            intro.append(
                isAll
                    ? "The whole messages where you said these will be erased, in every copy of their chats."
                    : "The whole message where you said this will be erased, in every copy of the chat.")
        }
        if answers > 0 { intro.append("\(MemoryWords.answers(answers)) will be cleared.") }

        var boxes: [MemoryForgetState.Box] = []
        if count > 0 {
            let saving = question.savingDictationIDs.count
            boxes.append(
                .init(
                    .dictations,
                    title: count == 1
                        ? "Also erase the whole dictation where you said \(isAll ? "one of them" : "it"), and its audio."
                        : "Also erase the \(count.formatted()) whole dictations where you said \(isAll ? "them" : "it"), and their audio.",
                    items: question.dictationIDs.map { .init(id: key(.dictation, $0), text: title(.dictation, $0)) },
                    blocked: saving == 0 ? nil : Self.saving(saving)))
        }
        if !own.isEmpty {
            boxes.append(
                .init(
                    .ownEarlier,
                    title: MemoryWords.ownEarlier(
                        own.compactMap { place in place.earlier.map { (place.kind, $0) } }, question.attachments),
                    items: own.map(item)
                        + question.attachments.map {
                            .init(id: $0.id, text: "\($0.isPicture ? "Picture" : "File"): \($0.name)")
                        },
                    detail: MemoryWords.named(own.flatMap { $0.earlier?.names ?? [] })))
        }
        if !halo.isEmpty {
            let count = halo.reduce(0) { $0 + ($1.earlier?.lineCount ?? 0) }
            boxes.append(
                .init(
                    .haloEarlier,
                    title: "Also remove \(count == 1 ? "1 earlier line" : "\(count.formatted()) earlier lines") "
                        + "that Halo wrote in the \(halo.count == 1 ? "summary" : "summaries") "
                        + "of \(MemoryWords.count(halo.map(\.kind))).",
                    items: halo.map(item)))
        }
        if !question.files.isEmpty {
            let files = question.files.count
            boxes.append(
                .init(
                    .files,
                    title: "Also delete the \(files == 1 ? "file" : "\(files.formatted()) files") in "
                        + "\(isAll ? "those messages" : "that message").",
                    items: question.files.map { .init(id: $0.id, text: $0.name) }))
        }

        var lines: [MemoryForgetState.Line] = []
        if erases {
            let others = question.withDictations.memories
            let learned = question.withDictations.learnedWords
            var parts: [String] = []
            // A memory has one row for each of its versions.
            var seen: Set<String> = []
            let facts = others.filter { seen.insert($0.memoryID).inserted }
            let source = count == 1 ? "that dictation" : "those dictations"
            if !facts.isEmpty {
                parts.append(
                    "\(facts.count.formatted()) other \(facts.count == 1 ? "fact" : "facts") that came only from \(source)"
                )
            }
            if !learned.isEmpty {
                parts.append(
                    "\(learned.count.formatted()) \(learned.count == 1 ? "word" : "words") "
                        + (facts.isEmpty ? "that \(source) taught Halo" : "\(count == 1 ? "it" : "they") taught Halo"))
            }
            if !parts.isEmpty {
                lines.append(
                    .init(
                        "This also forgets \(parts.joined(separator: ", and ")).",
                        items: facts.map { .init(id: $0.id, text: $0.words) }
                            + learned.enumerated().map { .init(id: "learned-\($0.offset)", text: $0.element) }))
            }
        }
        if isAll {
            lines.append(
                .init(
                    "Other notes, calls, dictations and messages that say the same or said it before stay, and Halo may answer from them."
                ))
        }
        if !own.isEmpty && !chosen.contains(.ownEarlier) || !halo.isEmpty && !chosen.contains(.haloEarlier) {
            lines.append(.init("Halo keeps the earlier text that you don’t tick, and Ask does not read it."))
        }
        let near = question.alsoIn.filter { $0.earlier?.form == .near }
        if !near.isEmpty {
            lines.append(
                .init(
                    "Earlier text of \(MemoryWords.count(near.map(\.kind))) comes close to it. "
                        + "Halo keeps that text and may answer from it.",
                    items: near.map(item)))
        }
        let kept = current.filter { !$0.isInTrash }
        if !kept.isEmpty {
            lines.append(
                .init(
                    "Also said in \(MemoryWords.count(kept.map(\.kind))). "
                        + "Halo keeps \(kept.count == 1 ? "it" : "those") and may answer from \(kept.count == 1 ? "it" : "them"). "
                        + "To remove that too, change \(kept.count == 1 ? "it" : "them") before you forget this.",
                    items: kept.map(item)))
        }
        let trashed = current.filter(\.isInTrash)
        if !trashed.isEmpty {
            lines.append(
                .init(
                    "Also in Trash: \(MemoryWords.count(trashed.map(\.kind))). "
                        + "Putting \(trashed.count == 1 ? "it" : "them") back brings the words back.",
                    items: trashed.map(item)))
        }
        if !question.similar.isEmpty {
            let count = question.similar.count
            lines.append(
                .init(
                    "Halo also remembers \(count == 1 ? "a similar sentence" : "\(count.formatted()) similar sentences"). "
                        + "\(count == 1 ? "It stays" : "They stay") until you forget \(count == 1 ? "it" : "them") too.",
                    items: question.similar.map {
                        $0.isOpen
                            ? .init(id: $0.id, text: $0.words, action: "Forget…")
                            : .init(id: $0.id, text: "Before: \($0.words)", action: "Remove…")
                    }))
        }
        lines.append(
            .init(
                isAll
                    ? "Halo finds answers that used these memories or repeat their words. "
                        + "It can miss one that says it in other words."
                    : "Halo finds answers that used this memory or repeat its words. "
                        + "It can miss one that says it in other words."))
        lines.append(
            .init(
                "Backups and exports made before now can still hold \(isAll ? "them" : "it"), "
                    + "and restoring a backup brings \(isAll ? "them" : "it") back."
            ))
        lines.append(.init("This cannot be undone."))
        return MemoryForgetState(
            title: isAll ? "Forget all memories?" : one ? "Remove “\(words)”?" : "Forget “\(words)”?",
            intro: intro, boxes: boxes, lines: lines, confirm: one ? "Remove" : "Forget", problem: problem)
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
