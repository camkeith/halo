import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// The donor upgrade matrix for `v32-graph-layout` and `v34-graph-named-views` (add-graph-view task 2.2).
/// Deliberately separate from `MigrationTests`, which pins the SQL text and the registration order: this suite
/// upgrades a populated donor, reopens it twice, and then exercises the layout and named-view stores on the
/// upgraded library. Nothing here touches the network, a model or a real permission.
@Suite struct GraphLayoutMigrationTests {
    private let date = Date(timeIntervalSince1970: 1_800_000_000)
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    /// Donor schemas, oldest first. `nil` is a library built at the current head.
    static let donors: [String?] = [
        "v5-personalization", "v12-trash", "v23-knowledge-graph", "v31-graph-meeting-roots", nil,
    ]

    /// The dictation journal writes the `previous_*` columns `v6-retry-previous` adds, so a v5 donor is seeded
    /// without audio. Later donors carry sealed frames across the upgrade.
    private func donorKeepsAudio(_ target: String?) -> Bool { target != "v5-personalization" }

    @Test(arguments: donors)
    func aPopulatedDonorUpgradesTwiceAndKeepsItsRows(_ target: String?) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let plan = try LocalStore.migrationPlan().migrations

        // MARK: Seed the donor
        var dictation: String?
        var meeting: String?
        var frames = 0
        let journal = UUID()
        if let target {
            let donor = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: target)
            try await donor.open()
            let applied = try await donor.migrationIdentifiers()
            #expect(applied == Array(plan.prefix(applied.count)))
            #expect(applied.last == target)
            dictation = try await donor.insertDictation(
                rawText: "donor sentinel", cleanedText: "Donor sentinel.", bundleID: "com.apple.Notes",
                createdAt: date)
            meeting = try await donor.insertMeeting(title: "Donor meeting", createdAt: date)
            if donorKeepsAudio(target) {
                try await donor.beginDictationJournal(
                    id: journal, createdAt: date, language: "en", mode: nil, appName: nil, bundleID: nil,
                    expiresAt: nil, audioExpiresAt: nil)
                try await donor.appendJournal(id: journal, samples: sineSamples(32_000))
                try await donor.finishDictationJournal(id: journal, text: textFields("donor audio sentinel"))
                frames = try await donor.read { db in
                    try Int.fetchOne(db, sql: "SELECT COALESCE(SUM(frame_count),0) FROM recording") ?? 0
                }
                #expect(frames > 0)
            }
            await donor.close()
        }

        // MARK: Upgrade and reopen twice
        for pass in 0..<2 {
            let store = fixture.store()
            try await store.open()
            #expect(try await store.migrationIdentifiers() == plan)
            if let dictation {
                let kept = try await store.read { db in
                    try String.fetchOne(db, sql: "SELECT raw_text FROM dictation WHERE id = ?", arguments: [dictation])
                }
                #expect(kept == "donor sentinel")
            }
            if let meeting {
                #expect(try await store.meeting(id: meeting)?.title == "Donor meeting")
            }
            if frames > 0 {
                let kept = try await store.read { db in
                    try Int.fetchOne(db, sql: "SELECT COALESCE(SUM(frame_count),0) FROM recording") ?? 0
                }
                #expect(kept == frames, "sealed audio frames survived reopen \(pass + 1)")
            }
            for table in ["graph_layout", "graph_named_view", "graph_named_view_tag", "graph_named_view_change_tag"] {
                #expect(try await store.read { try $0.tableExists(table) }, "\(table) exists after reopen \(pass + 1)")
            }
            await store.close()
        }

        // MARK: Exercise the upgraded library
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let plans = try await store.createNote(title: "Plan", body: "Rail #Donor/Upgrade", at: date)
        let source = try await store.createNote(title: "Journal", body: "See [[Plan]]", at: date)
        try await store.reindexNote(id: plans)
        try await store.reindexNote(id: source)
        try await store.addAttachment(
            noteID: plans, name: "chart.png", contentType: "image/png", data: Data([0x89, 0x50, 0x4E, 0x47]),
            taint: .firstParty, at: date)
        #expect(try await store.attachmentData(name: "chart.png")?.data.count == 4)
        let hits = try await store.searchLibrary(
            SearchQuery.parse("Rail", visibleKinds: [.note]), kinds: [.note], calendar: calendar)
        #expect(
            hits.groups.flatMap(\.hits).contains { $0.id == plans }, "FTS finds the note body after the upgrade")
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Cameron", at: date).identity.id
        let key = NoteGraph.noteKey(plans)

        // MARK: Layout rows, invalid coordinates, stale checkpoints and purge
        let grant = try await access(store)
        let web = GraphLayoutPosition(id: key, x: 11, y: -7, pinned: true)
        let pin = try await store.setGraphPin(.web, position: web, access: grant, at: date)
        let current = try await access(store)
        #expect(try await store.graphLayout(.web, ids: [key], access: current) == [web])
        for value in [Double.nan, .infinity, 1e10] {
            await #expect(throws: StoreError.conflict) {
                try await store.setGraphPin(
                    .web, position: GraphLayoutPosition(id: key, x: value, y: 0, pinned: true), access: current,
                    at: date)
            }
        }
        // A Strata row never carries y, and a Web row always does.
        await #expect(throws: StoreError.conflict) {
            try await store.setGraphPin(
                .strata, position: GraphLayoutPosition(id: key, x: 1, y: 1, pinned: true), access: current, at: date)
        }
        // The pin advanced the generation, so the pre-pin grant can no longer checkpoint.
        await #expect(throws: StoreError.conflict) {
            try await store.checkpointGraphLayout(
                .strata, positions: [GraphLayoutPosition(id: person, x: 3, y: nil, pinned: false)], access: grant)
        }
        _ = try await store.checkpointGraphLayout(
            .strata, positions: [GraphLayoutPosition(id: person, x: 3, y: nil, pinned: false)],
            access: try await access(store))

        // MARK: A named view round-trips, undoes and survives a reopen
        let generation = try await store.vaultExportGeneration()
        let saved = try await store.saveGraphNamedView(
            GraphNamedViewSettings(
                name: "Donor view", range: .relative(.last7Days), asOf: nil, tagPaths: ["Donor/Upgrade"],
                layout: .strata, mode: .canvas),
            generation: generation, at: date)
        #expect(try await store.graphNamedViews(generation: saved.generation) == [saved.view])
        await store.close()

        let reopened = fixture.store()
        try await reopened.open()
        let afterReopen = try await access(reopened)
        #expect(try await reopened.graphLayout(.web, ids: [key], access: afterReopen) == [web])
        #expect(
            try await reopened.graphLayout(.strata, ids: [person], access: afterReopen)
                == [GraphLayoutPosition(id: person, x: 3, y: nil, pinned: false)])
        let views = try await reopened.graphNamedViews(generation: afterReopen.generation)
        #expect(views.map(\.settings.name) == ["Donor view"])
        #expect(views.first?.settings.tagPaths == ["Donor/Upgrade"])

        // Undo and Trash still work on the upgraded library. Undoing a pin keeps the settled position, unpinned.
        #expect(try await reopened.undoChangeSet(id: pin.changeSetID, at: date).state == .undone)
        #expect(
            try await reopened.graphLayout(.web, ids: [key], access: try await access(reopened))
                == [GraphLayoutPosition(id: key, x: 11, y: -7, pinned: false)])
        let rowID = try await reopened.read { db in
            try String.fetchOne(
                db, sql: "SELECT id FROM graph_layout WHERE node_key = ? AND layout = 'web'", arguments: [key])
        }
        _ = try await reopened.trashNote(id: source, at: date)
        try await reopened.deleteNoteNow(id: plans)
        // Erasing the node erases its layout row and the pin's journal payload, position values included.
        let left = try await reopened.read { db in
            try Int.fetchOne(
                db,
                sql: """
                    SELECT (SELECT count(*) FROM graph_layout WHERE node_key = ?)
                        + (SELECT count(*) FROM change_field WHERE object_kind = 'graphPin' AND object_id = ?)
                    """, arguments: [key, rowID])
        }
        #expect(left == 0)
        await reopened.close()
    }

    @Test func anEmptyLibraryOpensWithBothGraphViewTablesAndNoRows() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let counts = try await store.read { db in
            [
                try Int.fetchOne(db, sql: "SELECT count(*) FROM graph_layout") ?? -1,
                try Int.fetchOne(db, sql: "SELECT count(*) FROM graph_named_view") ?? -1,
            ]
        }
        #expect(counts == [0, 0])
        let generation = try await store.vaultExportGeneration()
        #expect(try await store.graphNamedViews(generation: generation).isEmpty)
        // No node, so no layout access is granted for one.
        let grant = try await access(store)
        await #expect(throws: StoreError.conflict) {
            try await store.setGraphPin(
                .web, position: GraphLayoutPosition(id: "note:missing", x: 0, y: 0, pinned: true), access: grant,
                at: date)
        }
        await store.close()
    }

    private func access(_ store: LocalStore) async throws -> GraphLayoutAccess {
        let presentation = await store.graphPresentationFence.presentationID
        return GraphLayoutAccess(
            scope: GraphEvidenceScope(
                notes: .all, meetings: .all, relationScopes: ["owner"], ownerIdentities: true), time: .during(nil),
            generation: try await store.vaultExportGeneration(), presentationID: try #require(presentation))
    }
}
