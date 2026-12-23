import Foundation
import HaloCore
import HaloPlatform
import HaloUI
import Testing

@testable import Halo
@testable import HaloData

/// What the app's own readers of meetings do with a conversation Always-on heard (add-always-on D8, the table in
/// design.md). The store's readers are in HaloDataTests' `HeardReaderTests`. A change that adds a reader adds its row
/// to the table and here. Every case reads a meeting with the same words beside the conversation, so it cannot pass
/// by finding nothing.
@MainActor @Suite struct HeardReaderTests {
    private static let word = "kumquat"
    private static let turns: [(track: MeetingTrack, text: String)] = [
        (.me, "We agreed to plant the \(word) in March because the garden is late this year."),
        (.me, "Fine, I will send the budget to the whole team before we talk again next week."),
        (.me, "Good, then the shed waits for the numbers and we look at the plan after that."),
        (.me, "That works for me, and I think we covered everything we wanted to cover today."),
    ]
    private let now = Date(timeIntervalSince1970: 1_798_194_600)  // December 25, 2026, morning UTC

    /// A finished conversation and a finished meeting that say the same.
    private func library() async throws -> (temporary: TemporaryStore, heard: String, meeting: String) {
        let temporary = try await TemporaryStore()
        let store = temporary.store
        let meeting = try await store.finishedMeeting(at: now, turns: Self.turns)
        let heard = try await store.createHeard(startedAt: now, language: "en", textExpiresAt: nil)
        try await store.finishHeard(id: heard, endedAt: now.addingTimeInterval(30))
        let segments = Self.turns.enumerated().map { index, turn in
            LiveTranscriptSegment(
                startMilliseconds: index * 7_000, endMilliseconds: index * 7_000 + 6_000, text: turn.text)
        }
        try await store.commitFinalTranscript(
            id: heard,
            tracks: [
                .me: MeetingTranscript(
                    segments: segments, engine: .ultra, audioMilliseconds: 30_000, decodeMilliseconds: 1)
            ])
        #expect(try await store.meeting(id: heard)?.state == .done)
        return (temporary, heard, meeting)
    }

    /// Until slice 1b gives conversations their own list, no list of the window shows one, search and Trash included.
    @Test func theLibraryWindowShowsOnlyTheMeeting() async throws {
        let (temporary, heard, meeting) = try await library()
        defer { temporary.remove() }
        let model = LibraryWindowModel(store: temporary.store, defaults: LibraryTestStore.defaults())
        await model.storeOpened()
        #expect(model.state.snapshot.meetings.map(\.id) == [meeting])
        model.state.lens.query = Self.word
        #expect(await eventually { model.state.search?.groups.flatMap(\.rows).map(\.itemID) == [meeting] })
        for id in [heard, meeting] { try await temporary.store.trashMeeting(id: id, at: now) }
        await model.reload()
        #expect(model.state.trashRows.map(\.itemID) == [meeting])
        #expect(LibraryWindowModel.scope(.heard) == .heard)
        #expect(!LibraryWindowModel.scopes(LibrarySectionRegistry.shipping.visibleKinds).contains(.heard))
    }

    @Test func aNoteIsOfferedOnlyTheMeeting() async throws {
        let (temporary, _, meeting) = try await library()
        defer { temporary.remove() }
        let source = NoteInsertSource(
            store: temporary.store, noteID: "none", title: "The \(Self.word) plan", calendar: .current, now: now)
        for query in ["", Self.word] {
            let items = await source.sections(query: query, kinds: Set(InsertItem.Kind.allCases)).flatMap(\.items)
            #expect(items.map(\.itemID) == [meeting], "\(query.isEmpty ? "related and recent" : "results")")
        }
    }

    @Test func askReadsOnlyTheMeeting() async throws {
        let (temporary, _, meeting) = try await library()
        defer { temporary.remove() }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        for question in ["When do we plant the \(Self.word)?", "Summarize today's meetings"] {
            let result = try await AskRetriever(store: temporary.store).retrieve(
                question, scope: AskScope(shipped: [.meetings, .dictations, .notes, .chats]), now: now,
                calendar: calendar)
            #expect(Set(result.sources.map(\.itemID)) == [meeting])
        }
    }

    /// Ask's tools (add-agent-tools D5): `list_items` gives the conversation no number, `search_library` finds only the
    /// meeting, and `open_item` refuses the conversation even when a run holds a number for it.
    @Test func asksToolsReachOnlyTheMeeting() async throws {
        let (temporary, heard, meeting) = try await library()
        defer { temporary.remove() }
        let store = temporary.store
        while try await store.advanceRetrievalBackfill(mayProceed: { true }) != .idle {}
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let scope = AskScope(shipped: [.meetings, .dictations, .notes, .chats])
        let question = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: "Which meetings were there?", sentAt: now, lookIn: scope)
        try await store.createConversation(firstVersion: question, attachments: [], at: now)
        let reader = AgentReader(
            store: store, retriever: AskRetriever(store: store), scope: scope,
            replyID: try await store.beginReply(versionID: question.id, at: now), chatID: nil, now: now,
            calendar: calendar)
        func arguments(_ tool: AgentToolName, _ json: String) throws -> AgentArguments {
            try AgentArguments(
                LLMToolCall(name: tool.rawValue, arguments: json), offered: AgentTools.offered(changes: false))
        }

        var run = AgentRun(passages: [])
        let list = try arguments(.listItems, #"{"kind":"meetings"}"#)
        _ = try await reader.read(.listItems, list, run: &run).result.get()
        #expect(run.source(1)?.id == meeting && run.source(2) == nil)
        let search = try arguments(.searchLibrary, #"{"words":"\#(Self.word)"}"#)
        var searchRun = AgentRun(passages: [])
        let found = try await reader.read(.searchLibrary, search, run: &searchRun)
        #expect(!found.sources.isEmpty && found.sources.allSatisfy { $0.itemID == meeting })

        let open = try arguments(.openItem, #"{"item":1}"#)
        var meetingRun = AgentRun(passages: [.init(kind: "meeting", id: meeting)])
        #expect(try await reader.read(.openItem, open, run: &meetingRun).result.get().contains(Self.word))
        var heardRun = AgentRun(passages: [.init(kind: "meeting", id: heard)])
        let refused = try await reader.read(.openItem, open, run: &heardRun)
        #expect(
            refused.result == .failure(AgentCallError("item 1 is gone or outside Look In for this question"))
                && refused.sources.isEmpty)
    }

    /// No summary by itself, at launch, or for a caller that asks by id, so the language model never reads one.
    @Test func noSummaryIsWrittenForAConversation() async throws {
        let (temporary, heard, _) = try await library()
        defer { temporary.remove() }
        let service = FakeSummaryService([])
        let name = "halo-heard-summary-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = MeetingSettings(defaults: defaults)
        let summarizer = MeetingSummarizer(
            .init(
                store: temporary.store, service: service, model: { .ready(ModelRegistry.qwen35_9B) },
                isRecording: { false }, settings: settings, now: { now }))
        await summarizer.transcriptWritten(heard)
        await summarizer.settle()
        summarizer.summarize(heard, template: .general)
        await summarizer.settle()
        #expect(service.requests.isEmpty && service.activations.isEmpty)
        #expect(summarizer.failures.isEmpty && summarizer.activities.isEmpty)
        #expect(settings.unfinishedSummaries.isEmpty)
        #expect(try await temporary.store.meetingSummary(meetingID: heard) == nil)
        #expect(try await temporary.store.actionItems().isEmpty)
    }
}
