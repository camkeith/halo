import CryptoKit
import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite struct MigrationTests {
    private let digest = "f06dcfa3ff974a43a170288d74ac5f830a48e25d14e04e37ad8cf3565da554f7"
    private let v2Digest = "9457a8e945f6aecdc1bbce63439b3e8f74905b96d312eeb06ab6b43b87ddfe90"
    private let v3Digest = "1efc486a5fd844fdd83f19db0b4c26224776b8a1292dac99e49e1fdf133bcf9d"
    private let v4Digest = "3b19bfa2f59a04d3be8fc1a49c298a18a6a0e2e4f1b1baa82d0d9a3145ac7e65"
    private let v5Digest = "653ba3c3bfcef9f08bd6b731cf669af85d6bffba625b5354eb74682d1962e8da"
    private let notesDigest = "b4c0aed18b3d2c305fd4743319fc2917944304618a84e72c32024ff49bfe5557"
    private let v6Digest = "eb5e6d8edbdf61567a498d4856c8b9908e8377286d357608262c9c2f2b3e2ad8"
    private let meetingDigest = "3b8f4e931daf823213c480d962b2d396bb3cdadac96fc24678c3055060a10561"
    private let v6AskDigest = "83c1649eb5908028df40b33eded012b0f6b0c6b39a569dc9be2af89eb84950b5"
    private let v8Digest = "21af06720146ead34ef45fce75963902bf8bb06c9dd4092147a46720c09c7b75"
    private let trashDigest = "bc96250b08407bd22fc92b113da77d7871019567d77443564ed9e179b366cc81"
    private let fieldGroupsDigest = "3d0ab8ede23d7459bdb8e48d67e95193dd7cc9bdae29fd5be81e5266074357d9"
    private let dictationPrecisionDigest = "8071f0490b3d4add39edad0b34521e9678908762253b29474814822956360116"
    /// `migrationIdentifiers()` reads them in the order they were applied: the v1 train's registration order.
    private let identifiers = [
        "v1", "v2", "v3", "v4-library-views", "v5-personalization", "v6-retry-previous", "v6-ask",
        "v6-meeting-capture", "v7-notes-editor", "v8-speech-timing", "v9-dictionary-snippet-trash",
        "v10-dictation-field-groups", "v11-dictation-start-precision", "v12-trash", "v13-notes-vault",
        "v14-meeting-notes", "v15-meeting-purge", "v16-meeting-redaction", "v17-ask-meeting-sources",
        "v18-ask-meeting-lineage", "v19-ask-meeting-citation-writes", "v20-context-retrieval",
        "v21-meeting-retrieval-revisions", "v22-note-retrieval-revisions", "v23-knowledge-graph",
        "v24-retrieval-projection", "v25-ask-retrieval-lineage", "v26-graph-note-work", "v27-graph-meeting-work",
        "v28-dictation-publication", "v29-graph-alias", "v30-calendar-graph-grant",
        "v31-graph-meeting-roots",
        "v32-graph-layout",
        "v33-graph-sources",
        "v34-graph-named-views",
        "v35-meeting-calendar-proof",
        "v36-graph-inbox-seed",
        "v37-graph-name-review",
        "v39-meeting-summaries",
        "v41-semantic-index",
        "v43-learned-sources",
        "v44-agent-memory",
        "v46-meeting-speakers",
        "v47-ask-steps",
        "v48-always-on",
        "v49-mcp-servers",
        "v53-writing-signs",
    ]
    private let timingColumns = [
        "speech_ms", "word_count", "tz_offset_min", "previous_speech_ms", "previous_word_count",
    ]
    private let askTables = [
        "ask_conversation", "ask_turn", "ask_version", "ask_reply", "ask_source", "ask_blob",
        "ask_version_attachment",
    ]
    private let personalizationTables = [
        "dictionary_entry", "dictionary_alias", "vocabulary_tombstone", "learn_candidate", "snippet",
        "dictation_replacement",
    ]

    @Test func checksumManifestMatchesTheRegisteredMigrationOrder() throws {
        let root = repoRoot()
        let directory = "Packages/HaloData/Sources/HaloData/Migrations"
        let orderedIDs = try LocalStore.migrationPlan().migrations
        let paths = orderedIDs.map { "\(directory)/\($0).sql" }
        let files = try FileManager.default.contentsOfDirectory(atPath: root.appending(path: directory).path)
        #expect(Set(files.filter { $0.hasSuffix(".sql") }) == Set(orderedIDs.map { "\($0).sql" }))

        let manifest = try String(
            contentsOf: root.appending(path: "Packages/HaloData/Migrations.sha256"), encoding: .utf8)
        let checksums = try paths.map { path in
            let data = try Data(contentsOf: root.appending(path: path))
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            return "\(hash)  \(path)"
        }
        #expect(manifest.split(separator: "\n").map(String.init) == checksums)
    }

    @Test func v1TextMatchesThePin() throws {
        let url = repoRoot().appending(path: "Packages/HaloData/Sources/HaloData/Migrations/v1.sql")
        let data = try Data(contentsOf: url)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(hash == digest)
    }

    @Test func v2TextMatchesThePin() throws {
        let url = repoRoot().appending(path: "Packages/HaloData/Sources/HaloData/Migrations/v2.sql")
        let data = try Data(contentsOf: url)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(hash == v2Digest)
    }

    @Test func v3TextMatchesThePin() throws {
        let url = repoRoot().appending(path: "Packages/HaloData/Sources/HaloData/Migrations/v3.sql")
        let data = try Data(contentsOf: url)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(hash == v3Digest)
    }

    @Test func meetingCaptureTextMatchesThePin() throws {
        let url = repoRoot().appending(
            path: "Packages/HaloData/Sources/HaloData/Migrations/v6-meeting-capture.sql")
        let data = try Data(contentsOf: url)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(hash == meetingDigest)
    }

    @Test func aV3StoreWithDictationsMigratesOnce() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v3")
        try await old.open()
        #expect(try await old.migrationIdentifiers() == ["v1", "v2", "v3"])
        let id = try await old.insertDictation(
            rawText: "kept as it was", cleanedText: "Kept as it was.", bundleID: "com.apple.Notes", createdAt: Date())
        let meeting = try await old.insertMeeting(title: "Before meetings", createdAt: Date())
        let before = try await old.withDatabase { db in
            try Row.fetchOne(db, sql: "SELECT * FROM dictation WHERE id = ?", arguments: [id])
                .map { row in row.databaseValues.map(\.description) }
        }
        await old.close()

        let store = fixture.store()
        try await store.open()
        #expect(try await store.migrationIdentifiers() == identifiers)
        let after = try await store.withDatabase { db in
            try Row.fetchOne(db, sql: "SELECT * FROM dictation WHERE id = ?", arguments: [id])
                .map { row in row.databaseValues.map(\.description) }
        }
        // v5 appends corrected_text, v6-retry-previous the five previous_* columns (0 for
        // previous_ai_edit_undone), v8-speech-timing five nullable timing columns, then
        // field_group_id (NULL) and created_at_fraction (0). Every v3 column is unchanged.
        let v3Row = try #require(before)
        let v6Row = try #require(after)
        #expect(Array(v6Row.prefix(v3Row.count)) == v3Row)
        let extra = Array(v6Row.dropFirst(v3Row.count))
        #expect(
            Array(extra.prefix(11)) == [
                "NULL", "NULL", "NULL", "NULL", "0", "NULL", "NULL", "NULL", "NULL", "NULL", "NULL",
            ])
        #expect(extra.count == 14)
        #expect(extra.last == "NULL")
        let (group, fraction) = try await store.withDatabase { db -> (String?, Double) in
            let added = try #require(
                try Row.fetchOne(
                    db, sql: "SELECT field_group_id, created_at_fraction FROM dictation WHERE id = ?",
                    arguments: [id]))
            let group: String? = added["field_group_id"]
            let fraction: Double = added["created_at_fraction"]
            return (group, fraction)
        }
        #expect(group == nil)
        #expect(fraction == 0)
        let record = try #require(try await store.meeting(id: meeting))
        #expect(record.state == .done)
        #expect(record.title == "Before meetings")
        #expect(record.othersCaptured == .unknown)
        #expect(!record.inPerson)
        await store.close()

        let again = fixture.store()
        try await again.open()
        #expect(try await again.migrationIdentifiers() == identifiers)
        let count = try await again.withDatabase { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM dictation")
        }
        #expect(count == 1)
    }

    /// add-always-on D3: every meeting stays one, and only a meeting reaches the graph and search by meaning.
    @Test func alwaysOnAddsAnOriginAndKeepsConversationsOutOfTheGraph() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let start = try meetingDate("2026-12-01T09:00:00Z")
        func row(_ store: LocalStore, _ id: String) async throws -> [String] {
            try await store.withDatabase { db in
                try Row.fetchOne(db, sql: "SELECT * FROM meeting WHERE id = ?", arguments: [id])
                    .map { row in row.databaseValues.map(\.description) } ?? []
            }
        }
        /// Each trigger's text, with white space folded.
        func triggers(_ store: LocalStore) async throws -> [String: String] {
            try await store.withDatabase { db in
                Dictionary(
                    uniqueKeysWithValues: try Row.fetchAll(
                        db, sql: "SELECT name, sql FROM sqlite_schema WHERE type = 'trigger'"
                    ).map { row in
                        (
                            row["name"] as String,
                            (row["sql"] as String).split(whereSeparator: \.isWhitespace).joined(separator: " ")
                        )
                    })
            }
        }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v47-ask-steps")
        try await old.open()
        let meeting = try await finishedMeeting(old, at: start, title: "Before")
        let before = try await row(old, meeting)
        let oldTriggers = try await triggers(old)
        await old.close()
        let next = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v48-always-on")
        try await next.open()
        let newTriggers = try await triggers(next)
        await next.close()

        let store = fixture.store()
        try await store.open()
        #expect(try await row(store, meeting) == before + ["\"meeting\"", "NULL"])
        let record = try #require(try await store.meeting(id: meeting))
        #expect(record.origin == .meeting && record.heardExpiresAt == nil && record.recordings.count == 2)

        // Six triggers changed, each only by its condition. One rebuilt from an older text would undo a later migration.
        #expect(Set(newTriggers.keys) == Set(oldTriggers.keys))
        let changed = newTriggers.filter { $0.value != oldTriggers[$0.key] }
        #expect(
            Set(changed.keys) == [
                "graph_meeting_root_insert", "graph_meeting_root_update", "graph_meeting_work_insert",
                "graph_meeting_work_update", "retrieval_project_meeting", "meeting_summary_generation",
            ])
        for (name, sql) in changed {
            var stripped = sql
            for condition in [" AND new.origin='meeting'", " OR new.origin<>'meeting'", " AND origin='meeting'"] {
                stripped = stripped.replacingOccurrences(of: condition, with: "")
            }
            #expect(stripped == oldTriggers[name], "\(name)")
        }

        let stamp = StoreTime.string(from: start)
        for origin in ["heard", "meeting"] {
            try await store.withWrite { db in
                // One that arrives done, and one that gets there as a recording does.
                for (id, state) in [("\(origin)-inserted", "done"), ("\(origin)-finished", "recording")] {
                    try db.execute(
                        sql: "INSERT INTO meeting(id,created_at,started_at,state,origin) VALUES (?,?,?,?,?)",
                        arguments: [id, stamp, stamp, state, origin])
                }
                try db.execute(sql: "UPDATE meeting SET state='done' WHERE id=?", arguments: ["\(origin)-finished"])
            }
        }
        func sources(_ sql: String) async throws -> Set<String> {
            try await store.withDatabase { try String.fetchSet($0, sql: sql) }
        }
        #expect(
            try await sources("SELECT substr(key,9) FROM graph_node WHERE kind='meeting'")
                == [meeting, "meeting-inserted", "meeting-finished"])
        #expect(
            try await sources("SELECT source_id FROM graph_work WHERE kind='meeting'").isSuperset(
                of: ["meeting-inserted", "meeting-finished"]))
        #expect(
            try await sources("SELECT source_id FROM graph_work UNION SELECT source_id FROM retrieval_projection")
                .isDisjoint(with: ["heard-inserted", "heard-finished"]))
        #expect(try await sources("SELECT source_id FROM retrieval_projection").contains("meeting-finished"))
        // A row that stops being a meeting leaves the queues with its next change.
        try await store.withWrite { db in
            try db.execute(sql: "UPDATE meeting SET origin='heard' WHERE id='meeting-finished'")
            try db.execute(
                sql: "UPDATE meeting SET retrieval_revision=retrieval_revision+1 WHERE id='meeting-finished'")
        }
        #expect(
            try await !sources("SELECT source_id FROM graph_work UNION SELECT source_id FROM retrieval_projection")
                .contains("meeting-finished"))
        await #expect(throws: DatabaseError.self) {
            try await store.withWrite { try $0.execute(sql: "UPDATE meeting SET origin='other'") }
        }
        await store.close()
    }

    @Test func meetingTablesAndTriggerExist() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let names = try await store.withDatabase { db in
            try String.fetchSet(db, sql: "SELECT name FROM sqlite_master")
        }
        for name in ["meeting_span", "transcript_segment", "transcript_fts", "meeting_journal_ad"] {
            #expect(names.contains(name))
        }
        let columns = try await store.withDatabase { db in
            try Row.fetchAll(db, sql: "PRAGMA table_info(meeting)").map { row -> String in row["name"] }
        }
        for column in [
            "state", "source_app", "in_person", "calendar_series_key", "occurrence_date", "others_captured",
            "auto_stop_reason", "trashed_at", "language", "duration_ms", "final_engine", "final_ms",
            "final_stopped_ms", "speaker_others",
        ] {
            #expect(columns.contains(column))
        }
        let recording = try await store.withDatabase { db in
            try Row.fetchAll(db, sql: "PRAGMA table_info(recording)").map { row -> String in row["name"] }
        }
        #expect(recording.contains("track"))
        #expect(recording.contains("start_offset_ms"))
    }

    /// Spec "Secure delete": a deleted segment's text is gone from the FTS shadow tables.
    @Test func aDeletedSegmentLeavesNoTextInTheShadowTables() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let token = "halosegment\(UUID().uuidString.prefix(8).lowercased())"
        let meeting = try await store.insertMeeting(title: nil, createdAt: Date())
        try await store.insertLiveSegments(
            meetingID: meeting, track: .others,
            segments: [MeetingSegmentDraft(startMs: 0, endMs: 900, text: "said \(token) once")], onSpeakers: false)
        #expect(try await store.search(.meeting, query: token) == [meeting])
        try await store.withWrite { db in
            try db.execute(sql: "DELETE FROM transcript_segment WHERE meeting_id = ?", arguments: [meeting])
        }
        _ = try await store.walTruncateCounts()
        let shadow = try await store.withDatabase { db -> [Data] in
            let tables = try String.fetchAll(
                db, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name LIKE 'transcript_fts_%'")
            var blobs: [Data] = []
            for table in tables {
                for row in try Row.fetchAll(db, sql: "SELECT * FROM \"\(table)\"") {
                    for index in 0..<row.count {
                        let value: DatabaseValue = row[index]
                        switch value.storage {
                        case .blob(let data): blobs.append(data)
                        case .string(let text): blobs.append(Data(text.utf8))
                        default: break
                        }
                    }
                }
            }
            return blobs
        }
        #expect(!shadow.isEmpty)
        #expect(!contains(Data(token.utf8), in: shadow))
        #expect(!contains(Data(token.utf8), in: try await decryptedPages(store)))
    }

    /// A Debug library migrated by this change before it took the name `v6-meeting-capture` (as
    /// `v4-meeting-capture`, without `v4-library-views`) opens: the library and personalization tables are added,
    /// the meeting migration is not run again, and its former name is replaced.
    @Test func aLibraryWithTheFormerMeetingMigrationNameOpens() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v3")
        try await old.open()
        let sql = try String(
            contentsOf: repoRoot().appending(
                path: "Packages/HaloData/Sources/HaloData/Migrations/v6-meeting-capture.sql"),
            encoding: .utf8)
        try await old.withWrite { db in
            try db.execute(sql: sql)
            try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v4-meeting-capture')")
        }
        let meeting = try await old.insertMeeting(title: "Before the merge", createdAt: Date())
        await old.close()

        let store = fixture.store()
        try await store.open()
        #expect(try await store.migrationIdentifiers() == identifiers)
        let names = try await store.withDatabase { db in
            try String.fetchSet(db, sql: "SELECT identifier FROM grdb_migrations")
        }
        #expect(!names.contains("v4-meeting-capture"))
        #expect(try await store.meeting(id: meeting)?.title == "Before the merge")
        let tables = try await store.withDatabase { db in
            try String.fetchSet(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
        }
        #expect(tables.isSuperset(of: ["folder", "tag", "note_tag", "transcript_segment", "meeting_span"]))
        #expect(tables.isSuperset(of: personalizationTables))
        await store.close()
    }

    /// A Debug library migrated by this change as `v5-meeting-capture` (after `v4-library-views`, before
    /// add-personalization took v5) opens: the personalization tables are added, the meeting migration is not run
    /// again, and its former name is replaced.
    @Test func aLibraryWithTheV5MeetingMigrationNameOpens() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v4-library-views")
        try await old.open()
        let sql = try String(
            contentsOf: repoRoot().appending(
                path: "Packages/HaloData/Sources/HaloData/Migrations/v6-meeting-capture.sql"),
            encoding: .utf8)
        try await old.withWrite { db in
            try db.execute(sql: sql)
            try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v5-meeting-capture')")
        }
        let meeting = try await old.insertMeeting(title: "Before personalization", createdAt: Date())
        await old.close()

        let store = fixture.store()
        try await store.open()
        #expect(try await store.migrationIdentifiers() == identifiers)
        let names = try await store.withDatabase { db in
            try String.fetchSet(db, sql: "SELECT identifier FROM grdb_migrations")
        }
        #expect(!names.contains("v5-meeting-capture"))
        #expect(try await store.meeting(id: meeting)?.title == "Before personalization")
        let tables = try await store.withDatabase { db in
            try String.fetchSet(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
        }
        #expect(tables.isSuperset(of: personalizationTables))
        #expect(tables.isSuperset(of: ["transcript_segment", "meeting_span"]))
        await store.close()
    }

    /// The v1 train registers v6-ask before v6-meeting-capture. A library that applied the meeting migration before
    /// the earlier one was registered still gets it at the next migrate: GRDB runs every unapplied migration in
    /// registration order, whatever was applied after it.
    @Test func aMigrationRegisteredBeforeAnAppliedOneStillRuns() throws {
        let queue = try DatabaseQueue()
        var first = DatabaseMigrator()
        first.registerMigration("v5-personalization") { db in try db.execute(sql: "CREATE TABLE five (id INTEGER)") }
        first.registerMigration("v6-meeting-capture") { db in try db.execute(sql: "CREATE TABLE meet (id INTEGER)") }
        try first.migrate(queue)
        var later = DatabaseMigrator()
        later.registerMigration("v5-personalization") { db in try db.execute(sql: "CREATE TABLE five (id INTEGER)") }
        later.registerMigration("v6-ask") { db in try db.execute(sql: "CREATE TABLE ask (id INTEGER)") }
        later.registerMigration("v6-meeting-capture") { db in try db.execute(sql: "CREATE TABLE meet (id INTEGER)") }
        try later.migrate(queue)
        let applied = try queue.read { db in try later.appliedIdentifiers(db) }
        #expect(applied == ["v5-personalization", "v6-ask", "v6-meeting-capture"])
        let tables = try queue.read { db in
            try String.fetchSet(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
        }
        #expect(tables.isSuperset(of: ["five", "ask", "meet"]))
    }

    /// A library migrated by develop (through `v4-library-views`) gains the personalization and meeting tables.
    @Test func aLibraryViewsStoreGainsTheMeetingTables() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v4-library-views")
        try await old.open()
        #expect(try await old.migrationIdentifiers() == Array(identifiers.prefix(4)))
        await old.close()
        let store = fixture.store()
        try await store.open()
        #expect(try await store.migrationIdentifiers() == identifiers)
        let meeting = try await store.insertMeeting(title: "After", createdAt: Date())
        #expect(try await store.meeting(id: meeting)?.state == .done)
        await store.close()
    }

    @Test func dictationGroupingAndPrecisionMigrationsMatchTheirPins() throws {
        let files = [
            ("v10-dictation-field-groups", fieldGroupsDigest),
            ("v11-dictation-start-precision", dictationPrecisionDigest),
        ]
        for (name, pin) in files {
            let url = repoRoot().appending(path: "Packages/HaloData/Sources/HaloData/Migrations/\(name).sql")
            let hash = SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
            #expect(hash == pin)
        }
    }

    @Test func v10TiesKeepTheirOrderAlongsidePreciseNewStarts() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v10-dictation-field-groups")
        try await old.open()
        let second = floor(Date().timeIntervalSinceReferenceDate)
        let base = Date(timeIntervalSinceReferenceDate: second)
        var oldIDs: [String] = []
        for offset in [0.2, 0.8] {
            let id = try await old.insertDictation(
                rawText: "original", cleanedText: nil, bundleID: nil, createdAt: base.addingTimeInterval(offset))
            oldIDs.append(id)
        }
        let group = UUID()
        for id in oldIDs {
            try await old.setDictationOutcome(id: try #require(UUID(uuidString: id)), .inserted, fieldGroupID: group)
        }
        await old.close()

        let store = fixture.store()
        try await store.open()
        let exact = try await store.insertDictation(rawText: "exact", cleanedText: nil, bundleID: nil, createdAt: base)
        // The largest representable instant in this second must still use its original whole-second bucket.
        let lastInstant = Date(timeIntervalSinceReferenceDate: (second + 1).nextDown)
        let newest = try await store.insertDictation(
            rawText: "precise", cleanedText: nil, bundleID: nil, createdAt: lastInstant)
        let stamp = try await store.withDatabase { db in
            try String.fetchOne(db, sql: "SELECT created_at FROM dictation WHERE id = ?", arguments: [newest])
        }
        #expect(stamp == StoreTime.string(from: base))
        await store.close()
        try await store.open()
        #expect(try await store.migrationIdentifiers() == identifiers)
        let rows = try await store.dictationSummaries(before: nil, limit: 10)
        let expectedIDs = [newest] + (oldIDs + [exact]).sorted(by: >)
        #expect(rows.map(\.id) == expectedIDs)
        #expect(rows.map(\.createdAt) == [lastInstant, base, base, base])
        #expect(try await store.dictation(id: newest)?.createdAt == lastInstant)
        // The library's own list (Home and the List mode) shows the same order and instants.
        let library = try await store.libraryRows(.dictation)
        #expect(library.map(\.id) == rows.map(\.id) && library.map(\.createdAt) == rows.map(\.createdAt))
        #expect(rows.filter { oldIDs.contains($0.id) }.allSatisfy { $0.fieldGroupID == group })
        for (index, row) in rows.enumerated() {
            let next = try await store.dictationSummaries(before: row, limit: 1)
            #expect(next == Array(rows.dropFirst(index + 1).prefix(1)))
        }
    }

    /// Earlier development builds applied v10 and v11 before `v6-retry-previous` existed. Such a library gains v6
    /// through the dictionary trash migration on its next open and keeps its groups, its exact starts and its search.
    @Test func aLibraryGroupedBeforeV6GainsTheRetryColumns() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let key = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
        await fixture.keys.saveDatabaseKey(key)
        await fixture.keys.saveAudioKey(Data((0..<32).map { _ in UInt8.random(in: 0...255) }))
        try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: true)
        let folder = repoRoot().appending(path: "Packages/HaloData/Sources/HaloData/Migrations")
        var configuration = Configuration()
        configuration.prepareDatabase { db in try db.useRawKey(key) }
        let pool = try DatabasePool(path: fixture.databaseURL.path, configuration: configuration)
        var migrator = DatabaseMigrator()
        // Development builds applied v10 and v11 before v6, and before Ask, meetings and notes.
        let applied = [
            "v1", "v2", "v3", "v4-library-views", "v5-personalization",
            "v10-dictation-field-groups", "v11-dictation-start-precision",
        ]
        let gained = identifiers.filter { !applied.contains($0) }
        for name in applied {
            let sql = try String(contentsOf: folder.appending(path: "\(name).sql"), encoding: .utf8)
            migrator.registerMigration(name) { db in try db.execute(sql: sql) }
        }
        try migrator.migrate(pool)
        let group = UUID().uuidString.lowercased()
        let second = StoreTime.string(from: Date())
        try await pool.write { db in
            for (id, fraction) in [("a", 0.75), ("b", 0.25)] {
                try db.execute(
                    sql: """
                        INSERT INTO dictation (
                          id, created_at, created_at_fraction, expires_at, raw_text, outcome, field_group_id
                        ) VALUES (?, ?, ?, ?, 'grouped early', 'inserted', ?)
                        """,
                    arguments: [id, second, fraction, StoreTime.forever, group])
            }
        }
        try pool.close()

        let store = fixture.store()
        try await store.open()
        let receipts = try await store.withDatabase { db in
            try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations ORDER BY rowid")
        }
        #expect(receipts == applied + gained)
        #expect(try await store.migrationIdentifiers() == applied + gained)
        let rows = try await store.dictationSummaries(before: nil, limit: 10)
        #expect(rows.map(\.id) == ["a", "b"])
        #expect(rows.allSatisfy { $0.fieldGroupID?.uuidString.lowercased() == group })
        #expect(try await store.search(.dictation, query: "grouped").sorted() == ["a", "b"])
        #expect(try await store.dictation(id: "a")?.previousText == nil)
        await store.close()
    }

    @Test func v4TextMatchesThePin() throws {
        let url = repoRoot().appending(
            path: "Packages/HaloData/Sources/HaloData/Migrations/v4-library-views.sql")
        let data = try Data(contentsOf: url)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(hash == v4Digest)
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(text.hasPrefix("-- add-library-views: folders, tags\n"))
    }

    @Test func v5TextMatchesThePin() throws {
        let url = repoRoot().appending(
            path: "Packages/HaloData/Sources/HaloData/Migrations/v5-personalization.sql")
        let data = try Data(contentsOf: url)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(hash == v5Digest)
    }

    @Test func notesTextMatchesThePin() throws {
        let url = repoRoot().appending(path: "Packages/HaloData/Sources/HaloData/Migrations/v7-notes-editor.sql")
        let data = try Data(contentsOf: url)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(hash == notesDigest)
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(
            text.hasPrefix(
                "-- add-notes-editor: graph core, attachments, aliases, properties, daily notes, templates\n"))
    }

    /// notes-links "Migration": the new tables exist and are empty, and existing bodies are unchanged.
    @Test func notesAtTheLastVersionMigrateUnchanged() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v5-personalization")
        try await old.open()
        #expect(try await old.migrationIdentifiers() == Array(identifiers.prefix(5)))
        let bodies = ["# Plan\n\nSee [[Ideas]] and #work.\n", "Café ✓ second\n"]
        try await old.withWrite { db in
            for (index, body) in bodies.enumerated() {
                try db.execute(
                    sql: "INSERT INTO note (id, created_at, title, body) VALUES (?, ?, ?, ?)",
                    arguments: ["note-\(index)", "2026-11-0\(index + 1)T00:00:00Z", "Note \(index)", body])
            }
        }
        await old.close()
        let store = fixture.store()
        try await store.open()
        #expect(try await store.migrationIdentifiers() == identifiers)
        #expect(try await store.noteBody(id: "note-0") == bodies[0])
        #expect(try await store.noteBody(id: "note-1") == bodies[1])
        let counts = try await store.withDatabase { db -> [Int] in
            try [
                "note_alias", "note_property", "property_type", "graph_node", "edge", "edge_evidence", "attachment",
            ].map { try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \($0)") ?? -1 }
        }
        #expect(counts == [0, 0, 0, 0, 0, 0, 0])
        let columns = try await store.withDatabase { db -> [String?] in
            let row = try Row.fetchOne(
                db, sql: "SELECT daily_date, is_template, indexed_at FROM note WHERE id = 'note-1'")
            let template: Int? = row?["is_template"]
            return [row?["daily_date"], template.map(String.init), row?["indexed_at"]]
        }
        #expect(columns == [nil, "0", nil])
    }

    /// A library written by the editor branch before the renumbering applied the same SQL as `v5-notes-editor`, on
    /// top of library views and without personalization. Its receipt is honored only when the schema it left matches.
    @Test(arguments: [false, true])
    func formerNotesReceiptRequiresTheOriginalSchemaAndKeepsItsRows(damaged: Bool) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v4-library-views")
        try await old.open()
        let url = repoRoot().appending(path: "Packages/HaloData/Sources/HaloData/Migrations/v7-notes-editor.sql")
        let bytes = try Data(contentsOf: url)
        try await old.withWrite { db in
            try db.execute(sql: String(decoding: bytes, as: UTF8.self))
            try db.execute(
                sql: """
                    INSERT INTO grdb_migrations VALUES ('v5-notes-editor');
                    INSERT INTO note (id, created_at, title, body) VALUES ('n', '2026', 'Editor', 'peregrine');
                    INSERT INTO graph_node (key, kind, note_id, created_at) VALUES ('note:n', 'note', 'n', '2026');
                    INSERT INTO attachment VALUES ('a','n','Clip','clip','image/png',3,'sha',X'0102','a','first-party','2026');
                    INSERT INTO graph_node (key, kind, created_at) VALUES ('attachment:a', 'attachment', '2026');
                    INSERT INTO edge (id, src_key, dst_key, type, layer, recorded_at, status, author)
                    VALUES ('e', 'note:n', 'attachment:a', 'EMBEDS', 'A', '2026', 'accepted', 'owner');
                    """)
            if damaged {
                // Same index name and columns, different constraint: a receipt and a column check would both pass.
                try db.execute(
                    sql: """
                        DROP INDEX note_daily_date;
                        CREATE INDEX note_daily_date ON note (daily_date) WHERE daily_date IS NOT NULL;
                        """)
            }
        }
        await old.close()

        for _ in 0..<2 {
            let store = fixture.store()
            if damaged {
                await #expect(throws: StoreError.cipherMismatch) { try await store.open() }
            } else {
                try await store.open()
                #expect(try await store.migrationIdentifiers() == identifiers)
                #expect(try await store.search(.note, query: "peregrine") == ["n"])
                let (node, key) = try await store.withDatabase { db in
                    try (
                        String.fetchOne(db, sql: "SELECT key FROM graph_node WHERE note_id = 'n'"),
                        Data.fetchOne(db, sql: "SELECT file_key FROM attachment WHERE note_id = 'n'")
                    )
                }
                #expect(node == "note:n")
                #expect(key == Data([1, 2]))
                #expect(try await store.withDatabase { db in try db.tableExists("dictionary_entry") })
            }
            await store.close()
        }
    }

    /// notes-links "A later node kind": `graph_node.kind` is open text checked in Swift.
    @Test func graphNodeKindsAreOpen() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let note = try await store.createNote(title: "Ideas", at: Date())
        try await store.withWrite { db in
            let rows: [(String, String, String?)] = [
                ("note:\(note)", "note", note), ("ghost:ideas 2", "ghost", nil),
                ("attachment:a.png", "attachment", nil), ("entity:person:1", "entity", nil),
            ]
            for (key, kind, noteID) in rows {
                try db.execute(
                    sql: "INSERT INTO graph_node (key, kind, note_id, label, created_at) VALUES (?, ?, ?, NULL, ?)",
                    arguments: [key, kind, noteID, "2026-12-06T00:00:00Z"])
            }
        }
        let kinds = try await store.withDatabase { db in
            try String.fetchAll(db, sql: "SELECT kind FROM graph_node ORDER BY kind")
        }
        #expect(kinds == ["attachment", "entity", "ghost", "note"])
    }

    @Test func v8TextMatchesThePin() throws {
        let url = repoRoot().appending(
            path: "Packages/HaloData/Sources/HaloData/Migrations/v8-speech-timing.sql")
        let data = try Data(contentsOf: url)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(hash == v8Digest)
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(text.hasPrefix("-- speech timing\n"))
    }

    @Test func aV5DictationMigratesWithNullTiming() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v5-personalization")
        try await old.open()
        #expect(try await old.migrationIdentifiers() == Array(identifiers.prefix(5)))
        let id = try await insertLegacyDictation(into: old, rawText: "before timing")
        try await old.withWrite { db in
            try db.execute(
                sql: "UPDATE dictation SET engine = 'parakeetUltra', audio_ms = 4200 WHERE id = ?", arguments: [id])
        }
        await old.close()
        let store = fixture.store()
        try await store.open()
        let applied = try await store.migrationIdentifiers()
        #expect(applied == identifiers)
        #expect(applied.contains("v8-speech-timing"))
        let columns = timingColumns
        let (kept, timing) = try await store.withDatabase { db -> ([String?], [Int?]) in
            let row = try #require(
                try Row.fetchOne(
                    db,
                    sql: """
                        SELECT raw_text, engine, audio_ms, \(columns.joined(separator: ", "))
                        FROM dictation WHERE id = ?
                        """,
                    arguments: [id]))
            let audio: Int? = row["audio_ms"]
            let kept: [String?] = [row["raw_text"], row["engine"], audio.map(String.init)]
            return (kept, columns.map { row[$0] as Int? })
        }
        #expect(kept == ["before timing", "parakeetUltra", "4200"])
        #expect(timing == Array(repeating: nil, count: columns.count))
    }

    @Test func aRenamedTimingMigrationReopens() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let first = fixture.store()
        try await first.open()
        try await first.withWrite { db in
            try db.execute(
                sql: """
                    UPDATE grdb_migrations SET identifier = 'v6-old-speech-timing'
                    WHERE identifier = 'v8-speech-timing'
                    """)
        }
        await first.close()
        let second = fixture.store()
        try await second.open()
        let applied = try await second.migrationIdentifiers()
        #expect(applied.contains("v8-speech-timing"))
        #expect(applied.contains("v6-old-speech-timing"))
        let names = try await second.withDatabase { db in
            try db.columns(in: "dictation").map(\.name)
        }
        for column in timingColumns {
            #expect(names.filter { $0 == column }.count == 1)
        }
    }

    @Test func v6TextMatchesThePin() throws {
        let url = repoRoot().appending(
            path: "Packages/HaloData/Sources/HaloData/Migrations/v6-retry-previous.sql")
        let data = try Data(contentsOf: url)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(hash == v6Digest)
    }

    @Test func vaultTextMatchesThePin() throws {
        let url = repoRoot().appending(path: "Packages/HaloData/Sources/HaloData/Migrations/v13-notes-vault.sql")
        let data = try Data(contentsOf: url)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(hash == "e7e0f7b97892f09c8e6566e2ff98eefcb20b99acb5fac897c95ae955c6247156")
    }

    @Test func trashTextMatchesThePin() throws {
        let url = repoRoot().appending(path: "Packages/HaloData/Sources/HaloData/Migrations/v12-trash.sql")
        let data = try Data(contentsOf: url)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(hash == trashDigest)
    }

    /// A v5 or v11 library gains `trashed_at` (NULL for every dictation, so nothing is in Trash) and the purge trigger.
    @Test(arguments: ["v5-personalization", "v11-dictation-start-precision"])
    func aDictationGainsTrashOutOfTrash(target: String) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: target)
        try await old.open()
        let id = try await old.insertDictation(
            rawText: "before trash", cleanedText: nil, bundleID: nil, createdAt: Date())
        await old.close()
        let store = fixture.store()
        try await store.open()
        #expect(try await store.migrationIdentifiers() == identifiers)
        let (trashed, trigger) = try await store.withDatabase { db -> (String?, Int) in
            let trashed = try String.fetchOne(
                db, sql: "SELECT trashed_at FROM dictation WHERE id = ?", arguments: [id])
            let trigger = try Int.fetchOne(
                db, sql: "SELECT COUNT(*) FROM sqlite_master WHERE type = 'trigger' AND name = 'dictation_journal_ad'")
            return (trashed, trigger ?? 0)
        }
        #expect(trashed == nil)
        #expect(trigger == 1)
        #expect(try await store.trashRows().isEmpty)
        #expect(try await store.search(.dictation, query: "trash") == [id])
    }

    /// A library that applied the branch's former `v6-trash` keeps its schema and its trashed dictation, and its
    /// receipt is replaced by `v12-trash` without running the SQL again (add-trash-everywhere D14).
    @Test func aFormerV6TrashReceiptBecomesTheTrashMigration() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v5-personalization")
        try await old.open()
        let id = try await old.insertDictation(
            rawText: "trashed under v6", cleanedText: nil, bundleID: nil, createdAt: Date())
        let sql = try String(
            contentsOf: repoRoot().appending(path: "Packages/HaloData/Sources/HaloData/Migrations/v12-trash.sql"),
            encoding: .utf8)
        try await old.withWrite { db in
            try db.execute(sql: sql)
            try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v6-trash')")
            try db.execute(
                sql: "UPDATE dictation SET trashed_at = '2026-12-01T00:00:00.000Z' WHERE id = ?", arguments: [id])
        }
        await old.close()
        let store = fixture.store()
        try await store.open()
        #expect(try await store.migrationIdentifiers() == identifiers)
        let trashed = try await store.withDatabase { db in
            try String.fetchOne(db, sql: "SELECT trashed_at FROM dictation WHERE id = ?", arguments: [id])
        }
        #expect(trashed == "2026-12-01T00:00:00.000Z")
    }

    /// A `v6-trash` receipt without the schema it promises never lets the trash migration be skipped.
    @Test func aFormerV6TrashReceiptWithoutItsSchemaFailsToOpen() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v5-personalization")
        try await old.open()
        try await old.withWrite { db in
            try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v6-trash')")
        }
        await old.close()
        let store = fixture.store()
        await #expect(throws: StoreError.cipherMismatch) { try await store.open() }
    }

    /// A dictation retried before v6 kept only its raw words as the previous transcript: Restore still shows them, as
    /// it did, and swapping back brings back the retry's cleaned text (QA F2).
    @Test func aV5RetriedDictationStillRestoresItsWords() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v5-personalization")
        try await old.open()
        let id = try await old.insertDictation(
            rawText: "before the retry", cleanedText: "Before the retry.", bundleID: nil, createdAt: Date())
        try await old.withWrite { db in
            try db.execute(
                sql: """
                    UPDATE dictation SET previous_text = raw_text, previous_engine = engine,
                      raw_text = 'after the retry', cleaned_text = 'After the retry.', cleanup_model = 'rules'
                    WHERE id = ?
                    """,
                arguments: [id])
        }
        await old.close()
        let store = fixture.store()
        try await store.open()
        #expect(try await store.migrationIdentifiers() == identifiers)
        #expect(try await store.restorePreviousTranscript(id: id))
        let restored = try #require(try await store.dictation(id: id))
        #expect(restored.shownText == "before the retry")
        #expect(restored.cleanupModel == nil)
        #expect(try await store.restorePreviousTranscript(id: id))
        let again = try #require(try await store.dictation(id: id))
        #expect(again.shownText == "After the retry.")
        #expect(again.cleanupModel == "rules")
    }

    @Test func v6AskTextMatchesThePin() throws {
        let url = repoRoot().appending(path: "Packages/HaloData/Sources/HaloData/Migrations/v6-ask.sql")
        let data = try Data(contentsOf: url)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(hash == v6AskDigest)
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(text.contains("INSERT INTO ask_fts(ask_fts, rank) VALUES('secure-delete', 1);"))
    }

    /// Every library runs `v6-ask` right after `v6-retry-previous` (add-ask D3, the wave 1 order).
    @Test func ownerLibraryRunsAskAfterRetryPreviousInOrder() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        // The owner's develop library stops at v6-retry-previous; v6-meeting-capture comes after v6-ask.
        let old = LocalStore(
            root: fixture.root, keys: fixture.keys, migrationTarget: "v6-retry-previous", includesAsk: false)
        try await old.open()
        #expect(try await old.migrationIdentifiers() == Array(identifiers.prefix(6)))
        let now = Date()
        let dictation = try await old.insertDictation(
            rawText: "owner library marker", cleanedText: nil, bundleID: nil, createdAt: now)
        // The store's note API writes the v7-notes-editor columns, so a library before them gets its row in SQL.
        let note = "note-trashed"
        let stamp = StoreTime.string(from: now)
        try await old.withWrite { db in
            try db.execute(
                sql: "INSERT INTO note (id, created_at, title, body, trashed_at) VALUES (?, ?, ?, ?, ?)",
                arguments: [note, stamp, "Trashed", "Synthetic note", stamp])
        }
        await old.close()

        let store = LocalStore(root: fixture.root, keys: fixture.keys)
        try await store.open()
        let order = try await store.withDatabase { db in
            try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations ORDER BY rowid")
        }
        #expect(order == identifiers)
        let hasAskTables = try await store.withDatabase { db in
            try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM sqlite_master WHERE name GLOB 'ask_*')")
        }
        #expect(hasAskTables == true)
        #expect(try await store.dictationRawText(id: dictation) == "owner library marker")
        #expect(try await store.trashRows().map(\.id) == [note])
        await store.close()

        let reopened = LocalStore(root: fixture.root, keys: fixture.keys)
        try await reopened.open()
        #expect(try await reopened.migrationIdentifiers() == identifiers)
        try await reopened.emptyTrash()
        #expect(try await reopened.trashRows().isEmpty)
    }

    @Test func aV5StoreRunsV6AskOnceAndKeepsItsRows() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v5-personalization")
        try await old.open()
        #expect(try await old.migrationIdentifiers() == Array(identifiers.prefix(5)))
        let dictation = try await old.insertDictation(
            rawText: "before ask", cleanedText: "Before ask.", bundleID: nil, createdAt: Date())
        let note = "note-kept"
        try await old.withWrite { db in
            try db.execute(
                sql: "INSERT INTO note (id, created_at, title, body) VALUES (?, ?, ?, ?)",
                arguments: [note, StoreTime.string(from: Date()), "Kept", "note before ask"])
        }
        await old.close()
        let store = fixture.store()
        try await store.open()
        #expect(try await store.migrationIdentifiers() == identifiers)
        await store.close()
        let again = fixture.store()
        try await again.open()
        #expect(try await again.migrationIdentifiers() == identifiers)
        #expect(try await again.dictationRawText(id: dictation) == "before ask")
        #expect(try await again.noteBody(id: note) == "note before ask")
        let tables = askTables
        let counts = try await again.withDatabase { db in
            try tables.map { try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \($0)") ?? -1 }
        }
        #expect(counts == Array(repeating: 0, count: tables.count))
    }

    @Test func aStreamingFlushDoesNotTouchTheChatIndex() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let when = Date(timeIntervalSince1970: 1_796_000_000)
        let version = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: "what did I promise", sentAt: when,
            lookIn: AskScope(shipped: [.dictations]))
        let chat = try await store.createConversation(firstVersion: version, attachments: [], at: when)
        let reply = try await store.beginReply(versionID: version.id, at: when)
        let indexed = { () async throws -> String? in
            try await store.withDatabase { db in
                try String.fetchOne(db, sql: "SELECT halo_words FROM ask_fts")
            }
        }
        try await store.updateReplyText(id: reply, text: "zanzibarflush partial")
        #expect(try await indexed() == nil)
        #expect(try await store.search(.chat, query: "zanzibarflush").isEmpty)
        try await store.finishReply(
            id: reply, state: .done, text: "zanzibarflush final", modelID: nil, durationMs: 10, sources: [], at: when)
        #expect(try await indexed() == "zanzibarflush final")
        #expect(try await store.search(.chat, query: "zanzibarflush") == [chat])
    }

    @Test func aV4DictationMigratesToV5WithEmptyPersonalization() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v4-library-views")
        try await old.open()
        #expect(try await old.migrationIdentifiers() == Array(identifiers.prefix(4)))
        let id = try await old.insertDictation(
            rawText: "before personalization", cleanedText: "Before personalization.", bundleID: nil,
            createdAt: Date())
        await old.close()
        let store = fixture.store()
        try await store.open()
        #expect(try await store.migrationIdentifiers() == identifiers)
        let tables = personalizationTables
        let (corrected, counts) = try await store.withDatabase { db -> (String?, [Int]) in
            let corrected = try String.fetchOne(
                db, sql: "SELECT corrected_text FROM dictation WHERE id = ?", arguments: [id])
            let counts = try tables.map { try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \($0)") ?? -1 }
            return (corrected, counts)
        }
        #expect(corrected == nil)
        #expect(counts == Array(repeating: 0, count: tables.count))
        // The rebuilt index still finds text stored before the migration.
        #expect(try await store.search(.dictation, query: "personalization") == [id])
    }

    @Test func aPopulatedV5StoreMigratesToMeetingCaptureWithoutReplayingRows() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v5-personalization")
        try await old.open()
        #expect(try await old.migrationIdentifiers() == Array(identifiers.prefix(5)))
        let dictationID = try await old.insertDictation(
            rawText: "a rough transcript", cleanedText: "A cleaned transcript.", bundleID: "com.apple.Notes",
            createdAt: Date())
        try await old.setCorrectedText(id: dictationID, text: "The synthetic blueshift dictation.")
        // v5 has no trashed_at. The current dictionary API writes that column, so this fixture inserts the v5 rows.
        let stamp = StoreTime.string(from: Date())
        try await old.withWrite { db in
            try db.execute(
                sql: """
                    INSERT INTO dictionary_entry (id, term, folded, source, starred, created_at)
                    VALUES ('entry-halocline', 'Halocline', ?, 'manual', 1, ?)
                    """,
                arguments: [TermFold.key("Halocline"), stamp])
            try db.execute(
                sql: """
                    INSERT INTO dictionary_alias (id, entry_id, text, folded, source, last_seen_at)
                    VALUES ('alias-halocline', 'entry-halocline', 'halo cline', ?, 'manual', ?)
                    """,
                arguments: [TermFold.key("halo cline"), stamp])
            try db.execute(
                sql: """
                    INSERT INTO snippet (id, trigger_phrase, folded, expansion, created_at, updated_at)
                    VALUES ('snippet-signoff', 'fixture signoff', ?, 'Thanks from the migration fixture.', ?, ?)
                    """,
                arguments: [SnippetFold.key("fixture signoff"), stamp, stamp])
        }
        let meetingID = try await old.insertMeeting(title: "Planning session", createdAt: Date())
        let dictation = try #require(try await old.dictation(id: dictationID))
        // Exercise the original index directly because v5 predates the Trash filter in search.
        let indexed = try await old.withDatabase { db in
            try String.fetchAll(
                db,
                sql: """
                    SELECT dictation.id FROM dictation JOIN dictation_fts ON dictation.rowid = dictation_fts.rowid
                    WHERE dictation_fts MATCH 'blueshift'
                    """)
        }
        #expect(indexed == [dictationID])
        await old.close()

        let header = try Data(contentsOf: fixture.databaseURL).prefix(16)
        #expect(header.count == 16)
        #expect(header != Data("SQLite format 3\u{0}".utf8))

        let upgraded = fixture.store()
        try await upgraded.open()
        #expect(try await upgraded.migrationIdentifiers() == identifiers)
        let dictionary = try await upgraded.dictionaryEntries()
        let aliases = try await upgraded.aliases()
        let snippets = try await upgraded.snippets()
        #expect(dictionary.map(\.term) == ["Halocline"])
        #expect(aliases.map(\.text) == ["halo cline"])
        #expect(snippets.map(\.trigger) == ["fixture signoff"])
        #expect(try await upgraded.search(.meeting, query: "planning") == [meetingID])
        let meeting = try #require(try await upgraded.meeting(id: meetingID))
        #expect(meeting.title == "Planning session")
        #expect(meeting.state == .done)
        try await upgraded.insertLiveSegments(
            meetingID: meetingID, track: .others,
            segments: [MeetingSegmentDraft(startMs: 0, endMs: 900, text: "Discuss the periscope.")], onSpeakers: false)
        #expect(try await upgraded.search(.meeting, query: "periscope") == [meetingID])
        let segments = try await upgraded.meetingSegments(id: meetingID)
        try #require(segments.count == 1)
        await upgraded.close()

        let reopened = fixture.store()
        try await reopened.open()
        #expect(try await reopened.migrationIdentifiers() == identifiers)
        #expect(try await reopened.dictation(id: dictationID) == dictation)
        #expect(try await reopened.search(.dictation, query: "blueshift") == [dictationID])
        #expect(try await reopened.dictionaryEntries() == dictionary)
        #expect(try await reopened.aliases() == aliases)
        #expect(try await reopened.snippets() == snippets)
        #expect(try await reopened.meeting(id: meetingID) == meeting)
        #expect(try await reopened.search(.meeting, query: "planning") == [meetingID])
        #expect(try await reopened.search(.meeting, query: "periscope") == [meetingID])
        #expect(try await reopened.meetingSegments(id: meetingID) == segments)
        let counts = try await reopened.withDatabase { db in
            try [
                Int.fetchOne(db, sql: "SELECT COUNT(*) FROM dictation"),
                Int.fetchOne(db, sql: "SELECT COUNT(*) FROM meeting"),
                Int.fetchOne(db, sql: "SELECT COUNT(*) FROM transcript_segment"),
            ]
        }
        #expect(counts == [1, 1, 1])
        await reopened.close()
    }

    @Test func anEmptyKeyFailsItsCheck() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await #expect(throws: DatabaseError.self) {
            try await store.withWrite { db in
                try db.execute(
                    sql: """
                        INSERT INTO dictionary_entry (id, term, folded, source, created_at)
                        VALUES ('a', 'Szaphir', '', 'manual', '2026-12-06T00:00:00.000Z')
                        """)
            }
        }
        await #expect(throws: DatabaseError.self) {
            try await store.withWrite { db in
                try db.execute(
                    sql: """
                        INSERT INTO snippet (id, trigger_phrase, folded, expansion, created_at, updated_at)
                        VALUES ('b', '!!', '', 'text', '2026-12-06T00:00:00.000Z', '2026-12-06T00:00:00.000Z')
                        """)
            }
        }
    }

    @Test func aV2DictationMigratesToV3AsDone() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v2")
        try await old.open()
        #expect(try await old.migrationIdentifiers() == ["v1", "v2"])
        let id = try await old.insertDictation(
            rawText: "before history", cleanedText: nil, bundleID: "com.apple.Notes", createdAt: Date())
        await old.close()
        let store = fixture.store()
        try await store.open()
        #expect(try await store.migrationIdentifiers() == identifiers)
        let fetched = try await store.withDatabase { db -> [String?] in
            guard
                let row = try Row.fetchOne(
                    db,
                    sql: "SELECT state, ai_edit_undone, recovered, previous_text FROM dictation WHERE id = ?",
                    arguments: [id])
            else { return [] }
            let undone: Int = row["ai_edit_undone"]
            let recovered: Int = row["recovered"]
            return [row["state"], String(undone), String(recovered), row["previous_text"]]
        }
        #expect(fetched == ["done", "0", "0", nil])
        let record = try #require(try await store.dictation(id: id))
        #expect(record.rawText == "before history")
        #expect(record.cleanedText == "before history")
        #expect(record.state == .done)
    }

    @Test func openingTwiceDoesNotDuplicateRows() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let first = fixture.store()
        try await first.open()
        #expect(try await first.migrationIdentifiers() == identifiers)
        let id = try await first.insertDictation(
            rawText: "once", cleanedText: nil, bundleID: nil, createdAt: Date())
        await first.close()
        let second = fixture.store()
        try await second.open()
        #expect(try await second.migrationIdentifiers() == identifiers)
        let appliedOrder = try await second.withDatabase { db in
            try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations ORDER BY rowid")
        }
        #expect(appliedOrder == identifiers)
        #expect(try await second.dictationRawText(id: id) == "once")
        let count = try await second.withDatabase { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM dictation")
        }
        #expect(count == 1)
    }

    @Test func aV2StoreWithNotesGainsNoFolderAndNoTag() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let bodies = ["First line\n\nSecond paragraph", "", "# Heading\n- item #notatag"]
        try await writeV2Store(fixture, bodies: bodies)

        let store = fixture.store()
        try await store.open()
        #expect(try await store.migrationIdentifiers() == identifiers)
        for (index, body) in bodies.enumerated() {
            #expect(try await store.noteBody(id: "note-\(index)") == body)
        }
        let counts = try await store.withDatabase { db in
            [
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM folder") ?? -1,
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tag") ?? -1,
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM note_tag") ?? -1,
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM note WHERE folder_id IS NOT NULL") ?? -1,
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM note") ?? -1,
            ]
        }
        #expect(counts == [0, 0, 0, 0, bodies.count])
        await store.close()
    }

    /// Seed an older schema without referencing columns added by later migrations.
    private func insertLegacyDictation(
        into store: LocalStore, rawText: String, cleanedText: String? = nil, bundleID: String? = nil
    ) async throws -> String {
        let id = LocalStore.newID()
        let createdAt = Date()
        try await store.withWrite { db in
            try db.execute(
                sql: """
                    INSERT INTO dictation (id, created_at, expires_at, bundle_id, raw_text, cleaned_text)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    id, StoreTime.string(from: createdAt), StoreTime.expires(after: createdAt), bundleID, rawText,
                    cleanedText,
                ])
        }
        return id
    }

    /// Builds the database the way a v2 build left it: v1, notes, then v2 with its baseline versions.
    private func writeV2Store(_ fixture: StoreFixture, bodies: [String]) async throws {
        let key = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
        await fixture.keys.saveDatabaseKey(key)
        await fixture.keys.saveAudioKey(Data((0..<32).map { _ in UInt8.random(in: 0...255) }))
        try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: true)
        let folder = repoRoot().appending(path: "Packages/HaloData/Sources/HaloData/Migrations")
        let v1 = try String(contentsOf: folder.appending(path: "v1.sql"), encoding: .utf8)
        let v2 = try String(contentsOf: folder.appending(path: "v2.sql"), encoding: .utf8)
        var configuration = Configuration()
        configuration.prepareDatabase { db in
            try db.useRawKey(key)
        }
        let pool = try DatabasePool(path: fixture.databaseURL.path, configuration: configuration)
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in try db.execute(sql: v1) }
        migrator.registerMigration("v2") { db in
            try db.execute(sql: v2)
            try SectionManifest.backfill(db)
        }
        try migrator.migrate(pool, upTo: "v1")
        try await pool.write { db in
            for (index, body) in bodies.enumerated() {
                try db.execute(
                    sql: "INSERT INTO note (id, created_at, title, body) VALUES (?, ?, ?, ?)",
                    arguments: ["note-\(index)", StoreTime.string(from: Date()), "Note \(index)", body])
            }
        }
        try migrator.migrate(pool, upTo: "v2")
        let versions = try await pool.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM note WHERE current_version_id IS NOT NULL")
        }
        #expect(versions == bodies.count)
        try pool.close()
    }
}
