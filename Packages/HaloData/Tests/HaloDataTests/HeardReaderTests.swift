import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// What every reader of `meeting` does with a conversation Always-on heard (add-always-on D8, the table in design.md).
/// A change that adds a reader adds it here and to that table. The app's own readers are in
/// `AppTests/HeardReaderTests`, and the audio settings in `HeardRetentionTests`.
///
/// Two nets hold each other: triggers and queues keep a conversation out of the graph and search by meaning, and every
/// reader refuses one as well. So the readers are asked about a meeting that every index already holds, whose `origin`
/// is then switched: a reader without its condition still finds it.
@Suite struct HeardReaderTests {
    private static let word = "kumquat"
    private static let detector = GraphWordIndexer(detects: [("Cameron Northwind", .person)])

    private struct Reader {
        let name: String
        let finds: () async throws -> Bool
    }

    private func setOrigin(_ store: LocalStore, _ id: String, _ origin: MeetingOrigin) async throws {
        try await store.withWrite { db in
            try db.execute(sql: "UPDATE meeting SET origin = ? WHERE id = ?", arguments: [origin.rawValue, id])
        }
    }

    private func indexAll(_ f: GraphNameFixture, _ embedder: FakePassageEmbedder) async throws {
        try await f.index(Self.detector)
        try await indexEverything(f.store, embedder)
    }

    @Test func noReaderOfMeetingsFindsAConversationEvenOneTheIndexesHold() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let store = f.store
        let embedder = FakePassageEmbedder()
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Cameron Rivera", at: f.start)
            .identity
        for _ in 0..<2 {
            _ = try await store.createGraphIdentity(kind: .person, displayName: "Jon Rivera", at: f.start)
        }
        let id = try await store.createMeeting(
            createdAt: f.start, title: "Planning", sourceApp: nil, inPerson: true, language: "en",
            calendarSeriesKey: "weekly", occurrenceDate: f.start)
        try await store.setMeetingState(id: id, .processing)
        try await store.replaceSegments(
            meetingID: id, track: .me,
            with: [
                .init(
                    startMs: 0, endMs: 900,
                    text: "Cameron Rivera fixed the gutter. Jon Rivera saw a \(Self.word). Cameron Northwind agreed.")
            ], engine: "test", ms: 1)
        try await store.markFinalDone(id: id)
        try await indexAll(f, embedder)

