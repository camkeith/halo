import Foundation
import HaloCore
import Observation
import Synchronization
import Testing

@testable import Halo
@testable import HaloData

/// Ask's prompts start from what an earlier one left in the model service, and text that was removed is gone from there
/// at once (speed-up-answers D6). The service here keeps prompts by its real rules (`PromptReuse`).
@Suite(.timeLimit(.minutes(2))) struct AskPromptReuseTests {
    private static let secret = "secretcanary"
    private static let excerpt = "webexcerptcanary"
    private let date = Date(timeIntervalSince1970: 1_798_194_600)

    // MARK: Reuse is on

    /// The first two questions show what they share, and the third starts there. It also fails when asking or answering
    /// raises the count, because then no question would ever reuse anything.
    @Test func aThirdQuestionStartsFromWhatTheFirstTwoShared() async throws {
        let rig = try await Rig()
        defer { rig.remove() }
        let runner = rig.runner()
        for question in ["What about plum?", "And when?", "And where?"] { try await rig.ask(question, on: runner) }
        #expect(await rig.service.requests.map(\.removals) == Array(repeating: rig.removed.count, count: 3))
        let starts = await rig.service.starts
        #expect(starts.count == 3 && starts.last??.isEmpty == false)
    }

    /// Loading the model early asks for no text, so it says nothing about removals either.
    @Test func anEarlyLoadCarriesNoCount() async throws {
        let rig = try await Rig()
        defer { rig.remove() }
        await rig.runner().loadEarly(rig.model)
        #expect(await rig.service.requests.map(\.removals) == [nil])
    }

    // MARK: Removals

    enum Removal: CaseIterable { case trash, erase, eraseAll, edit, rename, undo }

    /// No further question is needed: the signal alone empties the service. Which text went does not matter.
    @Test(arguments: Removal.allCases) func aRemovalEmptiesTheServiceAtOnce(removal: Removal) async throws {
        let rig = try await Rig()
        defer { rig.remove() }
        let store = rig.store
        let dictation = try await rig.dictate("plum \(Self.secret)")
        let note = try await store.createNote(title: "Plan", body: "The harbor plan", at: date)
        let added = try await store.commitNote(
            id: note, title: "Plan", body: "The harbor plan and more", author: .owner, at: date.addingTimeInterval(1))
        let runner = rig.runner()
        try await rig.ask("What about plum?", on: runner)
        try #require(await rig.service.kept.contains { $0.contains(Self.secret) })

        let later = date.addingTimeInterval(2)
        switch removal {
        case .trash: _ = try await store.trashDictations(ids: [dictation], at: later)
        case .erase: try await store.deleteDictation(id: dictation)
        case .eraseAll: _ = try await store.trashAllDictations(at: later)
        case .edit: _ = try await store.commitNote(id: note, title: "Plan", body: "A plan", author: .owner, at: later)
        case .rename:
            _ = try await store.commitNote(
                id: note, title: "Pier", body: "The harbor plan and more", author: .owner, at: later)
        case .undo: _ = try await store.undoChangeSet(id: added, at: later)
        }
        #expect(await eventually { await rig.service.kept.isEmpty })
        #expect(await rig.service.heard.last == rig.removed.count)
    }

    /// The question reads the library, waits for its model, and the text goes meanwhile. The service heard of it before
    /// the question arrives, so only the question's old count can keep it from leaving its prompt there.
    @Test func aRemovalWhileAQuestionIsPreparedLeavesItTheOldCount() async throws {
        let rig = try await Rig()
        defer { rig.remove() }
        let dictation = try await rig.dictate("plum \(Self.secret)")
        let runner = rig.runner()
        let (reading, ready) = (Gate(), Gate())
        let model = AskRunner.Model(id: rig.model.id, contextTokens: rig.model.contextTokens) {
            reading.open()
            await ready.wait()
            return true
        }
        let before = rig.removed.count
        let chat = try await rig.send("What about plum?", on: runner, model: model)
        await reading.wait()
        try await rig.store.deleteDictation(id: dictation)
        #expect(await eventually { await rig.service.heard.last == rig.removed.count })
        ready.open()
        await runner.waitForReply(in: chat)
        #expect(await rig.service.requests.map(\.removals) == [before])
        #expect(before < rig.removed.count)
        #expect(await rig.service.kept.isEmpty)

        // The next question starts afresh and may leave its own prompt.
        try await rig.ask("And where?", on: runner)
        #expect(await rig.service.requests.last?.removals == rig.removed.count)
        #expect(await !rig.service.kept.isEmpty)
        #expect(await rig.service.kept.allSatisfy { !$0.contains(Self.secret) })
    }

    /// One chat's prompt is being read when its text goes, and another chat asks and is answered before it ends.
    @Test func aRemovalWhileOneChatIsReadAndAnotherAsks() async throws {
        let rig = try await Rig()
        defer { rig.remove() }
        let dictation = try await rig.dictate("plum \(Self.secret)")
        let runner = rig.runner()
        await rig.service.hold(promptsWith: Self.secret)
        let before = rig.removed.count
        let first = try await rig.send("What about plum?", on: runner)
        #expect(await eventually { await rig.service.isHolding })

        try await rig.store.deleteDictation(id: dictation)
        try await rig.ask("What about the harbor?", on: runner)
        await rig.service.release()
        await runner.waitForReply(in: first)

        #expect(before < rig.removed.count)
        #expect(await rig.service.requests.map(\.removals) == [before, rig.removed.count])
        #expect(await !rig.service.kept.isEmpty)
        #expect(await rig.service.kept.allSatisfy { !$0.contains(Self.secret) })
    }

    /// The library closes while the question is prepared: nothing is sent, so nothing can be reused or left.
    @Test func aQuestionThatCannotReadTheLibrarySendsNothing() async throws {
        let rig = try await Rig()
        defer { rig.remove() }
        let runner = rig.runner()
        let (reading, ready) = (Gate(), Gate())
        let model = AskRunner.Model(id: rig.model.id, contextTokens: rig.model.contextTokens) {
            reading.open()
            await ready.wait()
            return true
        }
        let chat = try await rig.send("What about plum?", on: runner, model: model)
        await reading.wait()
        await rig.store.close()
        ready.open()
        await runner.waitForReply(in: chat)
        #expect(await rig.service.requests.isEmpty)
    }

    // MARK: Text that goes without a commit

    @Test func turningMemoryOffCounts() {
        let removed = RemovedText()
        let memory = MemorySwitch(isOffered: true, models: nil, removedText: removed)
        memory.isUsed = true
        #expect(removed.count == 0)
        memory.isUsed = false
        #expect(removed.count == 1)
        memory.isUsed = false
        memory.isUsed = true
        #expect(removed.count == 1)

        // Nothing has read Memory in a build that does not offer it.
        MemorySwitch(isOffered: false, models: nil, removedText: removed).isUsed = false
        #expect(removed.count == 1)
    }

    /// The other way round, a question could take the new count and still read Memory. The switch tells its observers
    /// right before it changes, and the count has not risen by then.
    @Test func memoryIsOffBeforeTheCountRises() {
        let removed = RemovedText()
        let memory = MemorySwitch(isOffered: true, models: nil, removedText: removed)
        let countAtChange = Mutex<Int?>(nil)
        withObservationTracking {
            _ = memory.isUsed
        } onChange: {
            countAtChange.withLock { $0 = removed.count }
        }
        memory.isUsed = false
        #expect(countAtChange.withLock { $0 } == 0)
        #expect(removed.count == 1)
    }

    /// A finished web answer stays on screen until its results are withdrawn, and so does its prompt in the service.
    @Test func withdrawnWebResultsLeaveTheService() async throws {
        let rig = try await Rig()
        defer { rig.remove() }
        let runner = rig.runner()
        let chat = try await rig.send("What about plum?", on: runner, liveWeb: Consent().liveWeb)
        await runner.waitForReply(in: chat)
        try #require(await rig.service.kept.contains { $0.contains(Self.excerpt) })
        let before = rig.removed.count
        await runner.retireLiveWebResults()
        #expect(rig.removed.count > before)
        #expect(await eventually { await rig.service.kept.isEmpty })
    }

    /// Web is turned off while the prompt with the excerpts is read. The answer is written again without them, from what
    /// was read before that, so it leaves nothing either.
    @Test func webTurnedOffWhileItsPromptIsReadLeavesNothing() async throws {
        let rig = try await Rig()
        defer { rig.remove() }
        let runner = rig.runner()
        await rig.service.hold(promptsWith: Self.excerpt)
        let before = rig.removed.count
        let chat = try await rig.send("What about plum?", on: runner, liveWeb: Consent().liveWeb)
        #expect(await eventually { await rig.service.isHolding })
        let version = try #require(await runner.preview(in: chat)?.versionID)
        await runner.cancelWebSearch(in: chat, versionID: version)
        #expect(rig.removed.count == before + 1)
        await runner.waitForReply(in: chat)
        await rig.service.release()
        #expect(await eventually { await rig.service.finished == 2 })
        #expect(await rig.service.requests.map(\.removals) == [before, before])
        #expect(await eventually { await rig.service.kept.isEmpty })
    }

    /// Stop takes no text away from a question without web results, so what was kept stays for the next question.
    @Test func stoppingAQuestionWithoutWebResultsKeepsTheWarmStart() async throws {
        let rig = try await Rig()
        defer { rig.remove() }
        let runner = rig.runner()
        try await rig.ask("And when?", on: runner)
        let before = rig.removed.count
        await rig.service.hold(promptsWith: "plum")
        let chat = try await rig.send("What about plum?", on: runner)
        #expect(await eventually { await rig.service.isHolding })
        await runner.stop(chatID: chat)
        await rig.service.release()
        #expect(await eventually { await rig.service.finished == 2 })
        #expect(rig.removed.count == before)
        #expect(await !rig.service.kept.isEmpty)

        try await rig.ask("And where?", on: runner)
        #expect(await rig.service.starts.last??.isEmpty == false)
    }

    // MARK: Support

    private func eventually(_ predicate: () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + waitLimit(.seconds(10))
        while ContinuousClock.now < deadline {
            if await predicate() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    /// Its own count, so that a test beside it cannot raise it.
    private struct Rig {
        let directory = FileManager.default.temporaryDirectory.appending(path: "halo-ask-reuse-\(UUID())")
        let removed = RemovedText()
        let store: LocalStore
        let service: KeepingService
        let model = AskRunner.Model(id: HardwareModelTiers.qwen4B, contextTokens: 8_192)
        private let date = Date(timeIntervalSince1970: 1_798_194_600)

        init() async throws {
            service = KeepingService()
            store = LocalStore(root: directory, keys: MemoryKeyStore(), migrationTarget: nil, removedText: removed)
            try await store.open()
        }

        func runner() -> AskRunner { AskRunner(store: store, service: service, tier: .gigabytes48) }

        func dictate(_ text: String) async throws -> String {
            try await store.insertDictation(rawText: text, cleanedText: nil, bundleID: nil, createdAt: date)
        }

        /// Asks in a new chat and returns its id.
        func send(
            _ text: String, on runner: AskRunner, model: AskRunner.Model? = nil, liveWeb: AskRunner.LiveWeb? = nil
        ) async throws -> String {
            let version = AskVersion(
                turnID: UUID().uuidString, ordinal: 1, text: text, sentAt: date, lookIn: .init(shipped: [.dictations]))
            let chat = try await store.createConversation(firstVersion: version, attachments: [], at: date)
            try await runner.enqueue(
                chatID: chat, versionID: version.id, model: model ?? self.model, liveWeb: liveWeb)
            return chat
        }

        func ask(_ text: String, on runner: AskRunner) async throws {
            await runner.waitForReply(in: try await send(text, on: runner))
        }

        func remove() { try? FileManager.default.removeItem(at: directory) }
    }

    /// Reads prompts in steps and keeps them as `ModelManager` and `Generator` do. A byte is a token.
    private actor KeepingService: AskStreamingService {
        final class State {
            let text: String
            init(_ text: String) { self.text = text }
        }
        private struct Weak { weak var state: State? }

        private static let step = 16
        private let reuse = PromptReuse<State>()
        private var states: [Weak] = []
        private(set) var requests: [LLMRequest] = []
        /// What each prompt started from.
        private(set) var starts: [String?] = []
        private(set) var heard: [Int] = []
        private(set) var finished = 0
        private var heldWord: String?
        private let gate = Gate()
        private(set) var isHolding = false

        /// The text of every state that is still in memory.
        var kept: [String] { states.compactMap(\.state?.text) }

        func hold(promptsWith word: String) { heldWord = word }
        func release() { gate.open() }

        func streamAsk(
            _ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void
        ) async throws -> LLMResult {
            requests.append(request)
            defer { finished += 1 }
            let result = LLMResult(text: "An answer.", finish: .stop, stats: .init(modelID: HardwareModelTiers.qwen4B))
            guard let removals = request.removals, request.maxTokens > 0 else { return result }
            let prompt = Array(request.messages.map { "\($0.role.rawValue): \($0.content)\n" }.joined().utf8)
            var run = reuse.start(prompt.map(Int.init), model: 1, removals: removals, step: Self.step)
            starts.append(run.entry?.state.text)
            let start = run.entry?.tokens.count ?? 0
            run.entry = nil
            if let heldWord, String(decoding: prompt, as: UTF8.self).contains(heldWord) {
                isHolding = true
                await gate.wait()
            }
            for end in stride(from: start + Self.step, through: prompt.count - 1, by: Self.step)
            where reuse.wantsState(of: run, at: end) {
                let state = State(String(decoding: prompt.prefix(end), as: UTF8.self))
                states.append(Weak(state: state))
                reuse.keep(state, of: run, at: end)
            }
            return result
        }

        func cancel(requestID: UUID) async {}

        func textRemoved(count: Int) async {
            heard.append(count)
            reuse.removed(count)
        }
    }

    /// Web results the owner approved.
    private final class Consent: Sendable {
        private let current = Mutex(true)

        var liveWeb: AskRunner.LiveWeb {
            AskRunner.LiveWeb(
                fetch: {
                    let url = URL(string: "https://example.invalid")
                    return [
                        .init(
                            citation: .init(title: "Result", url: url, provider: "Fixture"),
                            excerpt: AskPromptReuseTests.excerpt)
                    ]
                },
                commit: { publish in
                    try self.current.withLock {
                        guard $0 else { return false }
                        try publish()
                        return true
                    }
                },
                cancel: { self.current.withLock { $0 = false } })
        }
    }

    /// Opens once. A wait after that returns at once.
    private final class Gate: Sendable {
        private let (stream, continuation) = AsyncStream<Void>.makeStream()
        func open() { continuation.finish() }
        func wait() async { for await _ in stream {} }
    }
}
