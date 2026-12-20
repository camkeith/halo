import Foundation
import HaloCore
import HaloData
import HaloUI
import SwiftUI

/// The Memory section (add-agent-memory D6, D7): the list as the library holds it, and every change the owner makes to
/// a memory, each with its Undo. Forget is the one change without Undo.
@MainActor @Observable
final class MemoryModel {
    /// Whether answers read Memory now.
    enum Use: Sendable { case on, off, modelNotPassed }

    struct Host {
        var use: @MainActor () -> Use = { .on }
        var turnOn: @MainActor () -> Void = {}
        var post: @MainActor (NoticeCenter.FeatureToast) -> Void = { _ in }
        var retire: @MainActor (_ key: String) -> Void = { _ in }
        /// Forget, dropping the app's own copies when it commits. False while the disk is not clean yet.
        var forget: @MainActor (MemoryForgetQuestion, _ chosen: Set<MemoryForgetState.Choice>) async throws -> Bool
        /// Opens a sheet over the main window. Its builder gets the way to close it. False when another sheet is open.
        var present: @MainActor (@escaping (@escaping @MainActor () -> Void) -> AnyView) -> Bool = { _ in true }
    }

    static let toast = "memory.saved"
    static let nothingForgotten = "Nothing was forgotten. Finish what is open, then try again."

    let store: LocalStore
    let library: LibraryWindowModel
    @ObservationIgnored var host: Host
    private(set) var load = MemoryListState.Load.loading
    private(set) var list = MemoryList(versions: [])
    var showsPast = false
    var selection: String?
    @ObservationIgnored private var reading: Task<Void, Never>?

    init(store: LocalStore, library: LibraryWindowModel, host: Host) {
        self.store = store
        self.library = library
        self.host = host
    }

    isolated deinit { reading?.cancel() }

    /// Follows the library from the first time Memory is shown.
    func open() {
        guard reading == nil else { return }
        load = .loading
        reading = Task { [weak self, store] in
            do {
                for try await list in try await store.observeMemories() {
                    self?.list = list
                    self?.load = .ready
                }
            } catch {
                guard !Task.isCancelled else { return }
                HaloLog.store.notice("memory load failed reason=\(DictationHistory.reason(error), privacy: .public)")
                self?.load = .failed
                self?.reading = nil
            }
        }
    }

    // MARK: The list

    private var words: MemoryWords { MemoryWords(now: library.clockNow) }

    /// One row a memory: its current version, or the last one it had.
    private var rows: (open: [MemoryVersion], past: [MemoryVersion]) {
        let open = list.versions.filter(\.isOpen)
        var seen = Set(open.map(\.memoryID))
        return (open, list.versions.filter { seen.insert($0.memoryID).inserted })
    }

    func version(_ id: String) -> MemoryVersion? {
        let rows = rows
        return rows.open.first { $0.memoryID == id } ?? rows.past.first { $0.memoryID == id }
    }

    /// The list for the window's query. Every word of it must be in the sentence.
    func state(query: String) -> MemoryListState {
        let terms = query.split(whereSeparator: \.isWhitespace)
        let (open, past) = rows
        func group(_ title: String, _ versions: [MemoryVersion]) -> MemoryListState.Group? {
            let found = versions.filter { version in
                terms.allSatisfy { version.words.localizedStandardContains($0) }
            }
            return found.isEmpty ? nil : .init(title: title, rows: found.map(row))
        }
        var notices: [MemoryListState.Notice] = []
        switch host.use() {
        case .on: break
        case .off: notices.append(.init("Use memory is off. Ask saves nothing and reads nothing here.", turnsOn: true))
        case .modelNotPassed:
            notices.append(.init("Answers do not use Memory with this model. It has not passed Halo’s test for it."))
        }
        if open.count >= MemoryLimits.open {
            notices.append(
                .init(
                    "Memory is full. It holds \(MemoryLimits.open.formatted()) sentences. Forget one to save another."))
        }
        return MemoryListState(
            load: load,
            groups: [
                group(AskMemoryCard.Kind.howHaloAnswers.rawValue, open.filter { $0.kind == .preference }),
                group("Facts", open.filter { $0.kind == .fact }),
                showsPast ? group("No longer true", past) : nil,
            ].compactMap { $0 },
            notices: notices, hasMemories: !list.versions.isEmpty, showsPast: showsPast, isSearching: !terms.isEmpty)
    }

    private func row(_ version: MemoryVersion) -> MemoryListState.Row {
        MemoryListState.Row(
            id: version.memoryID, words: version.words, line: words.line(version),
            note: MemoryWords.note(version, changedNotes: list.changedNotes),
            isGrey: !version.isOpen || !version.isUsable, isPast: !version.isOpen)
    }

