import Foundation
import GRDB
import HaloCore
import Synchronization
import Testing

@testable import HaloData

/// Finds every given word in the text, as the app's matcher does, and reports chosen words as detected names.
struct GraphWordIndexer: GraphNoteMentionIndexing, GraphMeetingMentionIndexing {
    var detects: [(name: String, kind: GraphOwnerIdentity.Kind)] = []

    func matches(in snapshot: GraphNoteMentionSnapshot, mayProceed: @Sendable () -> Bool) throws
        -> [GraphNoteMentionMatch]
    { matches(snapshot.names, in: snapshot.body) }

    func matches(in snapshot: GraphMeetingMentionSnapshot, mayProceed: @Sendable () -> Bool) throws
        -> [GraphNoteMentionMatch]
    { matches(snapshot.names, in: snapshot.text) }

    func detectedNames(in snapshot: GraphNoteMentionSnapshot, mayProceed: @Sendable () -> Bool) throws
        -> [GraphDetectedName]
    { detected(in: snapshot.body) }

    func detectedNames(in snapshot: GraphMeetingMentionSnapshot, mayProceed: @Sendable () -> Bool) throws
        -> [GraphDetectedName]
    { detected(in: snapshot.text) }

    private func matches(_ names: [GraphMentionName], in text: String) -> [GraphNoteMentionMatch] {
        var result: [GraphNoteMentionMatch] = []
        for name in names {
            for range in ranges(of: name.spelling, in: text, matchesCase: name.matchesCase)
            where !result.contains(where: { $0.range.overlaps(range) }) {
                result.append(.init(personID: name.ownerID, range: range))
            }
        }
        return result.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    private func detected(in text: String) -> [GraphDetectedName] {
        detects.flatMap { item in
            ranges(of: item.name, in: text, matchesCase: true).map { GraphDetectedName(kind: item.kind, range: $0) }
        }
    }

    private func ranges(of word: String, in text: String, matchesCase: Bool) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var start = text.startIndex
        while let found = text.range(
            of: word, options: matchesCase ? [] : [.caseInsensitive], range: start..<text.endIndex)
        {
            let range = NSRange(found, in: text)
            result.append(range.location..<NSMaxRange(range))
            start = found.upperBound
        }
        return result
    }
}

/// Holds one reading step until it is released. The limit only ends a run that could never be released, because the
/// step keeps the store from whoever would release it.
private final class SlowIndexer: GraphNoteMentionIndexing, GraphMeetingMentionIndexing {
    enum Step { case matches, names }
    let step: Step
    let started = Mutex(false)
    let release = Mutex(false)
    let finished = Mutex(false)

    init(step: Step) { self.step = step }

    func matches(in snapshot: GraphNoteMentionSnapshot, mayProceed: @Sendable () -> Bool) throws
        -> [GraphNoteMentionMatch]
    { hold(.matches) }
    func matches(in snapshot: GraphMeetingMentionSnapshot, mayProceed: @Sendable () -> Bool) throws
        -> [GraphNoteMentionMatch]
    { hold(.matches) }
    func detectedNames(in snapshot: GraphNoteMentionSnapshot, mayProceed: @Sendable () -> Bool) throws
        -> [GraphDetectedName]
    { hold(.names) }
    func detectedNames(in snapshot: GraphMeetingMentionSnapshot, mayProceed: @Sendable () -> Bool) throws
        -> [GraphDetectedName]
    { hold(.names) }

    private func hold<T>(_ current: Step) -> [T] {
        guard current == step else { return [] }
        started.withLock { $0 = true }
        let end = ContinuousClock.now + waitLimit(.seconds(30))
        while !release.withLock({ $0 }), ContinuousClock.now < end { usleep(1_000) }
        finished.withLock { $0 = true }
        return []
    }
}

struct GraphNameFixture {
    let files = StoreFixture()
    let store: LocalStore
    let scope = GraphEvidenceScope(notes: .all, meetings: .all, relationScopes: ["owner"], ownerIdentities: true)
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    init() async throws {
        store = files.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
    }

