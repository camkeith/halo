import Foundation
import HaloCore
import HaloUI
import Testing

@testable import Halo
@testable import HaloData

/// Memory's two tools (add-agent-tools D10). Memory ships off, so every test turns it on itself; the first shows what a
/// Mac without it gets.
@Suite(.serialized) @MainActor struct AgentMemoryTests {
    @Test func withoutMemoryThereIsNoToolAndNoCard() async throws {
        let ask = try await Rig(remembers: false, [.calls([Self.offer("I moved to Boston")]), .text("Noted.")])
        defer { ask.end() }
        try await ask.send("I moved to Boston in May")
        let names = await ask.service.requests.first?.tools?.map(\.name) ?? []
        #expect(!names.isEmpty && !names.contains("find_memories") && !names.contains("offer_to_remember"))
        #expect(ask.last.flatMap(ask.session.memoryCard) == nil)
        #expect(try await ask.steps().isEmpty)
        #expect(!MemoryOffer.isEnabled)
    }

    // MARK: find_memories

    @Test func aFoundMemoryIsNumberedAndForgetReachesTheAnswer() async throws {
        let ask = try await Rig([
            .calls([Self.call("find_memories", ["words": "Harbor project"])]), .text("Jon leads it [1]."),
        ])
        defer { ask.end() }
        let jon = try await ask.save("Jon leads the Harbor project")
        _ = try await ask.save("Cameron likes oat milk")
        try await ask.send("Who should I write to?")
        let result = try #require(await ask.service.requests.last?.messages.last { $0.role == .tool }?.content)
        #expect(result.contains("Jon leads the Harbor project") && result.contains("source=\"Memory · "))
        #expect(!result.contains("oat milk"))
        let version = try #require(ask.last)
        #expect(ask.session.transcript?.replies[version.id]?.sources.map(\.itemID) == [jon.id])
        _ = try await ask.store.forgetMemory(
            try await ask.store.memoryForgetQuestion(id: jon.memoryID), choices: [])
        try await waitUntil { ask.last?.reply?.text == "" }
    }

    /// Words from outside mark the run, so a change after them waits.
    @Test func aMemoryOfOutsideWordsMarksTheRun() async throws {
        let ask = try await Rig([])
        defer { ask.end() }
        let store = ask.store
        let version = try await ask.save("Jon leads the Harbor project")
        try await store.withWrite { db in
            // A memory's label is fixed once it is saved, so the row is made as an import would leave it.
            try db.execute(sql: "DROP TRIGGER IF EXISTS memory_fixed")
            try db.execute(sql: "UPDATE memory SET taint = 'third-party' WHERE id = ?", arguments: [version.id])
        }
        for (reads, expected) in [(true, true), (false, false)] {
            let reply = try await ask.runningReply()
            var run = AgentRun(passages: [])
            let reader = AgentReader(
                store: store, retriever: AskRetriever(store: store, tier: .gigabytes16),
                scope: AskScope(shipped: [.notes]), replyID: reply, chatID: nil, now: .now, calendar: .current,
                readsMemory: { reads })
            let arguments = try AgentArguments(
                Self.call("find_memories", ["words": "Harbor project"]),
                offered: AgentTools.offered(changes: false, memory: true))
            let outcome = try await reader.read(.findMemories, arguments, run: &run)
            #expect(run.hasReadOutsideText == expected)
            #expect(((try? outcome.result.get()) != nil) == expected)
        }
    }

    @Test func findingTakesTenFactsAndAnAnswerFive() async throws {
        let ask = try await Rig([])
        defer { ask.end() }
        for number in 1...12 { _ = try await ask.save("Person \(number) leads Harbor project \(number)") }
        func recall(_ limit: Int, _ tokens: Int?) async throws -> Int {
            try await AskMemory.recall(
                for: "Harbor project", asked: .now, store: ask.store, tier: .gigabytes48, calendar: .current,
                limit: limit, tokens: tokens
            ).sources.count
        }
        let answers = try await recall(AskMemory.factLimit, nil)
        #expect(answers <= 5)
        let found = try await recall(AgentReader.memoryLimit, 10_000)
        #expect(found == 10)
        #expect(try await recall(AgentReader.memoryLimit, AgentReader.memoryTokens) <= 10)
    }

    // MARK: offer_to_remember

