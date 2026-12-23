import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// Pairs of people named together, and the days a person appears on (add-knowledge-graph 3.3). Both are projections of
/// the mentions: rebuilding them adds nothing twice and never costs the owner a pinned position.
@Suite struct GraphCooccurrenceTests {
    private struct Pair: Hashable {
        let episode: String
        let names: Set<String>
    }

    private struct Setup {
        let c: GraphCalendarFixture
        let jon: GraphOwnerIdentity
        let cameron: GraphOwnerIdentity
        let oak: GraphOwnerIdentity
        var store: LocalStore { c.store }

        init() async throws {
            c = try await GraphCalendarFixture()
            jon = try await c.person("Jon Reed")
            cameron = try await c.person("Cameron Park")
            oak = try await c.store.createGraphIdentity(kind: .company, displayName: "Oak", at: c.f.start).identity
        }

        func note(_ body: String) async throws -> String {
            let id = try await store.createNote(title: "Note \(UUID())", body: body, at: c.f.start)
            try await settle()
            return id
        }

        func settle() async throws {
            try await c.f.index()
            for _ in 0..<200 {
                if try await store.advanceGraphActivityWork(mayProceed: { true }) == .idle { return }
            }
            Issue.record("the activity pass did not settle")
        }

        /// Pairs of the current revision of each episode, checked to point at the mentions they name.
        func pairs() async throws -> [Pair] {
            try await store.read { db in
                try Row.fetchAll(
                    db,
                    sql: """
                        SELECT c.kind||':'||c.episode AS episode,a.display_name AS lhs,b.display_name AS rhs
                        FROM cooccur_event c JOIN entity a ON a.id=c.lhs JOIN entity b ON b.id=c.rhs
                        JOIN mention l ON l.id=c.lhs_mention AND l.entity_id=c.lhs AND l.member_id=c.lhs_member
                        JOIN mention r ON r.id=c.rhs_mention AND r.entity_id=c.rhs AND r.member_id=c.rhs_member
                        LEFT JOIN note n ON c.kind='note' AND n.id=c.episode
                        LEFT JOIN meeting m ON c.kind='meeting' AND m.id=c.episode
                        WHERE c.revision=coalesce(n.current_version_id,CAST(m.retrieval_revision AS TEXT))
                        """
                ).map { Pair(episode: $0["episode"], names: [$0["lhs"], $0["rhs"]]) }
            }
        }

        func pairRows() async throws -> [String] {
            try await store.read { db in
                try String.fetchAll(
                    db,
                    sql: """
                        SELECT kind||episode||revision||lhs||rhs||lhs_mention||rhs_mention FROM cooccur_event ORDER BY 1
                        """)
            }
        }

        /// "source kind day" to count, for one node.
        func days(_ node: String) async throws -> [String: Int] {
            try await store.read { db in
                Dictionary(
                    uniqueKeysWithValues: try Row.fetchAll(
                        db, sql: "SELECT source_kind,day,evidence_count FROM activity_day WHERE node_key=?",
                        arguments: [node]
                    ).map { ("\($0["source_kind"] as String) \($0["day"] as String)", $0["evidence_count"]) })
            }
        }
    }

    private let day = "2027-01-15"

    @Test func peopleNamedInOneNoteArePairedOnce() async throws {
        let s = try await Setup()
        defer { s.c.f.files.remove() }
        let all = try await s.note("Jon Reed met Cameron Park at Oak. Jon Reed left, Cameron Park stayed.")
        _ = try await s.note("Jon Reed alone. Jon Reed again.")
        // Apart in two notes is not together.
        _ = try await s.note("Cameron Park alone.")
        let episode = "note:\(all)"
        let expected: Set<Pair> = [
            .init(episode: episode, names: ["Jon Reed", "Cameron Park"]),
            .init(episode: episode, names: ["Jon Reed", "Oak"]),
            .init(episode: episode, names: ["Cameron Park", "Oak"]),
        ]
        let pairs = try await s.pairs()
        #expect(pairs.count == 3 && Set(pairs) == expected)
        // Reading the library again, as adding a person does, changes no row.
        let rows = try await s.pairRows()
        _ = try await s.c.person("Jon Hale")
        try await s.settle()
        #expect(try await s.pairRows() == rows)
        #expect(try await s.c.sound())
    }