    func meeting(_ text: String, title: String = "Planning") async throws -> String {
        let id = try await startMeeting(store, at: start, title: title)
        try await store.setMeetingState(id: id, .processing)
        try await store.replaceSegments(
            meetingID: id, track: .others, with: [.init(startMs: 0, endMs: 1000, text: text)], engine: "fixture", ms: 5)
        try await store.markFinalDone(id: id)
        return id
    }

    func index(_ indexer: GraphWordIndexer = .init()) async throws {
        for _ in 0..<200 {
            let note = try await store.advanceGraphNoteWork(indexer: indexer, mayProceed: { true })
            let meeting = try await store.advanceGraphMeetingWork(indexer: indexer, mayProceed: { true })
            if note == .idle, meeting == .idle { return }
        }
        Issue.record("the name scan did not settle")
    }

    func linked(to owner: String) async throws -> Set<String> {
        let page = try await store.graphNeighbors(
            .init(nodeID: owner, scope: scope, time: .during(nil), includeMentions: true))
        return Set(page.neighbors.filter { $0.predicate == .mentions }.map(\.source.id))
    }

    /// First column that still holds `token`, across every table.
    func leftover(_ token: String) async throws -> String? {
        try await textHit(store, token: token)
    }
}

@Suite struct GraphNameReviewTests {
    @Test func answersASharedNamePerMeetingAndLinksIt() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let first = try await f.store.createGraphIdentity(kind: .person, displayName: "Jon Rivera", at: f.start)
            .identity
        let second = try await f.store.createGraphIdentity(kind: .person, displayName: "Jon Rivera", at: f.start)
            .identity
        let one = try await f.meeting("Jon Rivera will send it. Thanks, Jon Rivera.")
        let two = try await f.meeting("Ask Jon Rivera.", title: "Review")
        try await f.index()
        let items = try await f.store.graphInbox(scope: f.scope)
        #expect(Set(items.map(\.nodeKey)) == ["meeting:\(one)", "meeting:\(two)"])
        #expect(try await f.linked(to: first.id).isEmpty)

        let item = try #require(items.first { $0.nodeKey == "meeting:\(one)" })
        #expect(item.context == "Jon Rivera will send it. Thanks, Jon Rivera.")
        let set = try await f.store.answerGraphInboxItem(item, with: first, scope: f.scope, at: f.start)
        #expect(try await f.store.graphInbox(scope: f.scope).map(\.nodeKey) == ["meeting:\(two)"])
        try await f.index()
        #expect(try await f.linked(to: first.id) == ["meeting:\(one)"])
        #expect(try await f.linked(to: second.id).isEmpty)