    /// "12 memories", or while a query is active "2 results".
    static func subtitle(_ state: MemoryListState) -> String {
        let count = state.groups.map(\.rows.count).reduce(0, +)
        guard state.load == .ready, count > 0 || state.isSearching else { return "" }
        guard state.isSearching else { return MemoryWords.memories(count) }
        return count == 0 ? "No matches" : count == 1 ? "1 result" : "\(count.formatted()) results"
    }

    var listActions: MemoryListActions {
        var actions = MemoryListActions()
        actions.open = { [weak self] in self?.library.state.open(.memory($0)) }
        actions.edit = { [weak self] in self?.edit($0) }
        actions.end = { [weak self] in self?.end($0) }
        actions.forget = { [weak self] in self?.forget($0) }
        actions.newMemory = { [weak self] in self?.newMemory() }
        actions.forgetAll = { [weak self] in self?.forget(nil) }
        actions.showPast = { [weak self] in self?.showsPast = $0 }
        actions.turnOn = { [weak self] in self?.host.turnOn() }
        actions.tryAgain = { [weak self] in self?.open() }
        return actions
    }

    // MARK: Changes

    /// New Memory: the owner's own words, as a fact or as how Halo answers.
    func newMemory() {
        present(.new, title: "New Memory", kind: .fact)
    }

    /// Remember… on chosen words, and Edit… on a card.
    func remember(_ request: MemoryRequest) {
        present(request, title: "Remember", kind: nil)
    }

    private func present(_ request: MemoryRequest, title: String, kind: AskMemoryCard.Kind?) {
        let saved = Box<(id: String, close: MemoryVersion)?>(nil)
        _ = host.present { [weak self, store] close in
            AnyView(
                MemoryEditorSheet(
                    title: title, input: request.input, caption: request.caption, reason: request.why, kind: kind,
                    save: { [weak self] input, kind in
                        guard let self else { return .saved }
                        do {
                            let kind = kind?.memoryKind ?? request.kind
                            let result = try await request.save(input, as: kind, in: store)
                            posted(result, kind: kind)
                            guard case .saved(let id, _) = result, let old = try? await store.closestMemory(to: id)
                            else { return .saved }
                            saved.value = (id, old)
                            return .asksReplace(old.words)
                        } catch {
                            return .problem(AskMemory.reason(error))
                        }
                    },
                    replace: { [weak self] in
                        guard let pair = saved.value else { return }
                        await self?.replace(pair.close, with: pair.id)
                    },
                    keepBoth: { [weak self] in
                        guard let pair = saved.value else { return }
                        try? await self?.store.answerReplace(id: pair.id)
                    },
                    close: close
                )
                .closesWhenForgotten({ saved.value?.close.memoryID }, in: store, close: close))
        }
    }

    private func posted(_ result: MemorySaveResult, kind: MemoryKind) {
        switch result {
        case .alreadySaved: host.post(.init(key: Self.toast, title: AskMemory.alreadySaved))
        case .saved(_, let changeSetID):
            changed(changeSetID, name: "Save to Memory", says: AskMemory.savedLine(kind))
        }
    }

    /// Ends the old one where the new one starts, so only the new one answers from then on (D3).
    func replace(_ old: MemoryVersion, with id: String) async {
        do {
            changed(try await AskMemory.replace(old, with: id, in: store), name: "Replace Memory", says: "Replaced.")
        } catch {
            host.post(.init(key: Self.toast, title: AskMemory.notChanged(error), role: .warning))
        }
    }

    func edit(_ id: String) {
        guard let old = version(id), old.isOpen else { return }
        let canChoose = old.made != .taken && old.taint == .firstParty
        _ = host.present { [weak self, store] close in
            AnyView(
                MemoryEditorSheet(
                    title: "Edit Memory",
                    // The store keeps the lowest trust of the old words, so these marks only cover what is put in now.
                    input: AskInput(old.words, origins: [AskInputSpan(0..<old.words.utf16.count, .typed)]),
                    caption: canChoose
                        ? "Halo keeps the old sentence in this memory’s history."
                        : "Halo keeps this as a fact, and the old sentence in this memory’s history.",
                    reason: { MemoryRequest.why($0, isOwnSource: canChoose) },
                    kind: canChoose ? old.kind.title : nil,
                    save: { [weak self] input, kind in
                        let input = input.trimmed
                        let kind = kind?.memoryKind ?? old.kind
                        guard let self else { return .saved }
                        if input.text != old.words { return .asksChange }
                        guard kind != old.kind else { return .saved }
                        let problem = await change("Change Memory", says: AskMemory.savedLine(kind)) { store in
                            try await store.setMemoryKind(version: old.id, kind, at: .now)
                        }
                        return problem.map(MemorySaveStep.problem) ?? .saved
                    },
                    change: { [weak self] input, kind, answer in
                        let input = input.trimmed
                        return await self?.change("Edit Memory", says: "Changed.") { store in
                            switch answer {
                            case .wrong:
                                try await store.correctMemory(
                                    version: old.id, to: input.text, kind: kind?.memoryKind, marks: input.origins,
                                    at: .now)
                            case .changed(let day):
                                try await store.changeMemory(
                                    version: old.id, to: input.text, kind: kind?.memoryKind, marks: input.origins,
                                    on: day.map { MemoryDate($0) }, at: .now)
                            }
                        }
                    },
                    close: close
                )
                .closesWhenForgotten({ id }, in: store, close: close))
        }
    }

