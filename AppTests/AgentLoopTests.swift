import AppKit
import Foundation
import HaloCore
import Testing

@testable import Halo
@testable import HaloData

/// The rounds of add-agent-tools D3 through the runner: a call runs, its result goes back, the last round offers no
/// tools, a repeated change runs once, and a model without a tool dialect answers as before.
@Suite(.serialized) @MainActor struct AgentLoopTests {
    private let model = AskRunner.Model(id: HardwareModelTiers.qwen4B, contextTokens: 8_192)

    @Test func aCreateCallWritesOneNoteAndTheNextRoundAnswers() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let call = try createCall("Deck plan")
        // The same call twice in one round: the change runs once and both get its result.
        let service = Script([.calls([call, call]), .text("I made Deck plan [1].")])
        let (chat, version) = try await answer(rig, service, writers: [model.id])
        let requests = await service.requests
        #expect(requests.count == 2)
        #expect(requests[0].tools?.map(\.name).contains("create_note") == true)
        #expect(requests[1].messages.contains { $0.role == .tool && $0.content.hasPrefix("done: created the note") })
        let details = try #require(try await rig.store.replyDetails(conversationID: chat)[version])
        #expect(details.changes.count == 1 && details.changes.first?.title == "Deck plan")
        #expect(try await rig.store.noteID(forTitleKey: TitleKey.make("Deck plan")) != nil)
    }

    @Test func aModelThatIsNotAWriterGetsOnlyTheReadTools() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let service = Script([.calls([try createCall("Sneaky")]), .text("I can't change notes.")])
        let (chat, version) = try await answer(rig, service, writers: [])
        let requests = await service.requests
        #expect(requests[0].tools?.contains { $0.name == "create_note" } == false)
        #expect(requests[0].tools?.isEmpty == false)
        #expect(try await rig.store.noteID(forTitleKey: TitleKey.make("Sneaky")) == nil)
        #expect(try await rig.store.replyDetails(conversationID: chat)[version]?.changes.isEmpty == true)
    }

    @Test func theLastRoundOffersNoToolsAndTheAnswerEnds() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let search = LLMToolCall(name: "search_library", arguments: #"{"query":"deck"}"#)
        let rounds = (1...AgentRun.maximumRounds).map { index in
            Script.Step.calls([LLMToolCall(name: "search_library", arguments: #"{"query":"deck \#(index)"}"#)])
        }
        let service = Script([.calls([search])] + rounds + [.text("Done.")])
        let (chat, version) = try await answer(rig, service, writers: [model.id])
        let requests = await service.requests
        #expect(requests.count <= AgentRun.maximumRounds)
        #expect(requests.last?.tools?.isEmpty == true)
        #expect(requests.dropLast().allSatisfy { $0.tools?.isEmpty == false })
        let reply = try #require(try await rig.store.conversation(id: chat)?.version(id: version)?.reply)
        #expect(reply.state == .done)
    }

    @Test func aTemplateWithoutToolsAnswersAsBefore() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let service = Script([.unsupported, .text("The deck [1].")])
        let (chat, version) = try await answer(rig, service, writers: [model.id])
        let requests = await service.requests
        #expect(requests.count == 2)
        #expect(requests[1].tools == nil)
        #expect(!requests[1].messages.contains { $0.content.contains("create_note") })
        let reply = try #require(try await rig.store.conversation(id: chat)?.version(id: version)?.reply)
        #expect(reply.state == .done && reply.text == "The deck [1].")
    }

    @Test func malformedAndUnknownCallsAreAnsweredNotRun() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let wrong = LLMToolCall(name: "create_note", arguments: #"{"title":7,"text":["x"]}"#)
        let unknown = LLMToolCall(name: "delete_everything", arguments: "{}")
        let service = Script([.calls([wrong, unknown], malformed: 1), .text("Sorry.")])
        let (chat, version) = try await answer(rig, service, writers: [model.id])
        let requests = await service.requests
        let answered = requests.last?.messages.filter { $0.role == .tool } ?? []
        #expect(answered.count == 3)
        #expect(try await rig.store.replyDetails(conversationID: chat)[version]?.changes.isEmpty == true)
    }

    @Test func changesOffOffersNoWriteTools() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let service = Script([.text("Nothing changed.")])
        _ = try await answer(rig, service, writers: [model.id], changesLibrary: false)
        let tools = await service.requests.first?.tools
        #expect(tools?.isEmpty == false && tools?.contains { $0.name == "add_to_note" } == false)
    }

    /// Let Ask change your library turned off between two tool calls of one turn: the second write is refused, and
    /// the library keeps only the first note.
    @Test func changesTurnedOffDuringATurnRefuseTheNextWrite() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let changes = ChangesSwitch()
        let service = Script([.calls([try createCall("First plan")]), .calls([try createCall("Second plan")])])
        _ = try await answer(
            rig, service, writers: [model.id], changes: changes, afterWrite: { changes.isOn = false })
        #expect(try await rig.store.noteID(forTitleKey: TitleKey.make("First plan")) != nil)
        #expect(try await rig.store.noteID(forTitleKey: TitleKey.make("Second plan")) == nil)
        let requests = await service.requests
        #expect(requests.count == 3)
        let results = requests[2].messages.filter { $0.role == .tool }.map(\.content)
        #expect(results.count == 2 && results[1].contains(AgentRules.changesOffText))
    }

    /// `list_items` binds each title it shows to the reply (D8): Delete Now of a listed note erases an answer that
    /// repeats its title, and a note the index has not reached yet is listed as "Note", never by its title.
    @Test func aListedTitleIsBoundToTheAnswer() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let listed = try await rig.store.createNote(title: "Harbor wishlist", body: "Lamps", at: rig.instant)
        while try await rig.store.advanceRetrievalBackfill(mayProceed: { true }) != .idle {}
        _ = try await rig.store.createNote(title: "Unindexed secret", body: "Boats", at: rig.instant)
        let list = LLMToolCall(name: "list_items", arguments: #"{"kind":"notes"}"#)
        let service = Script([.calls([list]), .text("Harbor wishlist is there.")])
        let (chat, version) = try await answer(rig, service, writers: [])
        let result = try #require(await service.requests.last?.messages.last { $0.role == .tool }?.content)
        #expect(result.contains("Harbor wishlist") && !result.contains("Unindexed secret"))
        let reply = { try await rig.store.conversation(id: chat)?.version(id: version)?.reply }
        #expect(try await reply()?.text == "Harbor wishlist is there.")
        try await rig.store.deleteNoteNow(id: listed)
        #expect(try await reply()?.text.isEmpty == true)
    }

    // MARK: Support

    private func createCall(_ title: String) throws -> LLMToolCall {
        let json = try JSONSerialization.data(
            withJSONObject: ["title": title, "text": "Send the deck"], options: .sortedKeys)
        return LLMToolCall(name: "create_note", arguments: String(decoding: json, as: UTF8.self))
    }

    /// Asks one question over one dictation with tools on, and waits for the reply.
    private func answer(
        _ rig: NotesRig, _ service: Script, writers: Set<ModelSpec.ID>, changesLibrary: Bool = true,
        changes: ChangesSwitch? = nil, afterWrite: @escaping @MainActor @Sendable () -> Void = {}
    ) async throws -> (String, String) {
        let store = rig.store
        _ = try await store.insertDictation(
            rawText: "We promised Dev the deck.", cleanedText: nil, bundleID: nil, createdAt: rig.instant)
        let version = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: "What did we promise Dev?", sentAt: rig.instant,
            lookIn: .init(shipped: [.dictations, .notes]))
        let chat = try await store.createConversation(firstVersion: version, attachments: [], at: rig.instant)
        let writer = AgentWriter(store: store, notes: rig.coordinator, now: { rig.instant })
        let agent = AskRunner.Agent(
            changesLibrary: { changes?.isOn ?? changesLibrary },
            write: { tool, arguments, replyID, run in
                await Task { @MainActor in
                    var run = run
                    let outcome = await writer.write(tool, arguments, replyID: replyID, run: &run)
                    afterWrite()
                    return (outcome, run)
                }.value
            }, enabled: true, writers: writers)
        let runner = AskRunner(store: store, service: service, tier: .gigabytes16, agent: agent)
        try await runner.enqueue(chatID: chat, versionID: version.id, model: model)
        await runner.waitForReply(in: chat)
        return (chat, version.id)
    }

    /// A model that replies from a script, one step per request; past its end it answers with text.
    private actor Script: AskStreamingService {
        enum Step: Sendable {
            case calls([LLMToolCall], malformed: Int = 0)
            case text(String)
            case unsupported
        }

        private var steps: [Step]
        private(set) var requests: [LLMRequest] = []

        init(_ steps: [Step]) { self.steps = steps }

        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            requests.append(request)
            let step = steps.isEmpty ? .text("Done.") : steps.removeFirst()
            let stats = LLMStats(modelID: request.expectedModelID ?? HardwareModelTiers.qwen4B)
            switch step {
            case .unsupported: throw LLMServiceError.toolsUnsupported
            case .text(let text):
                onEvent(.init(requestID: request.id, sequence: 0, kind: .text(text)))
                return LLMResult(text: text, finish: .stop, stats: stats)
            case .calls(let calls, let malformed):
                return LLMResult(text: "", finish: .stop, stats: stats, calls: calls, malformedCalls: malformed)
            }
        }

        func cancel(requestID: UUID) async {}
    }
}