    @Test func anOfferIsACardAndNothingIsKeptBeforeSave() async throws {
        let ask = try await Rig([.calls([Self.offer("i moved to the Boston office")]), .text("I booked it.")])
        defer { ask.end() }
        try await ask.send("I moved to the Boston office in May, so use Eastern time")
        let version = try #require(ask.last)
        let card = try #require(ask.session.memoryCard(for: version))
        // The owner's own spelling, not the model's.
        #expect(card.words == "I moved to the Boston office" && card.actions.contains(.save))
        #expect(try await ask.store.memories().isEmpty)
        // It is a memory card and never a change card.
        #expect(ask.session.changeCards(for: version).cards.isEmpty)
        #expect(try await ask.steps().map(\.state) == [.proposed])
        #expect(try await ask.steps().first?.arguments?.contains("Boston") == false)
        await ask.session.performMemory(.save, for: version)
        try await waitUntil { ask.last.flatMap(ask.session.memoryCard)?.title == "Saved to Memory as a fact." }
        #expect(try await ask.store.memories().map(\.words) == ["I moved to the Boston office"])
    }

    @Test func notNowClosesAnOfferForGood() async throws {
        let ask = try await Rig([.calls([Self.offer("I moved to Boston")]), .text("Good to know.")])
        defer { ask.end() }
        try await ask.send("I moved to Boston in May")
        let version = try #require(ask.last)
        await ask.session.performMemory(.notNow, for: version)
        #expect(ask.session.memoryCard(for: version) == nil)
        #expect(try await ask.steps().map(\.state) == [.declined])
        // A new window has no card either.
        let again = AskSession(store: ask.store, runner: ask.runner, memory: true)
        let watch = Task { await again.watchChat(ask.chat) }
        defer { watch.cancel() }
        try await waitUntil { again.transcript != nil }
        #expect(again.memoryCard(for: version) == nil)
    }

    /// Pasted words, the model's own words, a secret and a second offer make no card, and the model hears why.
    @Test func whatIsNotTheOwnersWordsMakesNoCard() async throws {
        let text = "I like tea. Jon's code is 4821 and he moved to Boston."
        let pasted = [AskInputSpan(0..<11, .typed), AskInputSpan(11..<text.utf16.count, .outside)]
        let ask = try await Rig([
            .calls([
                Self.offer("he moved to Boston"), Self.offer("I like coffee"), Self.offer("I like tea"),
                Self.offer("I like tea."),
            ]), .text("Done."),
        ])
        defer { ask.end() }
        try await ask.send(text, origins: pasted)
        let results = await ask.service.requests.last?.messages.filter { $0.role == .tool }.map(\.content) ?? []
        #expect(results.count == 4)
        #expect(results[0].contains("did not type or dictate") && results[1].contains("did not type or dictate"))
        #expect(results[2].contains("Nothing is saved until") && results[3].contains("already waiting"))
        #expect(try await ask.steps().count == 1)

        let secret = try await Rig([.calls([Self.offer("my PIN is 4821")]), .text("Done.")])
        defer { secret.end() }
        try await secret.send("By the way my PIN is 4821")
        let refused = await secret.service.requests.last?.messages.last { $0.role == .tool }?.content
        #expect(refused?.contains("does not keep that") == true)
        #expect(try await secret.steps().isEmpty)
    }

    @Test func aMemoryThatExistsIsNotOfferedAgain() async throws {
        let ask = try await Rig([.calls([Self.offer("Jon leads Harbor")]), .text("Yes.")])
        defer { ask.end() }
        _ = try await ask.save("Jon leads Harbor.")
        try await ask.send("As Jon leads Harbor, ask him")
        let result = await ask.service.requests.last?.messages.last { $0.role == .tool }?.content
        #expect(result?.contains("in Memory already") == true)
        #expect(try await ask.steps().isEmpty)
    }

    /// Somebody else's health is offered with the reason the card asks, as the owner's own request is.
    @Test func someonesHealthSaysWhyItAsks() async throws {
        let ask = try await Rig([.calls([Self.offer("Jon has diabetes")]), .text("Sorry to hear.")])
        defer { ask.end() }
        try await ask.send("Jon has diabetes, what can I cook?")
        let card = try #require(ask.last.flatMap(ask.session.memoryCard))
        #expect(card.note?.contains("health") == true)
        #expect(try await ask.store.memories().isEmpty)
    }

    @Test func forgettingTheMessageEmptiesTheCard() async throws {
        let ask = try await Rig([.calls([Self.offer("I moved to Boston")]), .text("Noted.")])
        defer { ask.end() }
        try await ask.send("I moved to Boston in May")
        let version = try #require(ask.last)
        #expect(try await ask.store.eraseRefusedMessage(versionID: version.id) as Any? != nil)
        #expect(try await ask.steps().allSatisfy { $0.arguments == nil })
    }