    func end(_ id: String) {
        guard let old = version(id), old.isOpen else { return }
        _ = host.present { [weak self, store] close in
            AnyView(
                MemoryEndSheet(
                    words: old.words,
                    save: { day in
                        await self?.change("No Longer True", says: "No longer true.") { store in
                            let now = Date()
                            return try await store.endMemory(
                                version: old.id, on: day.map { MemoryDate($0) } ?? MemoryDate(now, .by), at: now)
                        }
                    }, close: close
                )
                .closesWhenForgotten({ id }, in: store, close: close))
        }
    }

    /// Keep: the memory stays when its source is deleted.
    func keep(_ id: String) async {
        do {
            try await store.keepMemories(ids: [id], at: .now)
            host.post(
                .init(
                    key: Self.toast, title: "Kept, also when its source is deleted.",
                    primary: .init("Undo", hint: "Halo forgets it with its source again.") { [weak self, store] in
                        Task {
                            do {
                                try await store.unkeepMemories(ids: [id])
                            } catch {
                                self?.host.post(
                                    .init(key: Self.toast, title: "Not undone. Its source is gone.", role: .warning))
                            }
                        }
                        return true
                    }))
        } catch {
            host.post(.init(key: Self.toast, title: AskMemory.notChanged(error), role: .warning))
        }
    }

    /// Runs one change with Undo. Says why nothing was changed, or nil when it was.
    private func change(
        _ name: String, says: String, _ change: @escaping @Sendable (LocalStore) async throws -> String
    ) async -> String? {
        do {
            changed(try await change(store), name: name, says: says)
            return nil
        } catch {
            return AskMemory.notChanged(error)
        }
    }

    private func changed(_ changeSetID: String, name: String, says: String) {
        let undo = library.registerMemoryUndo(changeSetID: changeSetID, name: name) { [weak self] in
            self?.host.retire(Self.toast)
        }
        host.post(
            .init(
                key: Self.toast, title: says,
                primary: .init("Undo", hint: "Takes this change back.") {
                    undo()
                    return true
                }))
    }

    // MARK: Forget

    /// Asks once, with everything that will happen. A nil id is Forget All Memories.
    func forget(_ id: String?, version: String? = nil) {
        let search = MemoryForgetSearch { try await MemoryForgetModel(id: id, version: version, memories: self) }
        Task {
            await search.waitAMoment()
            if let error = search.error { return notForgotten(error) }
            let isShown = host.present { close in
                AnyView(MemoryForgetSearchRoot(search: search, failed: { self.notForgotten($0) }, close: close))
            }
            guard !isShown else { return }
            // Another sheet opened while Halo looked.
            search.cancel()
            host.post(.init(key: Self.toast, title: Self.nothingForgotten, role: .warning))
        }
    }

    private func notForgotten(_ error: any Error) {
        host.post(.init(key: Self.toast, title: AskMemory.notForgotten(error), role: .warning))
    }

    /// Forget committed.
    func forgotten(_ question: MemoryForgetQuestion, isClean: Bool) {
        host.post(
            .init(
                key: Self.toast,
                title: isClean ? "Forgotten." : "Forgotten. Halo is still removing the last traces from disk."))
        guard question.version == nil else { return }
        library.state.path.removeAll { route in
            guard case .memory(let id) = route else { return false }
            return question.memoryID == nil || question.memoryID == id
        }
    }

    // MARK: Places

    /// An item or a message that holds a memory's words, as the page and the Forget question name it.
    struct Place {
        let title: String
        let symbol: String
        /// Nil when it is gone or in Trash.
        let route: LibraryRoute?
    }