        _ = try await f.store.undoChangeSet(id: set, at: f.start)
        #expect(try await f.linked(to: first.id).isEmpty)
        #expect(try await f.store.graphInbox(scope: f.scope).count == 2)
    }

    /// The answer to "Alex" says nothing about "Alex Kim" in the same note.
    @Test(arguments: [false, true]) func anAnswerCoversOnlyTheNameItWasAskedAbout(leaveUnlinked: Bool) async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let kim = try await f.store.createGraphIdentity(kind: .person, displayName: "Alex Kim", at: f.start).identity
        let jones = try await f.store.createGraphIdentity(kind: .person, displayName: "Alex Jones", at: f.start)
            .identity
        for person in [kim, jones] { _ = try await f.store.confirmGraphAlias("Alex", for: person, at: f.start) }
        let note = try await f.store.createNote(
            title: "Plan", body: "Alex Kim wrote the plan. Alex Jones reviewed it. Then Alex sent it.", at: f.start)
        let meeting = try await f.meeting("Alex Kim asked Alex Jones. Alex agreed.")
        try await f.index()
        let sources: Set<String> = ["note:\(note)", "meeting:\(meeting)"]
        #expect(try await f.linked(to: kim.id) == sources)
        #expect(try await f.linked(to: jones.id) == sources)

        for _ in sources {
            let item = try #require(try await f.store.graphInbox(scope: f.scope).first)
            #expect(item.name == "Alex")
            _ = try await f.store.answerGraphInboxItem(
                item, with: leaveUnlinked ? nil : jones, scope: f.scope, at: f.start)
        }
        try await f.index()
        #expect(try await f.store.graphInbox(scope: f.scope).isEmpty)
        #expect(try await f.linked(to: kim.id) == sources)
        #expect(try await f.linked(to: jones.id) == sources)
        let mentions = try await f.store.read { db in
            try Int.fetchOne(
                db, sql: "SELECT COUNT(*) FROM mention t JOIN entity e ON e.id=t.entity_id WHERE e.node_key=?",
                arguments: [jones.id])
        }
        #expect(mentions == (leaveUnlinked ? 2 : 4))
    }

    /// Two names shared by the same two people are two questions, and taking one answer back keeps the other.
    @Test func eachSharedNameInANoteIsItsOwnQuestion() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let kim = try await f.store.createGraphIdentity(kind: .person, displayName: "Alex Kim", at: f.start).identity
        let jones = try await f.store.createGraphIdentity(kind: .person, displayName: "Alex Jones", at: f.start)
            .identity
        for person in [kim, jones] {
            for name in ["Alex", "Coach"] { _ = try await f.store.confirmGraphAlias(name, for: person, at: f.start) }
        }
        let note = try await f.store.createNote(title: "Plan", body: "Alex met Coach. Alex left.", at: f.start)
        try await f.index()
        let items = try await f.store.graphInbox(scope: f.scope)
        #expect(Set(items.map(\.name)) == ["Alex", "Coach"] && items.count == 2)
        let alex = try #require(items.first { $0.name == "Alex" })
        let coach = try #require(items.first { $0.name == "Coach" })
        let set = try await f.store.answerGraphInboxItem(alex, with: kim, scope: f.scope, at: f.start)
        _ = try await f.store.answerGraphInboxItem(
            try #require(try await f.store.graphInbox(scope: f.scope).first { $0.id == coach.id }), with: jones,
            scope: f.scope, at: f.start)
        try await f.index()
        #expect(try await f.linked(to: kim.id) == ["note:\(note)"])
        #expect(try await f.linked(to: jones.id) == ["note:\(note)"])
        _ = try await f.store.undoChangeSet(id: set, at: f.start)
        #expect(try await f.store.graphInbox(scope: f.scope).map(\.name) == ["Alex"])
        #expect(try await f.linked(to: kim.id).isEmpty)
        #expect(try await f.linked(to: jones.id) == ["note:\(note)"])
    }

    @Test func anAnswerDoesNotMoveToThePersonItRuledOut() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let first = try await f.store.createGraphIdentity(kind: .person, displayName: "Jon Rivera", at: f.start)
            .identity
        let second = try await f.store.createGraphIdentity(kind: .person, displayName: "Jon Rivera", at: f.start)
            .identity
        _ = try await f.store.createNote(title: "Plan", body: "Jon Rivera", at: f.start)
        try await f.index()
        let item = try #require(try await f.store.graphInbox(scope: f.scope).first)
        _ = try await f.store.answerGraphInboxItem(item, with: first, scope: f.scope, at: f.start)
        try await f.index()
        _ = try await f.store.trashGraphIdentity(id: first.id, expectedRevision: first.revision, at: f.start)
        try await f.index()
        #expect(try await f.linked(to: second.id).isEmpty)
    }

    @Test func aliasesAndCompaniesLinkTextAndFirstNamesNeedAnAlias() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let jon = try await f.store.createGraphIdentity(kind: .person, displayName: "Jon", at: f.start).identity
        let acme = try await f.store.createGraphIdentity(kind: .company, displayName: "Acme", at: f.start).identity
        let note = try await f.store.createNote(title: "Plan", body: "Jon joined Acme. The acme of taste.", at: f.start)
        try await f.index()
        #expect(try await f.linked(to: jon.id).isEmpty)
        #expect(try await f.linked(to: acme.id) == ["note:\(note)"])
        let mentions = try await f.store.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM mention")
        }
        #expect(mentions == 1)

        let alias = try await f.store.confirmGraphAlias("Jon", for: jon, at: f.start)
        try await f.index()
        #expect(try await f.linked(to: jon.id) == ["note:\(note)"])
        _ = try await f.store.removeGraphAlias(alias, from: jon, at: f.start)
        #expect(try await f.linked(to: jon.id).isEmpty)
    }

    @Test func suggestsNewNamesOnceAddsThemWithUndoAndRemembersADismissal() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let detector = GraphWordIndexer(detects: [
            ("Jon Rivera", .person), ("Cameron", .person), ("Northwind", .company), ("Monday", .person),
        ])
        let note = try await f.store.createNote(
            title: "Plan", body: "Jon Rivera from Northwind met Cameron on Monday. Northwind agreed.", at: f.start)
        let meeting = try await f.meeting("Cameron here. Jon Rivera is late.")
        try await f.index(detector)

        let found = try await f.store.graphNameSuggestions(scope: f.scope)
        #expect(Set(found.map(\.name)) == ["Jon Rivera", "Cameron", "Northwind"])
        let jon = try #require(found.first { $0.name == "Jon Rivera" })
        #expect(jon.sourceCount == 2)
        #expect(
            ["Jon Rivera from Northwind met Cameron on Monday. Northwind agreed.", "Cameron here. Jon Rivera is late."]
                .contains(jon.context))
        #expect(Set(jon.sources.map(\.id)) == ["note:\(note)", "meeting:\(meeting)"])
        #expect(found.first { $0.name == "Northwind" }?.kind == .company)
        #expect(try await f.store.graphNameSuggestions(scope: .init(notes: .all, meetings: .all)).isEmpty)

        // Nothing links before the owner adds the name.
        #expect(try await f.store.ownerGraphDirectory(kind: .person).entries.isEmpty)
        let added = try await f.store.addGraphNameSuggestion(jon, as: .person, at: f.start)
        try await f.index(detector)
        #expect(try await f.linked(to: added.identity.id) == ["note:\(note)", "meeting:\(meeting)"])
        #expect(try await f.store.graphNameSuggestions(scope: f.scope).contains { $0.id == jon.id } == false)
        await #expect(throws: StoreError.conflict) {
            try await f.store.addGraphNameSuggestion(jon, as: .person, at: f.start)
        }

        // A lone first name arrives with its alias, in one undo.
        let cameron = try #require(found.first { $0.name == "Cameron" })
        let second = try await f.store.addGraphNameSuggestion(cameron, as: .person, at: f.start)
        try await f.index(detector)
        #expect(try await f.linked(to: second.identity.id).count == 2)
        let undone = try await f.store.undoChangeSet(id: second.changeSetID, at: f.start)
        #expect(try await f.store.ownerGraphDirectory(kind: .person).entries.map(\.id) == [added.identity.id])
        // Taken back, so the name is offered again.
        #expect(try await f.store.graphNameSuggestions(scope: f.scope).contains { $0.id == cameron.id })
        _ = try await f.store.undoChangeSet(id: try #require(undone.recordedChangeSetID), at: f.start)
        #expect(try await f.store.ownerGraphDirectory(kind: .person).entries.count == 2)
        #expect(
            try await f.store.graphAliases(
                for: [second.identity.id], scope: f.scope, time: .during(nil)
            ).map(\.spelling) == ["Cameron"])

        let northwind = try #require(found.first { $0.name == "Northwind" })
        let dismissal = try await f.store.dismissGraphNameSuggestion(northwind, at: f.start)
        #expect(try await f.store.graphNameSuggestions(scope: f.scope).isEmpty)
        _ = try await f.store.commitNote(
            id: note, title: "Plan", body: "Northwind, Northwind and Jon Rivera.", author: .owner, at: f.start)
        try await f.index(detector)
        #expect(try await f.store.graphNameSuggestions(scope: f.scope).isEmpty)
        _ = try await f.store.undoChangeSet(id: dismissal, at: f.start)
        #expect(try await f.store.graphNameSuggestions(scope: f.scope).map(\.name) == ["Northwind"])
    }

    @Test func anExcerptCutsBetweenWords() throws {
        let text = String(repeating: "left ", count: 30) + "Jon\nRivera " + String(repeating: "right ", count: 30)
        let range = try #require(text.range(of: "Jon\nRivera"))
        let excerpt = GraphInboxJournal.excerpt(text, around: range)
        #expect(excerpt.hasPrefix("…left left") && excerpt.hasSuffix("right right…"))
        #expect(excerpt.contains("left Jon Rivera right"))
    }

    @Test func aSuggestionCanNameSomeoneAlreadyAdded() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let jon = try await f.store.createGraphIdentity(kind: .person, displayName: "Jon Rivera", at: f.start).identity
        let note = try await f.store.createNote(title: "Plan", body: "Jonathan Rivera called.", at: f.start)
        try await f.index(.init(detects: [("Jonathan Rivera", .person)]))
        let found = try #require(try await f.store.graphNameSuggestions(scope: f.scope).first)
        _ = try await f.store.confirmGraphNameSuggestion(found, means: jon, at: f.start)
        try await f.index()
        #expect(try await f.linked(to: jon.id) == ["note:\(note)"])
        #expect(try await f.store.graphNameSuggestions(scope: f.scope).isEmpty)
    }

    @Test func deletingTheSourceRemovesNamesChoicesAndDismissals() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let detector = GraphWordIndexer(detects: [("Jon Rivera", .person)])
        let note = try await f.store.createNote(title: "Plan", body: "Jon Rivera called.", at: f.start)
        let meeting = try await f.meeting("Jon Rivera spoke.")
        try await f.index(detector)
        let found = try #require(try await f.store.graphNameSuggestions(scope: f.scope).first)
        let dismissal = try await f.store.dismissGraphNameSuggestion(found, at: f.start)

        _ = try await f.store.trashNote(id: note, at: f.start)
        #expect(try await f.rows() == [1, 1, 1])
        try await f.store.deleteNoteNow(id: note)
        try await f.store.deleteMeetingNow(id: meeting)
        #expect(try await f.rows() == [0, 0, 0])
        #expect(try await f.leftover(found.id) == nil)
        #expect(try await f.leftover("Rivera") == nil)
        #expect(try await f.store.undoChangeSet(id: dismissal, at: f.start).state == .tombstone)
    }

    enum Pause: CaseIterable { case meetingTrash, newTranscript, noteTrash, noteEdit }

    @Test(arguments: Pause.allCases) func aDismissedNameStaysDismissed(through pause: Pause) async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let detector = GraphWordIndexer(detects: [("Jon Rivera", .person)])
        let inNote = [.noteTrash, .noteEdit].contains(pause)
        let id =
            inNote
            ? try await f.store.createNote(title: "Plan", body: "Jon Rivera called.", at: f.start)
            : try await f.meeting("Jon Rivera spoke.")
        try await f.index(detector)
        let found = try #require(try await f.store.graphNameSuggestions(scope: f.scope).first)
        let dismissal = try await f.store.dismissGraphNameSuggestion(found, at: f.start)
        switch pause {
        case .meetingTrash:
            _ = try await f.store.trashMeeting(id: id, at: f.start)
            try await f.index(detector)
            _ = try await f.store.restoreMeeting(id: id, at: f.start)
        case .newTranscript:
            try await f.store.replaceSegments(
                meetingID: id, track: .others,
                with: [.init(startMs: 0, endMs: 1000, text: "Jon Rivera spoke again.")], engine: "fixture", ms: 5)
        case .noteTrash:
            _ = try await f.store.trashNote(id: id, at: f.start)
            try await f.index(detector)
            _ = try await f.store.restoreNote(id: id, at: f.start)
        case .noteEdit:
            _ = try await f.store.commitNote(
                id: id, title: "Plan", body: "Later, Jon Rivera called.", author: .owner, at: f.start)
        }
        try await f.index(detector)
        #expect(try await f.store.graphNameSuggestions(scope: f.scope).isEmpty)
        // It was the dismissal that held it back, and it can still be taken back.
        _ = try await f.store.undoChangeSet(id: dismissal, at: f.start)
        #expect(try await f.store.graphNameSuggestions(scope: f.scope).map(\.name) == ["Jon Rivera"])
    }

    @Test func aDismissalGoesWithItsLastSourceOrWhenAFinishedScanNoLongerFindsTheName() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let detector = GraphWordIndexer(detects: [("Jon Rivera", .person)])
        let note = try await f.store.createNote(title: "Plan", body: "Jon Rivera called.", at: f.start)
        let meeting = try await f.meeting("Jon Rivera spoke.")
        try await f.index(detector)
        let found = try #require(try await f.store.graphNameSuggestions(scope: f.scope).first)
        let dismissal = try await f.store.dismissGraphNameSuggestion(found, at: f.start)

        // Another source still holds the name.
        _ = try await f.store.trashMeeting(id: meeting, at: f.start)
        _ = try await f.store.commitNote(id: note, title: "Plan", body: "Nobody called.", author: .owner, at: f.start)
        try await f.index(detector)
        #expect(try await f.rows() == [0, 1, 1])
        // Erased while in Trash, long after its names left the table.
        try await f.store.deleteMeetingNow(id: meeting)
        #expect(try await f.rows() == [0, 1, 0])
        #expect(try await f.leftover(found.id) == nil)
        #expect(try await f.store.undoChangeSet(id: dismissal, at: f.start).state == .tombstone)
    }

    /// Reading a long note takes seconds. A dictation's first save must not wait for it: the reading here ends only
    /// after the save is done, so the order is what is checked, however slow the Mac is.
    @Test(arguments: [false, true]) func aDictationSavesWhileNamesAreBeingRead(inMeeting: Bool) async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        _ = try await f.store.createGraphIdentity(kind: .person, displayName: "Jon Rivera", at: f.start)
        if inMeeting {
            _ = try await f.meeting("Jon Rivera spoke.")
        } else {
            _ = try await f.store.createNote(title: "Plan", body: "Jon Rivera called.", at: f.start)
        }
        for step in [SlowIndexer.Step.matches, .names] {
            try await f.store.write { db in
                try db.execute(sql: "DELETE FROM graph_name_scan")
                for table in ["graph_note_seed", "graph_meeting_seed"] {
                    try db.execute(
                        sql: "INSERT INTO \(table)(id) VALUES (1) ON CONFLICT(id) DO UPDATE SET after_id=''")
                }
            }
            while try await f.store.seedGraphNoteWork(mayProceed: { true }) {}
            while try await f.store.seedGraphMeetingWork(mayProceed: { true }) {}
            let slow = SlowIndexer(step: step)
            let store = f.store
            let reading = Task.detached {
                if inMeeting {
                    _ = try await store.advanceGraphMeetingWork(indexer: slow, mayProceed: { true })
                } else {
                    _ = try await store.advanceGraphNoteWork(indexer: slow, mayProceed: { true })
                }
            }
            while !slow.started.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(1)) }
            let id = UUID()
            try await store.beginDictationJournal(
                id: id, createdAt: f.start, language: "en", mode: nil, appName: nil, bundleID: nil, expiresAt: nil,
                audioExpiresAt: nil)
            let waited = slow.finished.withLock { $0 }
            slow.release.withLock { $0 = true }
            try await reading.value
            try #require(!waited, "the first save waited for the \(step) step")
            #expect(slow.finished.withLock { $0 })
            try await store.discardDictation(id: id)
        }
    }

    @Test func aLibraryFromBeforeTheSectionsIsReadOnce() async throws {
        let files = StoreFixture()
        defer { files.remove() }
        let old = LocalStore(root: files.root, keys: files.keys, migrationTarget: "v36-graph-inbox-seed")
        try await old.open()
        await old.setNoteIndexer(FakeNoteIndexer())
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let note = try await old.createNote(title: "Plan", body: "Jon Rivera called.", at: start)
        try await old.write { db in
            try db.execute(sql: "DELETE FROM graph_note_seed")
            try db.execute(sql: "DELETE FROM graph_meeting_seed")
            try db.execute(sql: "DELETE FROM graph_work")
        }
        await old.close()
        let store = files.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        #expect(try await store.graphNamesPending())
        let indexer = GraphWordIndexer(detects: [("Jon Rivera", .person)])
        for _ in 0..<8 {
            _ = try await store.advanceGraphNoteWork(indexer: indexer, mayProceed: { true })
            _ = try await store.advanceGraphMeetingWork(indexer: indexer, mayProceed: { true })
        }
        #expect(try await store.graphNamesPending() == false)
        let scope = GraphEvidenceScope(notes: .all, meetings: .all, ownerIdentities: true)
        let found = try await store.graphNameSuggestions(scope: scope)
        #expect(found.map(\.name) == ["Jon Rivera"])
        #expect(found.first?.sources.map(\.id) == ["note:\(note)"])
    }

    /// A library from before people, the Graph and the Inbox existed: nothing is lost, nothing links by itself, and
    /// its old notes and meetings are read for names.
    @Test func aLibraryFromBeforeThePeopleSectionOpensAndOffersItsNames() async throws {
        let files = StoreFixture()
        defer { files.remove() }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let old = LocalStore(root: files.root, keys: files.keys, migrationTarget: "v22-note-retrieval-revisions")
        try await old.open()
        await old.setNoteIndexer(FakeNoteIndexer())
        let note = try await old.createNote(title: "Plan", body: "Jon Rivera sent the plan.", at: start)
        let meeting = try await startMeeting(old, at: start, title: "Review")
        try await old.setMeetingState(id: meeting, .processing)
        try await old.replaceSegments(
            meetingID: meeting, track: .others, with: [.init(startMs: 0, endMs: 1000, text: "Ask Cameron Ortiz.")],
            engine: "fixture", ms: 5)
        try await old.markFinalDone(id: meeting)
        var dictations: Set<String> = []
        for word in ["One", "Two", "Three", "Four", "Five"] {
            dictations.insert(
                try await old.insertDictation(
                    rawText: "\(word) for Jon Park", cleanedText: nil, bundleID: nil, createdAt: start))
        }
        await old.close()

        let store = files.store()
        let scope = GraphEvidenceScope(notes: .all, meetings: .all, relationScopes: ["owner"], ownerIdentities: true)
        let detector = GraphWordIndexer(detects: [
            ("Jon Rivera", .person), ("Cameron Ortiz", .person), ("Jon Park", .person),
        ])
        for _ in 0..<2 {
            try await store.open()
            await store.setNoteIndexer(FakeNoteIndexer())
            for _ in 0..<50 {
                let notes = try await store.advanceGraphNoteWork(indexer: detector, mayProceed: { true })
                let meetings = try await store.advanceGraphMeetingWork(indexer: detector, mayProceed: { true })
                if notes == .idle, meetings == .idle { break }
            }
            #expect(try await store.ownerGraphDirectory(kind: .person).entries.isEmpty)
            #expect(try await store.graphInbox(scope: scope).isEmpty)
            // Dictations stay out, so Jon Park is not offered.
            #expect(
                Set(try await store.graphNameSuggestions(scope: scope).map(\.name)) == ["Jon Rivera", "Cameron Ortiz"])
            #expect(try await store.noteBody(id: note) == "Jon Rivera sent the plan.")
            #expect(Set(try await store.dictationTexts(ids: Array(dictations)).keys) == dictations)
            await store.close()
        }
    }

    @Test func turningSuggestionsOffErasesTheNamesAndOnFindsThemAgain() async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let detector = GraphWordIndexer(detects: [("Jon Rivera", .person), ("Cameron Ortiz", .person)])
        _ = try await f.store.createNote(title: "Plan", body: "Jon Rivera called.", at: f.start)
        _ = try await f.meeting("Cameron Ortiz is late.")
        try await f.index(detector)
        let jon = try #require(
            try await f.store.graphNameSuggestions(scope: f.scope).first { $0.name == "Jon Rivera" })
        let added = try await f.store.addGraphNameSuggestion(jon, as: .person, at: f.start).identity

        try await f.store.setFindsGraphNames(false)
        #expect(try await f.store.graphNameSuggestions(scope: f.scope).isEmpty)
        #expect(try await f.rows() == [0, 0, 0])
        // New writing is still linked to the people already added, and no new name is recorded.
        let later = try await f.store.createNote(
            title: "Later", body: "Jon Rivera met Cameron Ortiz.", at: f.start)
        _ = try await f.meeting("Cameron Ortiz again.")
        try await f.index(detector)
        #expect(try await f.rows() == [0, 0, 0])
        #expect(try await f.linked(to: added.id).contains("note:\(later)"))

        try await f.store.setFindsGraphNames(true)
        try await f.index(detector)
        #expect(try await f.store.graphNameSuggestions(scope: f.scope).map(\.name) == ["Cameron Ortiz"])
    }
}

extension GraphNameFixture {
    /// Candidates, scans and dismissals.
    fileprivate func rows() async throws -> [Int] {
        try await store.read { db in
            try ["graph_name_candidate", "graph_name_scan", "graph_name_dismissal"].map {
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \($0)") ?? -1
            }
        }
    }
}