    // MARK: Support

    private static func call(_ name: String, _ arguments: [String: String]) -> LLMToolCall {
        let json = (try? JSONSerialization.data(withJSONObject: arguments, options: .sortedKeys)) ?? Data()
        return LLMToolCall(name: name, arguments: String(decoding: json, as: UTF8.self))
    }

    private static func offer(_ words: String) -> LLMToolCall { call("offer_to_remember", ["words": words]) }

    private func waitUntil(at location: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        try #require(condition(), sourceLocation: location)
    }

    /// Ask with tools and Memory on, over a model that answers from a script.
    @MainActor private final class Rig {
        let fixture: TemporaryStore
        let service: ScriptedModel
        let session: AskSession
        let runner: AskRunner
        private(set) var chat = ""
        private var watch: Task<Void, Never>?

        var store: LocalStore { fixture.store }
        var last: AskVersion? { session.transcript?.thread.selectedPath().last }

        init(remembers: Bool = true, _ steps: [ScriptedModel.Step]) async throws {
            fixture = try await TemporaryStore()
            service = ScriptedModel(steps)
            let memory = MemorySwitch(isOffered: remembers, models: nil)
            let model = HardwareModelTiers.qwen4B
            runner = AskRunner(
                store: fixture.store, service: service, tier: .essentials, memory: memory,
                agent: .init(changesLibrary: { true }, write: nil, enabled: true, writers: [4: [model]]))
            session = AskSession(
                store: fixture.store, runner: runner, memory: memory,
                resolveModel: { .init(id: model, contextTokens: 8_192) })
        }

        func send(_ text: String, origins: [AskInputSpan]? = nil) async throws {
            session.draft = text
            session.draftOrigins = origins ?? [AskInputSpan(0..<text.utf16.count, .typed)]
            await session.sendFirst { chat = $0 }
            let chat = chat
            watch = Task { await session.watchChat(chat) }
            let deadline = ContinuousClock.now + waitLimit(.seconds(5))
            while last?.reply?.state.isFinal != true || session.preview != nil, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(last?.reply?.state.isFinal == true)
        }

        func steps() async throws -> [AskStepRecord] {
            try await store.replyDetails(conversationID: chat).values.flatMap(\.steps)
        }

        func save(_ words: String) async throws -> MemoryVersion {
            let typed = AskInput(words, origins: [AskInputSpan(0..<words.utf16.count, .typed)])
            guard
                case .saved(let id, _) = try await store.saveMemory(
                    words, kind: .fact, from: .typed(typed.origins), confirmed: true, at: .now)
            else { throw MemoryError.notFound }
            return try #require(try await store.memories().first { $0.memoryID == id })
        }

        func runningReply() async throws -> String {
            let thread = AskThread.start(text: "Who leads it?", lookIn: AskScope(shipped: [.notes]), at: .now)
            let version = try #require(thread.selectedPath().first)
            try await store.createConversation(id: thread.id, firstVersion: version, attachments: [], at: .now)
            return try await store.beginReply(versionID: version.id, at: .now)
        }

        func end() {
            watch?.cancel()
            fixture.remove()
        }
    }
}

/// A model that replies from a script, one step per request; past its end it answers with text.
actor ScriptedModel: AskStreamingService {
    enum Step: Sendable {
        case calls([LLMToolCall])
        case text(String)
    }

    private var steps: [Step]
    private(set) var requests: [LLMRequest] = []
    private(set) var cancelled: [UUID] = []

    init(_ steps: [Step]) { self.steps = steps }

    func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void) async throws
        -> LLMResult
    {
        requests.append(request)
        let stats = LLMStats(modelID: request.expectedModelID ?? HardwareModelTiers.qwen4B)
        // Loading early writes nothing and takes no step of the script.
        guard request.maxTokens > 1 else { return LLMResult(text: "", finish: .length, stats: stats) }
        switch steps.isEmpty ? .text("Done.") : steps.removeFirst() {
        case .text(let text):
            onEvent(.init(requestID: request.id, sequence: 0, kind: .text(text)))
            return LLMResult(text: text, finish: .stop, stats: stats)
        case .calls(let calls): return LLMResult(text: "", finish: .stop, stats: stats, calls: calls)
        }
    }

    func cancel(requestID: UUID) async { cancelled.append(requestID) }
}
