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

    // MARK: Outside text and moved sources

    /// Which question and which earlier answer count as outside text (add-agent-tools D6).
    @Test func wordsWithoutAMarkAndUnlabelledAnswersAreOutsideText() {
        func version(_ text: String, own: Bool, reply: String? = nil) -> AskVersion {
            var version = AskVersion(
                turnID: UUID().uuidString, ordinal: 1, text: text,
                origins: own ? [AskInputSpan(0..<text.utf16.count, .typed)] : [], sentAt: .now,
                lookIn: .init(shipped: [.notes]))
            if let reply { version.reply = AskReply(text: reply, state: .done, startedAt: .now) }
            return version
        }
        func outside(_ version: AskVersion, _ earlier: [AskVersion] = [], _ labels: [String: TaintLabel?] = [:]) -> Bool
        {
            AskRunner.hasOutsideText(version, earlier: earlier, labels: labels)
        }
        let asked = version("Trash it", own: true)
        #expect(!outside(asked) && outside(version("Trash it", own: false)))
        let before = version("What is in it?", own: true, reply: "Boats.")
        #expect(outside(asked, [before]))
        #expect(outside(asked, [before], [before.id: nil]))
        #expect(outside(asked, [before], [before.id: .mixed]))
        #expect(!outside(asked, [before], [before.id: .firstParty]))
        #expect(outside(asked, [version("Pasted", own: false)]))
        #expect(!outside(asked, [version("", own: false)]))
    }

    /// An answer that read only the owner's words says so for the next message, and one that read a third-party note
    /// does not. The next answer's change then runs, or waits.
    @Test(arguments: [false, true]) func theLabelOfAnAnswerDecidesWhetherTheNextChangeWaits(clipping: Bool) async throws
    {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let body = "The harbor boats arrive at noon."
        // The question never says the note's title, so only the label decides.
        let note = try await rig.store.createNote(
            title: "Ferry list", body: body,
            runs: clipping ? [TaintRun(start: 0, end: body.utf16.count, label: .thirdParty)] : nil, at: rig.instant)
        let service = ScriptedModel([
            .text("At noon [1]."), .calls([LLMToolCall(name: "move_to_trash", arguments: #"{"items":[1]}"#)]),
            .text("Done."),
        ])
        let (runner, chat, first) = try await typedChat(rig, service, "When do the harbor boats arrive?")
        let details = try #require(try await rig.store.replyDetails(conversationID: chat)[first.id])
        #expect(details.taint == (clipping ? .thirdParty : .firstParty))
        rig.tick()
        let second = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: "Clear out the harbor boats",
            origins: [AskInputSpan(0..<26, .typed)], sentAt: rig.instant, lookIn: .init(shipped: [.notes]))
        try await rig.store.appendTurn(
            conversationID: chat, parentVersionID: first.id, version: second, attachments: [], startsReply: false)
        try await runner.enqueue(chatID: chat, versionID: second.id, model: model)
        await runner.waitForReply(in: chat)
        let step = try #require(
            try await rig.store.replyDetails(conversationID: chat)[second.id]?.steps.first {
                $0.tool == "move_to_trash"
            })
        #expect(step.state == (clipping ? .proposed : .applied))
        #expect(try await rig.store.noteRecord(id: note)?.isTrashed == !clipping)
        // The card is there and the answer did not wait for it.
        let reply = try #require(try await rig.store.conversation(id: chat)?.version(id: second.id)?.reply)
        #expect(reply.state == .done && reply.text == "Done.")
    }

    /// What an answer that read outside text only added to does not count as named in the next one (D6): an order in that
    /// text could add a line first and trash the note a question later. What it created is Halo's own.
    @Test(arguments: [TaintLabel.firstParty, .thirdParty])
    func aLineAddedBesideOutsideTextDoesNotNameTheNote(_ label: TaintLabel) async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let budget = try await rig.store.createNote(title: "Budget", body: "One", at: rig.instant)
        let version = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: "What was said?", origins: [AskInputSpan(0..<14, .typed)],
            sentAt: rig.instant, lookIn: .init(shipped: [.notes]))
        let chat = try await rig.store.createConversation(firstVersion: version, attachments: [], at: rig.instant)
        let turn = AgentTurn(replyID: try await rig.store.beginReply(versionID: version.id, at: rig.instant))
        let writer = AgentWriter(store: rig.store, notes: rig.coordinator, now: { rig.instant })
        var run = AgentRun(passages: [.init(kind: "note", id: budget)], outside: label != .firstParty)
        let calls = [
            LLMToolCall(name: "add_to_note", arguments: #"{"item":"1","text":"More"}"#),
            LLMToolCall(name: "create_note", arguments: #"{"title":"Recap","text":"Boats at noon"}"#),
        ]
        for call in calls {
            rig.tick()
            _ = try await writer.write(
                try #require(AgentToolName(rawValue: call.name)),
                try AgentArguments(call, offered: AgentTools.offered(changes: true)), turn: turn, run: &run
            ).result.get()
        }
        try await rig.store.finishReply(
            id: turn.replyID, state: .done, text: "Added.", modelID: nil, durationMs: 1, sources: [], taint: label,
            at: rig.instant)
        let path = try #require(try await rig.store.conversation(id: chat)).selectedPath()
        let labels = try await rig.store.replyDetails(conversationID: chat).mapValues(\.taint)
        let runner = toolRunner(rig, ScriptedModel([]))
        let recap = try #require(try await rig.store.noteID(forTitleKey: TitleKey.make("Recap")))
        let named = try await runner.namedByEarlierChanges(in: path, labels: labels)
        #expect(named.contains(AgentItem(kind: "note", id: recap)))
        #expect(named.contains(AgentItem(kind: "note", id: budget)) == (label == .firstParty))
        // An answer without a label counts as one with outside text.
        let unlabelled = try await runner.namedByEarlierChanges(in: path, labels: [:])
        #expect(unlabelled == [AgentItem(kind: "note", id: recap)])
    }

    /// The answer cites a note that it moved to Trash: it is saved, with that number as plain text (D8).
    @Test func anAnswerThatTrashedWhatItCitesIsSaved() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        _ = try await rig.store.createNote(
            title: "Boats", body: "The harbor boats arrive at noon.", at: rig.instant)
        let service = ScriptedModel([
            .calls([LLMToolCall(name: "move_to_trash", arguments: #"{"items":[1]}"#)]), .text("Boats [1] is in Trash."),
        ])
        let (_, chat, version) = try await typedChat(rig, service, "Trash the harbor boats note")
        let reply = try #require(try await rig.store.conversation(id: chat)?.version(id: version.id)?.reply)
        #expect(reply.state == .done && reply.text == "Boats [1] is in Trash.")
        let details = try #require(try await rig.store.replyDetails(conversationID: chat)[version.id])
        #expect(details.sources.isEmpty && details.changes.map(\.step.state) == [.applied])
    }

    /// Look In set to one folder, and the answer moved the note out of it: saved too.
    @Test func anAnswerThatMovedItsSourceOutOfLookInIsSaved() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        try await rig.store.createFolder(name: "Harbor", parentID: nil, at: rig.instant)
        let folder = try #require(try await rig.store.folders().first)
        _ = try await rig.store.createNote(
            title: "Boats", body: "The harbor boats arrive at noon.", folderID: folder.id, at: rig.instant)
        let service = ScriptedModel([
            .calls([LLMToolCall(name: "move_notes", arguments: #"{"items":[1],"folder":"Old"}"#)]), .text("Moved [1]."),
        ])
        var scope = AskScope(shipped: [.notes])
        scope.choose(item: .init(id: folder.id, name: folder.name))
        let (_, chat, version) = try await typedChat(rig, service, "Move the harbor boats note to Old", scope: scope)
        let reply = try #require(try await rig.store.conversation(id: chat)?.version(id: version.id)?.reply)
        #expect(reply.state == .done && reply.text == "Moved [1].")
        #expect(try await rig.store.replyDetails(conversationID: chat)[version.id]?.sources.isEmpty == true)
    }

    // MARK: The early prompt (2.0)

    /// The early request and the question begin alike up to the end of the tool list: the same system message and tools.
    /// Nothing of it is saved or shown.
    @Test func theEarlyPromptBeginsAsTheQuestionDoes() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let service = ScriptedModel([.text("At noon.")])
        let runner = toolRunner(rig, service, removals: 3)
        await runner.loadEarly(model)
        let early = await service.requests
        #expect(early.map(\.maxTokens) == [0, 1])
        #expect(early.last?.removals == 3 && early.last?.role == .agent)
        #expect(try await rig.store.recentConversations(limit: 5).isEmpty)
        let (_, _, _) = try await typedChat(rig, service, "When do the boats arrive?", runner: runner)
        let question = try #require(await service.requests.last)
        #expect(question.messages.first == early.last?.messages.first)
        #expect(question.tools == early.last?.tools && question.tools?.isEmpty == false)
        #expect(await service.requests.count == 3)
    }

    /// The app gives no count for the early prompt, so typing only loads the model, as before.
    @Test func withoutACountOrToolsOnlyTheModelLoads() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let service = ScriptedModel([])
        await toolRunner(rig, service, removals: nil).loadEarly(model)
        #expect(await service.requests.map(\.maxTokens) == [0])
        await AskRunner(
            store: rig.store, service: service, tier: .gigabytes16, promptRemovals: { 0 }
        ).loadEarly(model)
        #expect(await service.requests.map(\.maxTokens) == [0, 0])
    }

    /// A question sent while the early prompt is read cancels it at once.
    @Test func aQuestionCancelsTheEarlyPrompt() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let service = HeldModel()
        let runner = toolRunner(rig, service, removals: 0)
        let early = Task { await runner.loadEarly(model) }
        let id = await service.earlyRequest()
        let (_, chat, version) = try await typedChat(rig, service, "When do the boats arrive?", runner: runner)
        await early.value
        #expect(await service.cancelled == [id])
        #expect(try await rig.store.conversation(id: chat)?.version(id: version.id)?.reply?.state == .done)
    }

    // MARK: Two chats that trash each other

    /// An answer waits for the work of the chat it trashes, so a chat that is being removed itself cannot trash another.
    @Test func aChatBeingRemovedCannotTrashAnother() async throws {
        let rig = try await NotesRig()
        defer { rig.files.remove() }
        let service = ScriptedModel([.text("One."), .text("Two.")])
        let (runner, first, _) = try await typedChat(rig, service, "First question")
        let (_, second, _) = try await typedChat(rig, service, "Second question", runner: runner)
        await #expect(throws: StoreError.invalidChat) {
            _ = try await runner.trashConversation(id: first, askedBy: first, at: rig.instant)
        }
        _ = try await runner.trashConversation(id: first, askedBy: second, at: rig.instant)
        #expect(try await rig.store.trashRows().count == 1)
    }

    // MARK: Support

    private func toolRunner(_ rig: NotesRig, _ service: any AskStreamingService, removals: Int? = nil) -> AskRunner {
        let writer = AgentWriter(store: rig.store, notes: rig.coordinator, now: { rig.instant })
        let all: Set<ModelSpec.ID> = [model.id]
        // The early prompt names the same day as the question.
        let today = rig.instant
        return AskRunner(
            store: rig.store, service: service, tier: .gigabytes16, now: { today }, promptRemovals: { removals },
            agent: .init(
                changesLibrary: { true },
                write: { tool, arguments, turn, run in
                    await Task { @MainActor in
                        var run = run
                        // A step is later than what it changes, as it is outside a test.
                        rig.tick()
                        let outcome = await writer.write(tool, arguments, turn: turn, run: &run)
                        return (outcome, run)
                    }.value
                }, enabled: true, writers: [1: all, 2: all, 3: all]))
    }

    /// Asks one typed question in a new chat over the indexed library, and waits for the reply.
    private func typedChat(
        _ rig: NotesRig, _ service: any AskStreamingService, _ text: String, scope: AskScope? = nil,
        runner given: AskRunner? = nil
    ) async throws -> (runner: AskRunner, chat: String, version: AskVersion) {
        while try await rig.store.advanceRetrievalBackfill(mayProceed: { true }) != .idle {}
        rig.tick()
        let runner = given ?? toolRunner(rig, service)
        let version = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: text, origins: [AskInputSpan(0..<text.utf16.count, .typed)],
            sentAt: rig.instant, lookIn: scope ?? .init(shipped: [.notes]))
        let chat = try await rig.store.createConversation(firstVersion: version, attachments: [], at: rig.instant)
        try await runner.enqueue(chatID: chat, versionID: version.id, model: model)
        await runner.waitForReply(in: chat)
        return (runner, chat, version)
    }

    /// A model that holds the early prompt until it is cancelled.
    private actor HeldModel: AskStreamingService {
        private(set) var cancelled: [UUID] = []
        private var held: (id: UUID, end: CheckedContinuation<Void, Never>)?
        private var waiting: CheckedContinuation<UUID, Never>?

        func earlyRequest() async -> UUID {
            if let held { return held.id }
            return await withCheckedContinuation { waiting = $0 }
        }

        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void) async throws
            -> LLMResult
        {
            let stats = LLMStats(modelID: request.expectedModelID ?? HardwareModelTiers.qwen4B)
            guard request.maxTokens == 1 else {
                return LLMResult(text: request.maxTokens == 0 ? "" : "At noon.", finish: .stop, stats: stats)
            }
            await withCheckedContinuation { end in
                held = (request.id, end)
                waiting?.resume(returning: request.id)
                waiting = nil
            }
            return LLMResult(text: "", finish: .cancelled, stats: stats)
        }

        func cancel(requestID: UUID) async {
            cancelled.append(requestID)
            if held?.id == requestID { held?.end.resume() }
            held = nil
        }
    }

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
            write: { tool, arguments, turn, run in
                await Task { @MainActor in
                    var run = run
                    let outcome = await writer.write(tool, arguments, turn: turn, run: &run)
                    afterWrite()
                    return (outcome, run)
                }.value
            }, enabled: true, writers: [1: writers, 2: writers, 3: writers])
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