    /// The pass can stop after a publication and before its checkpoint, and then publishes the same page again.
    @Test func aReplayedPageAddsNoPair() async throws {
        let s = try await Setup()
        defer { s.c.f.files.remove() }
        let id = try await s.store.createNote(
            title: "Note \(UUID())", body: "Jon Reed met Cameron Park.", at: s.c.f.start)
        for _ in 0..<3 {
            let snapshot = try #require(try await s.store.snapshotGraphNoteMentions(id: id))
            try await s.store.publishGraphNoteMentions(
                snapshot, matches: GraphWordIndexer().matches(in: snapshot, mayProceed: { true }))
        }
        #expect(try await s.pairs().count == 1)
        // A refused publication leaves neither the mention nor the pair.
        let other = try await s.store.createNote(
            title: "Note \(UUID())", body: "Jon Reed met Cameron Park.", at: s.c.f.start)
        let snapshot = try #require(try await s.store.snapshotGraphNoteMentions(id: other))
        let calls = Counter()
        await #expect(throws: CancellationError.self) {
            try await s.store.publishGraphNoteMentions(
                snapshot, matches: GraphWordIndexer().matches(in: snapshot, mayProceed: { true })
            ) { calls.next() < 7 }
        }
        #expect(try await s.pairs().count == 1)
    }

    @Test func aMeetingPairsAcrossItsLinesAndFollowsItsTranscript() async throws {
        let s = try await Setup()
        defer { s.c.f.files.remove() }
        let meeting = try await startMeeting(s.store, at: s.c.f.start, title: "Planning")
        try await s.store.setMeetingState(id: meeting, .processing)
        try await s.store.replaceSegments(
            meetingID: meeting, track: .others,
            with: [
                .init(startMs: 0, endMs: 900, text: "Jon Reed is here."),
                .init(startMs: 1_000, endMs: 1_900, text: "So is Cameron Park."),
                .init(startMs: 2_000, endMs: 2_900, text: "Nobody else."),
            ], engine: "fixture", ms: 5)
        try await s.store.markFinalDone(id: meeting)
        try await s.settle()
        let expected = [Pair(episode: "meeting:\(meeting)", names: ["Jon Reed", "Cameron Park"])]
        #expect(try await s.pairs() == expected)
        // The other track moves the revision and keeps these lines, whose rows move with it.
        try await s.store.replaceSegments(
            meetingID: meeting, track: .me, with: [.init(startMs: 0, endMs: 100, text: "Oak called.")],
            engine: "fixture", ms: 1)
        try await s.settle()
        #expect(try await s.pairs().count == 3)
        #expect(try await s.pairRows().count == 3)
        #expect(try await s.c.sound())
        // A line that is redacted takes its pairs along.
        let line = try #require(
            try await s.store.meetingSegments(id: meeting).first { $0.text.contains("Cameron Park") })
        try await s.store.redactMeetingSegment(meetingID: meeting, segmentID: line.id)
        #expect(try await s.pairRows().allSatisfy { !$0.contains(s.cameron.id.dropFirst("entity:".count)) })
        try await s.settle()
        #expect(try await s.pairs() == [.init(episode: "meeting:\(meeting)", names: ["Jon Reed", "Oak"])])
        try await s.store.deleteMeetingNow(id: meeting)
        #expect(try await s.pairRows().isEmpty)
        #expect(try await s.days(s.jon.id).isEmpty)
        #expect(try await s.c.sound())
    }

    /// A long meeting is paired once, when its last block has been read, and not again for each block.
    @Test func aMeetingIsPairedOnceAtItsEnd() async throws {
        let s = try await Setup()
        defer { s.c.f.files.remove() }
        let meeting = try await startMeeting(s.store, at: s.c.f.start, title: "Planning")
        try await s.store.setMeetingState(id: meeting, .processing)
        try await s.store.replaceSegments(
            meetingID: meeting, track: .others,
            with: (0..<6).map {
                .init(startMs: $0 * 1_000, endMs: $0 * 1_000 + 900, text: "Jon Reed asked Cameron Park.")
            }, engine: "fixture", ms: 5)
        try await s.store.markFinalDone(id: meeting)
        func count(_ sql: String) async throws -> Int {
            try await s.store.read { db in try Int.fetchOne(db, sql: sql) ?? -1 }
        }
        while try await count("SELECT count(*) FROM graph_work WHERE kind='meeting'") > 0 {
            #expect(try await count("SELECT count(*) FROM cooccur_event") == 0)
            _ = try await s.store.advanceGraphMeetingWork(indexer: GraphWordIndexer(), mayProceed: { true })
        }
        #expect(try await count("SELECT count(*) FROM mention") == 12)
        #expect(try await s.pairs() == [.init(episode: "meeting:\(meeting)", names: ["Jon Reed", "Cameron Park"])])
    }

    /// A name that stopped meaning someone pairs nobody, and a merge does not pair a person with themselves.
    @Test func pairsFollowTheOwnersNames() async throws {
        let s = try await Setup()
        defer { s.c.f.files.remove() }
        let alias = try await s.store.confirmGraphAlias("Coach", for: s.cameron, at: s.c.f.start)
        let id = try await s.note("Jon Reed met Coach.")
        let both = [Pair(episode: "note:\(id)", names: ["Jon Reed", "Cameron Park"])]
        #expect(try await s.pairs() == both)
        let back = try await s.store.undoChangeSet(id: alias.revision, at: s.c.f.start)
        try await s.settle()
        #expect(try await s.pairs().isEmpty)
        _ = try await s.store.undoChangeSet(id: #require(back.recordedChangeSetID), at: s.c.f.start)
        try await s.settle()
        #expect(try await s.pairs() == both)
        _ = try await s.store.mergeGraphIdentity(s.jon, into: s.cameron, at: s.c.f.start)
        try await s.settle()
        #expect(try await s.pairs().isEmpty)
        // A shared name is a question, not a person.
        _ = try await s.c.person("Jon Hale")
        _ = try await s.c.person("Jon Hale")
        _ = try await s.note("Jon Hale met Cameron Park.")
        #expect(try await s.pairs().isEmpty)
    }

    /// 25 people in one note: the 20 named most often are paired, and a tie goes to the lower identifier.
    @Test func aCrowdIsCutTheSameWayEachTime() async throws {
        let s = try await Setup()
        defer { s.c.f.files.remove() }
        var people: [String] = []
        for index in 0..<25 {
            let letters = "abcdefghijklmnopqrstuvwxyz".map(String.init)
            people.append(try await s.c.person("Jon Guest\(letters[index])").id)
        }
        // Jon Guestu to Jon Guesty are named twice, so none of them may be cut.
        let words = (0..<25).map { "Jon Guest\("abcdefghijklmnopqrstuvwxyz".map(String.init)[$0])" }
        let body = (words + words.suffix(5)).joined(separator: ", ")
        let id = try await s.note(body)
        let paired = try await s.store.read { db in
            try String.fetchAll(
                db,
                sql:
                    "SELECT lhs FROM cooccur_event WHERE episode=?1 UNION SELECT rhs FROM cooccur_event WHERE episode=?1",
                arguments: [id])
        }
        let expected = Set(people.suffix(5) + people.dropLast(5).sorted().prefix(15))
        #expect(Set(paired.map { "entity:\($0)" }) == expected)
        #expect(try await s.pairRows().count == 190)
        // The cut can be told from what is kept: more people are named here than an episode pairs.
        let named = try await s.store.read { db in
            try Int.fetchOne(
                db,
                sql: """
                    SELECT count(DISTINCT t.entity_id) FROM mention t JOIN graph_membership m ON m.id=t.member_id
                    WHERE m.kind='note' AND m.source_id=?
                    """, arguments: [id])
        }
        #expect(named == 25)
    }

    @Test func daysCountDistinctSources() async throws {
        let s = try await Setup()
        defer { s.c.f.files.remove() }
        let first = try await s.note("Jon Reed met Jon Reed.")
        #expect(try await s.days(s.jon.id) == ["note \(day)": 1])
        // A second version of the same note on the same day is the same note.
        try await s.store.commitNote(
            id: first, title: "Edited \(UUID())", body: "Jon Reed left.", author: .owner, at: s.c.f.start + 60)
        try await s.settle()
        #expect(try await s.days(s.jon.id) == ["note \(day)": 1])
        let second = try await s.note("Jon Reed called.")
        _ = try await s.c.f.meeting("Jon Reed spoke.")
        try await s.c.refresh([
            s.c.event("standup", at: 10, original: 10, "Jon Reed"),
            s.c.event("standup", at: 11, original: 11, "Jon Reed"),
        ])
        try await s.settle()
        let invited = String(StoreTime.string(from: s.c.hour(10)).prefix(10))
        let all = ["note \(day)": 2, "meeting \(day)": 1, "calendar \(invited)": 2]
        #expect(try await s.days(s.jon.id) == all)
        let event = try #require(try await s.c.rows(s.jon.id).first?.target.id)
        #expect(try await s.days(event) == ["calendar \(invited)": 2])

        // Erasing a source takes it off the day in the same transaction, before any background pass.
        try await s.store.deleteNoteNow(id: second)
        #expect(try await s.days(s.jon.id)["note \(day)"] == 1)
        try await s.store.deleteNoteNow(id: first)
        #expect(try await s.days(s.jon.id) == ["meeting \(day)": 1, "calendar \(invited)": 2])
        _ = try await s.store.revokeCalendarGraphAccess(revision: s.c.grant.revision)
        #expect(try await s.days(s.jon.id) == ["meeting \(day)": 1])
        #expect(try await s.c.sound())
    }

    /// A pinned position is the owner's, and deleting an `activity_day` row deletes it with its history. So a rebuild
    /// may only change counts (the v32 layout triggers).
    @Test func countingAgainNeverMovesAPinnedPerson() async throws {
        let s = try await Setup()
        defer { s.c.f.files.remove() }
        let first = try await s.note("Jon Reed met Cameron Park.")
        let events = [
            s.c.event("standup", at: 10, original: 10, "Jon Reed"),
            s.c.event("standup", at: 34, original: 34, "Jon Reed"),
        ]
        try await s.c.refresh(events)
        try await s.settle()
        let set = try await s.c.pin(s.jon.id)
        func intact(_ step: String) async throws {
            #expect(try await s.c.pinned(s.jon.id), "\(step)")
            let state = try await s.store.read { db in
                try String.fetchOne(
                    db,
                    sql: """
                        SELECT c.undo_state||(SELECT count(*) FROM change_field f WHERE f.change_set_id=c.id)
                        FROM change_set c WHERE c.id=?
                        """, arguments: [set])
            }
            #expect(state == "available1", "\(step)")
        }
        // More evidence, on days that exist and on new ones.
        _ = try await s.note("Jon Reed again.")
        #expect(try await s.days(s.jon.id)["note \(day)"] == 2)
        try await intact("another note")
        // The same mentions published again, and every count rebuilt from nothing.
        _ = try await s.c.person("Jon Hale")
        try await s.settle()
        try await s.store.withWrite { db in try GraphActivity.mark(db, [s.jon.id, s.cameron.id]) }
        try await s.settle()
        try await intact("rebuild")
        // An occurrence that moves to another day empties its old one.
        try await s.c.refresh([events[0], s.c.event("standup", at: 90, original: 34, "Jon Reed")])
        try await s.settle()
        #expect(try await s.days(s.jon.id).keys.filter { $0.hasPrefix("calendar") }.count == 2)
        try await intact("moved occurrence")
        // One that left the calendar takes its own day only.
        try await s.c.refresh([events[0]])
        try await s.settle()
        #expect(try await s.days(s.jon.id).keys.filter { $0.hasPrefix("calendar") }.count == 1)
        try await intact("occurrence gone")
        // An edit that adds a version keeps the old one's evidence.
        try await s.store.commitNote(
            id: first, title: "Edited \(UUID())", body: "Nobody.", author: .owner, at: s.c.f.start + 90_000)
        try await s.settle()
        try await intact("edited note")
        let undone = try await s.store.undoChangeSet(id: set, at: s.c.f.start)
        #expect(undone.state == .undone && undone.keptFields.isEmpty)
        #expect(try await !s.c.pinned(s.jon.id))
    }

    /// A count read before an erasure must not come back after it.
    @Test func aCountInFlightDoesNotOutliveItsSource() async throws {
        let s = try await Setup()
        defer { s.c.f.files.remove() }
        let id = try await s.store.createNote(title: "Note \(UUID())", body: "Jon Reed left.", at: s.c.f.start)
        let other = try await s.store.createNote(title: "Note \(UUID())", body: "Jon Reed stayed.", at: s.c.f.start)
        try await s.c.f.index()
        let store = s.store
        try await store.withWrite { db in try db.execute(sql: "DELETE FROM graph_activity_dirty") }
        try await store.withWrite { db in try GraphActivity.mark(db, [s.jon.id]) }
        let read = try #require(try await store.read { db in try GraphActivity.Days.next(db) })
        #expect(read.rows.map(\.count) == [2])
        try await store.deleteNoteNow(id: id)
        #expect(try await store.withWrite { db in try read.write(db) } == false)
        #expect(try await s.days(s.jon.id).isEmpty)
        try await s.settle()
        #expect(try await s.days(s.jon.id) == ["note \(day)": 1])
        try await store.deleteNoteNow(id: other)
        try await s.settle()
        #expect(try await s.days(s.jon.id).isEmpty)
    }

    /// Any order of edits, new names, trash and erasure ends with exactly the pairs and days of what is left.
    @Test func randomEditsEndLikeAFreshLibrary() async throws {
        var random = SeededGenerator(seed: 3_303)
        let s = try await Setup()
        defer { s.c.f.files.remove() }
        let words = ["Jon Reed", "Cameron Park", "Oak", "nobody", "Jon Hale"]
        var bodies: [String: String] = [:]
        var known: Set<String> = ["Jon Reed", "Cameron Park", "Oak"]
        for round in 0..<24 {
            let text = (0..<Int.random(in: 1...4, using: &random)).map { _ in words.randomElement(using: &random)! }
                .joined(separator: " and ")
            switch Int.random(in: 0...3, using: &random) {
            case 0 where !bodies.isEmpty:
                let id = bodies.keys.sorted().randomElement(using: &random)!
                try await s.store.commitNote(
                    id: id, title: "Edited \(UUID())", body: "\(text).", author: .owner,
                    at: s.c.f.start + Double(round) * 60)
                bodies[id] = text
            case 1 where !bodies.isEmpty:
                let id = bodies.keys.sorted().randomElement(using: &random)!
                try await s.store.deleteNoteNow(id: id)
                bodies[id] = nil
            case 2 where !known.contains("Jon Hale") && round > 8:
                _ = try await s.c.person("Jon Hale")
                known.insert("Jon Hale")
            default:
                let id = try await s.store.createNote(
                    title: "Note \(UUID())", body: "\(text).", at: s.c.f.start + Double(round) * 60)
                bodies[id] = text
            }
            guard Bool.random(using: &random) else { continue }
            try await s.settle()
            var expected: Set<Pair> = []
            for (id, text) in bodies {
                let named = known.filter { text.contains($0) }.sorted()
                for (index, left) in named.enumerated() {
                    for right in named.dropFirst(index + 1) {
                        expected.insert(.init(episode: "note:\(id)", names: [left, right]))
                    }
                }
            }
            let pairs = try await s.pairs()
            #expect(Set(pairs) == expected && pairs.count == expected.count, "round \(round)")
            // Evidence of an older version still counts its note, so a day holds every note that ever named them.
            let counts = try await s.store.read { db in
                try Int.fetchOne(
                    db,
                    sql: """
                        SELECT count(*) FROM activity_day a WHERE evidence_count<>(
                          SELECT count(DISTINCT m.source_id) FROM mention t JOIN graph_membership m ON m.id=t.member_id
                          JOIN entity n ON n.id=t.entity_id WHERE n.node_key=a.node_key AND substr(m.observed_at,1,10)=a.day)
                        """)
            }
            #expect(counts == 0, "round \(round)")
            #expect(try await s.c.sound())
        }
    }
}