        let lexical = RetrievalLexicalQuery(query: .init(terms: [.init(text: Self.word)]), notes: .none, meetings: true)
        let passage = try #require(try await store.retrievalLexicalPage(lexical).passages.first)
        let asked = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: "Who?", sentAt: askEpoch, lookIn: askScope())
        try await store.createConversation(firstVersion: asked, attachments: [], at: askEpoch)
        let reply = try await store.beginReply(versionID: asked.id, at: askEpoch)
        try await store.registerAskRetrievalInputs(replyID: reply, citations: [1: passage.citation])
        let projection = try #require(
            try await store.withDatabase { try RetrievalMeetingProjection.read($0, meetingID: id) })
        let chunk = try #require(
            try await store.withDatabase { try Int64.fetchOne($0, sql: "SELECT id FROM retrieval_chunk") })
        let aboutPerson = GraphNeighborQuery(
            nodeID: person.id, scope: f.scope, time: .during(nil), includeMentions: true)
        let evidence = try #require(try await store.graphTimeline(aboutPerson).rows.first?.evidenceID)
        let node = "meeting:\(id)"
        let calendar = Calendar(identifier: .gregorian)

        let readers = [
            Reader(name: "libraryRows") { try await store.libraryRows(.meeting).contains { $0.id == id } },
            Reader(name: "search spoken") { try await store.search(.meeting, query: Self.word) == [id] },
            Reader(name: "search title") { try await store.search(.meeting, query: "Planning") == [id] },
            Reader(name: "searchLibrary") {
                let query = SearchQuery.parse(Self.word, visibleKinds: [.note, .meeting, .dictation, .chat])
                return try await !store.searchLibrary(
                    query, kinds: [.note, .meeting, .dictation, .chat], calendar: calendar
                ).isEmpty
            },
            Reader(name: "searchLibrary filters only") {
                let query = SearchQuery.parse("type:meeting", visibleKinds: [.meeting])
                return try await !store.searchLibrary(query, kinds: [.meeting], calendar: calendar).isEmpty
            },
            Reader(name: "graphSourceScope") {
                let scope = try await store.graphSourceScope(
                    query: Self.word, tagPaths: [], includeNotes: true, includeMeetings: true, ownerIdentities: false,
                    calendar: calendar
                ).scope
                return scope.meetings.contains(id)
            },
            Reader(name: "calendarLinks") {
                try await !store.calendarLinks(seriesKey: "weekly", occurrence: nil).meetings.isEmpty
            },
            Reader(name: "retrieval projection") { try await store.snapshotMeetingForRetrieval(id: id) != nil },
            Reader(name: "retrieval projection is current") {
                try await store.withDatabase { try projection.isCurrent($0) }
            },
            Reader(name: "lexical passages") { try await !store.retrievalLexicalPage(lexical).passages.isEmpty },
            Reader(name: "complete retrieval sources") {
                try await store.completeRetrievalSources(kind: .meeting, ids: [id]) == [id]
            },
            Reader(name: "semantic passages") {
                let query = RetrievalLexicalQuery(query: AskQuery(terms: []), notes: .all, meetings: true)
                return try await store.semanticPassages(
                    near: embedder.vector("roof"), query: query, dictations: true, space: embedder.space, limit: 10
                ).contains { $0.id == id }
            },
            Reader(name: "semantic unit") {
                try await store.withDatabase { try SemanticUnit.read($0, .chunk(chunk)) } != nil
            },
            Reader(name: "ask citation") {
                try await store.askRetrievalCitation(replyID: reply, number: 1) != nil
            },
            Reader(name: "graph node") {
                try await store.graphNode(id: node, scope: f.scope, time: .during(nil)) != nil
            },
            Reader(name: "graph neighbors") { try await f.linked(to: person.id).contains(node) },
            Reader(name: "graph timeline") { try await !store.graphTimeline(aboutPerson).rows.isEmpty },
            Reader(name: "graph evidence") {
                try await store.graphEvidence(id: evidence, scope: f.scope, time: .during(nil)) != nil
            },
            Reader(name: "graph mentions") { try await store.snapshotGraphMeetingMentions(id: id) != nil },
            Reader(name: "graph name suggestions") {
                try await store.graphNameSuggestions(scope: f.scope).contains { $0.name == "Cameron Northwind" }
            },
            Reader(name: "graph inbox") {
                try await store.graphInbox(scope: f.scope).contains { $0.nodeKey == node }
            },
            Reader(name: "ask list_items") {
                try await store.askItemRows(kind: .meeting, limit: 10).contains { $0.id == id }
            },
            Reader(name: "ask open_item") { try await store.askMeetingTranscript(id: id) != nil },
            Reader(name: "meetings without a summary") {
                try await store.meetingsWithoutSummary(since: f.start.addingTimeInterval(-60)) == [id]
            },
            Reader(name: "meetingIDs") { try await store.meetingIDs(in: [.done]) == [id] },
        ]
        for reader in readers { #expect(try await reader.finds(), "\(reader.name) must find a meeting first") }
        try await setOrigin(store, id, .heard)
        for reader in readers { #expect(try await !reader.finds(), "\(reader.name) must not find a conversation") }

        // Work that others ask for: a new name, an answer, the seeds of an upgrade.
        try await store.withWrite { db in
            try db.execute(sql: "DELETE FROM graph_work")
            try GraphWorkPriority.raise(db, source: node)
            try GraphWorkPriority.raise(db, matching: [Self.word])
            try db.execute(sql: "DELETE FROM graph_name_scan")
            try db.execute(sql: "INSERT OR REPLACE INTO graph_meeting_seed(id) VALUES (1)")
            try db.execute(sql: "DELETE FROM retrieval_chunk")
            try db.execute(sql: "INSERT OR REPLACE INTO retrieval_seed(kind) VALUES ('meeting')")
        }
        while try await store.seedGraphMeetingWork(mayProceed: { true }) {}
        try await store.finishGraphNameScan(source: node, revision: String(projection.revision)) { true }
        while try await store.advanceRetrievalBackfill(mayProceed: { true }) != .idle {}
        func queued() async throws -> [Int] {
            try await store.withDatabase { db in
                try ["graph_work", "graph_name_scan", "retrieval_projection", "retrieval_chunk"].map {
                    try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \($0)") ?? -1
                }
            }
        }
        #expect(try await queued() == [0, 0, 0, 0])

        // The same calls queue the same row again once it is a meeting.
        try await setOrigin(store, id, .meeting)
        try await store.withWrite { try GraphWorkPriority.raise($0, matching: [Self.word]) }
        try await store.finishGraphNameScan(source: node, revision: String(projection.revision)) { true }
        #expect(try await queued() == [1, 1, 0, 0])
        for reader in readers.prefix(7) { #expect(try await reader.finds(), "\(reader.name)") }
        await store.close()
    }

    /// A real conversation from its first second to its last indexed row: nothing of it reaches the graph or search by
    /// meaning, whatever changes it, and a meeting beside it does.
    @Test func aConversationNeverReachesTheGraphOrSearchByMeaning() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let store = f.store
        let embedder = FakePassageEmbedder()
        _ = try await store.createGraphIdentity(kind: .person, displayName: "Cameron Rivera", at: f.start)
        let id = try await finishedHeard(store, at: f.start, words: "Cameron Rivera fixed the gutter, \(Self.word)")
        func traces() async throws -> [String] {
            try await store.withDatabase { db in
                let sources: [(String, String)] = [
                    ("graph_node", "key = 'meeting:' || ?"), ("graph_work", "source_id = ?"),
                    ("graph_membership", "source_id = ?"),
                    ("graph_name_scan", "source_key = 'meeting:' || ?"),
                    ("graph_name_candidate", "source_key = 'meeting:' || ?"),
                    ("retrieval_projection", "source_id = ?"), ("retrieval_work", "source_id = ?"),
                    ("retrieval_chunk", "source_id = ?"),
                ]
                return try sources.filter { table, clause in
                    try Bool.fetchOne(
                        db, sql: "SELECT EXISTS (SELECT 1 FROM \(table) WHERE \(clause))", arguments: [id]) == true
                }.map(\.0)
            }
        }
        #expect(try await traces().isEmpty)
        try await indexAll(f, embedder)
        #expect(try await traces().isEmpty)
        // Everything that moves the revision a meeting's indexes follow.
        try await heardWords(store, id, [(0, 900, "Cameron Rivera cleaned the gutter, \(Self.word)")])
        _ = try await store.renameMeeting(id: id, title: "Cameron Rivera", at: f.start)
        _ = try await store.setInPerson(id: id, false, at: f.start)
        try await store.prepareFinalTranscript(id: id, language: nil)
        try await heardWords(store, id, [(0, 400, "Cameron Rivera again"), (500, 900, Self.word)])
        try await store.trashMeeting(id: id, at: f.start)
        _ = try await store.restoreMeeting(id: id, at: f.start)
        let line = try #require(try await store.meetingSegments(id: id).first)
        try await store.redactMeetingSegment(meetingID: id, segmentID: line.id)
        try await store.zeroHeard(id: id, samples: 0..<1_600)
        #expect(try await traces().isEmpty)
        try await indexAll(f, embedder)
        #expect(try await traces().isEmpty)
        let vectors = try await store.withDatabase {
            try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM semantic_passage")
        }
        #expect(vectors == 0)

        let meeting = try await f.meeting("Cameron Rivera fixed the roof")
        try await indexAll(f, embedder)
        let indexed = try await store.withDatabase { db in
            try String.fetchSet(
                db,
                sql:
                    "SELECT source_id FROM retrieval_chunk UNION SELECT source_id FROM graph_membership WHERE kind = 'meeting'"
            )
        }
        #expect(indexed == [meeting])
        await store.close()
    }

    /// No summary, so no action items (`meeting_summary_generation`), whoever asks.
    @Test func aConversationNeverGetsASummary() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let store = f.store
        let heard = try await finishedHeard(store, at: f.start, words: "I will send the budget")
        let meeting = try await f.meeting("I will send the budget")
        for id in [heard, meeting] {
            let input = try #require(try await store.meetingSummaryInput(id: id))
            let draft = MeetingSummaryDraft(
                template: "general", modelID: "test", milliseconds: 1, droppedLines: 0,
                lines: [
                    .init(
                        kind: .action, text: "Send the budget", owner: "Me", duePhrase: nil, dueDay: nil,
                        segmentIDs: [try #require(input.segments.first).id])
                ])
            if id == heard {
                await #expect(throws: DatabaseError.self) {
                    try await store.saveMeetingSummary(draft, for: input, at: f.start)
                }
            } else {
                _ = try await store.saveMeetingSummary(draft, for: input, at: f.start)
            }
        }
        #expect(try await store.meetingSummary(meetingID: heard) == nil)
        #expect(try await store.meetingSummary(meetingID: meeting) != nil)
        #expect(try await store.actionItems().allSatisfy { $0.meetingID == meeting })
        await store.close()
    }

    /// Tell Speakers Apart is a choice for meetings the owner starts (D14). A plain Redo still works.
    @Test func aConversationsVoicesAreNeverCompared() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let heard = try await finishedHeard(f.store, at: f.start, words: "budget")
        await #expect(throws: StoreError.invalidJournal) {
            try await f.store.prepareFinalTranscript(id: heard, language: "de", comparesVoices: true)
        }
        let record = try #require(try await f.store.meeting(id: heard))
        #expect(!record.comparesVoices && record.state == .done && record.language == "en")
        try await f.store.prepareFinalTranscript(id: heard, language: nil)
        #expect(try await f.store.meeting(id: heard)?.state == .processing)
        await f.store.close()
    }

    @Test func aConversationIsNeverLinkedToACalendarEvent() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let id = try await finishedHeard(f.store, at: f.start, words: Self.word)
        let kept = try #require(try await f.store.meeting(id: id))
        try await f.store.linkMeetingCalendar(id: id, title: "Weekly", seriesKey: "weekly", occurrenceDate: f.start)
        #expect(try await f.store.meeting(id: id) == kept)
        await f.store.close()
    }

    /// The readers that must include conversations: what erases, what recovers, and Forget's list of places.
    @Test func erasureReachesConversations() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let store = f.store
        var ids: [String] = []
        for _ in 0..<4 { ids.append(try await finishedHeard(store, at: f.start, words: "Jon leads \(Self.word)")) }
        #expect(try await store.heardIDs(in: [.done]) == ids.sorted())
        #expect(try await store.askItemRows(kind: .heard, limit: 10).isEmpty)
        #expect(try await store.meetingTitle(id: ids[0]) == nil)

        let memory = try await store.save("Jon leads \(Self.word)", from: .typed(typed("Jon leads \(Self.word)")))
        let places = try await store.memoryForgetQuestion(id: memory).alsoIn
        #expect(Set(places.map(\.id)).isSuperset(of: ids))

        let rows = try await store.libraryRows(.heard)
        #expect(Set(rows.map(\.id)) == Set(ids) && rows.allSatisfy { $0.title == "Conversation" })
        #expect(rows.allSatisfy { $0.audioMilliseconds == 1_000 && $0.meetingState == .done && $0.inPerson })
        #expect(try await store.libraryRows(.meeting).isEmpty)

        let meeting = try await finishedMeeting(store, at: f.start)
        for id in ids + [meeting] { try await store.trashMeeting(id: id, at: f.start) }
        #expect(try await store.libraryRows(.heard).isEmpty)
        let trash = try await store.trashRows()
        #expect(Set(trash.filter { $0.kind == .heard }.map(\.id)) == Set(ids))
        #expect(trash.filter { $0.kind == .meeting }.map(\.id) == [meeting] && trash.count == 5)
        #expect(Set(trash.map(\.title)) == ["Conversation", "Meeting"])
        #expect(try await store.deleteTrashedItem(id: meeting, kind: .meeting))
        _ = try await store.restoreMeeting(id: ids[0], at: f.start)
        #expect(try await store.deleteTrashedItem(id: ids[0], kind: .heard) == false)
        #expect(try await store.deleteTrashedItem(id: ids[1], kind: .heard))
        #expect(try await store.meeting(id: ids[1]) == nil)
        try await store.trashMeeting(id: ids[0], at: f.start.addingTimeInterval(86_400))
        try await store.runRetention(at: f.start.addingTimeInterval(StoreTime.retentionSeconds))
        #expect(try await store.trashRows().map(\.id) == [ids[0]])
        try await store.emptyTrash()
        #expect(try await store.meeting(id: ids[0]) == nil)
        #expect(regularFiles(under: f.files.root.appending(path: "Audio")).isEmpty)
        await store.close()
    }
}