    /// Names each of these, by kind and id.
    func places(_ refs: [(kind: MemorySource.Kind, id: String)]) async -> [String: Place] {
        let chats =
            (try? await store.memoryChats(of: refs.filter { $0.kind == .ask }.map(\.id))) ?? [:]
        var places: [String: Place] = [:]
        for ref in refs {
            let kind: ItemKind? =
                switch ref.kind {
                case .note: .note
                case .meeting: .meeting
                case .dictation: .dictation
                case .ask: .chat
                case .typed, .kept: nil
                }
            guard let kind else { continue }
            let id = ref.kind == .ask ? chats[ref.id]?.id : ref.id
            let item = id.flatMap { library.state.item(kind, $0) }
            let trashed = library.state.trash.first { $0.kind == kind && $0.id == id }
            let title = chats[ref.id]?.title ?? item.map { $0.preview ?? $0.title } ?? trashed?.title
            places[Self.key(ref.kind, ref.id)] = Place(
                title: title.flatMap { $0.isEmpty ? nil : $0 } ?? "This \(MemoryWords.noun(ref.kind)) was deleted",
                symbol: kind.section.systemImage,
                route: trashed == nil && (item != nil || chats[ref.id] != nil) ? id.map { .item(kind, $0) } : nil)
        }
        return places
    }

    static func key(_ kind: MemorySource.Kind, _ id: String) -> String { "\(kind.rawValue):\(id)" }

    typealias Detail = (state: MemoryDetailState, routes: [String: LibraryRoute])

    /// What a page is read again for, beside what the library holds: the list, and the rows that name and open its items.
    struct PageKey: Equatable {
        let list: MemoryList
        let snapshot: LibrarySnapshot
        let trash: [LibraryTrashItem]
    }

    /// Nil while the list cannot be read.
    var pageKey: PageKey? {
        load == .ready ? PageKey(list: list, snapshot: library.state.snapshot, trash: library.state.trash) : nil
    }

    /// The page of one memory, now and after each change to an item that says it or that it came from. A burst of changes
    /// is read at most twice a second.
    func follow(_ id: String, _ show: (Detail?) -> Void) async throws {
        for try await _ in try await store.observeMemoryPlaces() {
            show(try await detail(id))
            try await Task.sleep(for: .milliseconds(500))
        }
    }

    /// The page of one memory. Nil when the library has no such memory.
    func detail(_ id: String) async throws -> Detail? {
        let history = try await store.memoryHistory(id: id)
        guard let shown = history.first(where: \.isOpen) ?? history.first(where: { $0.expiredAt == nil }) else {
            return nil
        }
        let also = try await store.memoryPlaces(id: id)
            .filter { place in !shown.sources.contains { $0.kind == place.kind && $0.id == place.id } }
        let places = await places(
            shown.sources.compactMap { source in source.id.map { (source.kind, $0) } } + also.map { ($0.kind, $0.id) })
        let words = words
        let sources = shown.sources.enumerated().map { index, source -> MemoryDetailState.Place in
            let day = words.day(source.observedAt)
            switch source.kind {
            case .typed:
                return .init(id: "\(index)", symbol: "keyboard", title: "You wrote it", line: day, canOpen: false)
            case .kept:
                return .init(id: "\(index)", symbol: "pin", title: "Kept by you", line: day, canOpen: false)
            case .note, .meeting, .dictation, .ask:
                let key = Self.key(source.kind, source.id ?? "")
                let noun = MemoryWords.noun(source.kind)
                return .init(
                    id: key, symbol: places[key]?.symbol ?? "doc.text",
                    title: places[key]?.title ?? "This \(noun) was deleted",
                    line: "\(noun.capitalized), \(day)" + (source.isInTrash ? ", in Trash" : ""),
                    canOpen: places[key]?.route != nil && !source.isInTrash)
            }
        }
        // One row for the same words, which Remove This Version erases together.
        var seen: Set<String> = [shown.words]
        let earlier = (history.filter { $0.expiredAt == nil } + history.filter { $0.expiredAt != nil })
            .filter { seen.insert($0.words).inserted }
        return (
            MemoryDetailState(
                words: shown.words, kind: shown.kind.title.rawValue, dates: words.dates(shown),
                notes: [MemoryWords.note(shown, changedNotes: list.changedNotes)].compactMap { $0 },
                goesWith: MemoryWords.goesWith(shown), isPast: !shown.isOpen, sources: sources,
                alsoIn: also.map { place in
                    let key = Self.key(place.kind, place.id)
                    return .init(
                        id: key, symbol: places[key]?.symbol ?? "doc.text",
                        title: places[key]?.title ?? MemoryWords.noun(place.kind).capitalized,
                        line: MemoryWords.noun(place.kind).capitalized + (place.isInTrash ? ", in Trash" : ""),
                        canOpen: places[key]?.route != nil && !place.isInTrash)
                },
                earlier: earlier.map { .init(id: $0.id, words: $0.words, line: words.earlier($0)) }),
            places.compactMapValues(\.route)
        )
    }
}

/// A value that two steps of one sheet share.
@MainActor private final class Box<Value> {
    var value: Value
    init(_ value: Value) { self.value = value }
}
