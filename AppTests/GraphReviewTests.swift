import Foundation
import HaloCore
import HaloModels
import HaloUI
import Synchronization
import Testing

@testable import Halo
@testable import HaloData

/// What a person meets in People, Graph and Inbox: names found in their own library, and what happens to them.
@Suite(.timeLimit(.minutes(2))) @MainActor struct GraphReviewTests {
    private final class Resources: LanguageModelInstalls {
        var readiness: [ModelSpec.ID: ModelReadiness] { [:] }
        var isGuardHeld: Bool { false }
        func register(_ specs: [ModelSpec]) {}
        func guardChanges() -> AsyncStream<Bool> { AsyncStream { $0.finish() } }
    }

    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    // MARK: Finding names

    @Test func systemNamesFindsAPersonAndNeverANumberOrALowercaseWord() {
        let text = "Yesterday I met with Jon Rivera in Paris about the plan for 2027."
        let names = GraphMentionAdapter.systemNames(in: text)
        let people = names.filter { $0.kind == .person }.map {
            (text as NSString).substring(with: NSRange($0.range))
        }
        #expect(people == ["Jon Rivera"])
    }

    @Test func namesInCodeAndLinksAreNotSuggested() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        _ = try await store.createNote(
            title: "Build", body: "`Jon Rivera` is a variable.\n\n```\nJon Rivera\n```\n", at: now)
        _ = try await store.createNote(title: "Call", body: "Cameron Ortiz called.", at: now)
        try await readNames(store)
        let found = try await store.graphNameSuggestions(scope: GraphOwnerTimelineModel.scope)
        #expect(found.map(\.name) == ["Cameron Ortiz"])
    }

    /// A long note is read in pieces. Names keep their places, and reading stops when a dictation starts.
    @Test func aLongNoteIsReadInPiecesAndStopsBetweenThem() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        let line = "Café notes for the week, and Jon Rivera called about the plan.\r\n"
        let body = String(repeating: line, count: 1_000)
        let id = try await store.createNote(title: "Plan", body: body, at: now)
        let note = try #require(try await store.snapshotGraphNoteMentions(id: id))
        let pieces = Mutex(0)
        let indexer = GraphMentionAdapter { text in
            pieces.withLock { $0 += 1 }
            return GraphFixtures.detect([("Jon Rivera", .person)], in: text)
        }
        let found = try indexer.detectedNames(in: note, mayProceed: { true })
        let read = pieces.withLock { $0 }
        #expect(read > 3)
        #expect(found.count == 1_000)
        #expect(Set(found.map { (note.body as NSString).substring(with: NSRange($0.range)) }) == ["Jon Rivera"])
        #expect(throws: CancellationError.self) {
            try indexer.detectedNames(in: note, mayProceed: { pieces.withLock { $0 } < read + 2 })
        }
        #expect(pieces.withLock { $0 } == read + 2)
    }

    // MARK: A new library

    @Test func fiveDictationsAndOneMeetingOfferNamesThatStartTheGraph() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        for index in 0..<5 {
            _ = try await store.insertDictation(
                rawText: "Tell Cameron Ortiz about item \(index).", cleanedText: nil, bundleID: nil, createdAt: now)
        }
        try await meeting(store, "Intro call", "Hi, this is Jon Rivera from Northwind.")
        try await readNames(store)

        let (library, undo) = try await library(store)
        let review = GraphReviewModel()
        let watching = Task {
            await review.observe(.init(reviewing: library.state), in: store, admission: nil)
        }
        defer { watching.cancel() }
        try await waitUntil { review.loaded && !review.suggestions.isEmpty }
        // Dictations stay out of the graph, so the name spoken only there is not offered.
        #expect(review.suggestions.map(\.name) == ["Jon Rivera"])
        #expect(review.shared.isEmpty)
        let reader = GraphStore(store: store)
        #expect(try await reader.load(scope: GraphOwnerTimelineModel.scope, time: .during(nil)).nodes.isEmpty)

        let suggestion = try #require(review.suggestions.first)
        #expect(suggestion.context.contains("this is Jon Rivera"))
        let add: @MainActor () async throws -> String = {
            try await store.addGraphNameSuggestion(suggestion, as: .person, at: now).changeSetID
        }
        review.perform("Add Person", library: library, isCurrent: { true }, add)
        try await waitUntil { review.suggestions.isEmpty && !review.acting }
        #expect(review.actionFailure == nil)
        try await readNames(store)
        let linked = try await GraphReviewModel.retrying {
            try await reader.load(scope: GraphOwnerTimelineModel.scope, time: .during(nil))
        }
        #expect(Set(linked.nodes.map(\.title)) == ["Jon Rivera", "Intro call"])

        undo.undo()
        try await waitUntil { review.suggestions.map(\.name) == ["Jon Rivera"] }
        #expect(try await store.ownerGraphDirectory(kind: .person).entries.isEmpty)
        withExtendedLifetime(library) {}
    }

    // MARK: Two people with one name

    @Test func sharedNamesAreCountedToldApartAndLinkedByOneAnswer() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        let first = try await store.createGraphIdentity(kind: .person, displayName: "Jon Park", at: now).identity
        let second = try await store.createGraphIdentity(kind: .person, displayName: "Jon Park", at: now).identity
        let acme = try await store.createGraphIdentity(kind: .company, displayName: "Acme", at: now).identity
        _ = try await store.createWorksAt(
            person: first, company: acme,
            start: .init(instant: now, zone: "UTC", precision: .instant), at: now)
        try await meeting(store, "Pilot review", "Jon Park can join on Thursday.")
        try await readNames(store)

        let (library, _) = try await library(store)
        let counting = Task { await GraphReviewModel.watchInbox(library, in: store, admission: nil) }
        defer { counting.cancel() }
        try await waitUntil { library.state.inboxCount == 1 }

        let scope = GraphOwnerTimelineModel.scope
        #expect(
            try await GraphReviewModel.hint(for: first.id, scope: scope, in: store, admission: nil) == "Works at Acme")
        #expect(
            try await GraphReviewModel.hint(for: second.id, scope: scope, in: store, admission: nil)
                == "Nothing linked yet")

        let item = try #require(try await store.graphInbox(scope: scope).first)
        let owner = try #require(item.candidates.first { $0.id == first.id })
        _ = try await store.answerGraphInboxItem(item, with: owner, scope: scope, at: now)
        try await waitUntil { library.state.inboxCount == 0 }
        try await readNames(store)
        let mentions = try await GraphReviewModel.retrying {
            try await store.graphTimeline(
                .init(nodeID: first.id, scope: scope, time: .during(nil), includeMentions: true), after: nil)
        }
        #expect(mentions.rows.contains { $0.predicate == .mentions && $0.source.title == "Pilot review" })
    }

    // MARK: Forget

    @Test func forgetLeavesThePageAndErasesTheRecord() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Jon Rivera", at: now).identity
        let (library, undo) = try await library(store)
        library.state.open(.graphIdentity(person.id))
        await library.forgetGraphIdentity(person)
        #expect(library.state.path.isEmpty)
        #expect(try await store.ownerGraphIdentity(id: person.id) == nil)
        #expect(try await store.trashedGraphIdentities().isEmpty)
        #expect(!undo.canUndo)
    }

    @Test func aFailedForgetKeepsThePageAndSaysSo() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Jon Rivera", at: now).identity
        let (library, _) = try await library(store)
        var outcomes: [NoticeCatalog.LibraryOutcome] = []
        library.host.postOutcome = { outcomes.append($0) }
        library.state.open(.graphIdentity(person.id))
        // Renamed elsewhere while the question was open, so the store refuses the record it was asked about.
        _ = try await store.renameGraphIdentity(
            id: person.id, expectedRevision: person.revision, to: "Jon Park", at: now)
        await library.forgetGraphIdentity(person)
        #expect(library.state.path == [.graphIdentity(person.id)])
        #expect(outcomes == [.forgetRefused])
        #expect(try await store.ownerGraphIdentity(id: person.id)?.displayName == "Jon Park")
    }

    /// The erasure is committed and the library file cannot be cleaned after it: the record is gone, and it says so.
    @Test func aForgetThatStopsAfterTheErasureSaysTheRecordIsGone() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Jon Rivera", at: now).identity
        let (library, _) = try await library(store)
        var outcomes: [NoticeCatalog.LibraryOutcome] = []
        library.host.postOutcome = { outcomes.append($0) }
        library.state.open(.graphIdentity(person.id))
        let peer = try await fixture.reopened()
        try await withReadSnapshot(of: peer) { await library.forgetGraphIdentity(person) }
        #expect(outcomes == [.forgetIncomplete])
        #expect(library.state.path.isEmpty)
        #expect(try await store.ownerGraphIdentity(id: person.id) == nil)
        await peer.close()
    }

    // MARK: Undo

    /// Another window merged the same two people the other way round. Merging again would hide both, so nothing
    /// happens, the owner is told, and no command is left behind that would do nothing.
    @Test(arguments: [NoticeCatalog.LibraryOutcome.Revert.redo, .undo])
    func mergingAgainSaysSoWhenALaterChangeStays(_ command: NoticeCatalog.LibraryOutcome.Revert) async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        let jon = try await store.createGraphIdentity(kind: .person, displayName: "Jon Rivera", at: now).identity
        let other = try await store.createGraphIdentity(kind: .person, displayName: "J Rivera", at: now).identity
        let (library, undo) = try await library(store)
        var outcomes: [NoticeCatalog.LibraryOutcome] = []
        library.host.postOutcome = { outcomes.append($0) }
        func shown(_ id: String) async -> GraphOwnerIdentity? { try? await store.ownerGraphIdentity(id: id) }

        let merge = try await store.mergeGraphIdentity(other, into: jon, at: now)
        if command == .redo {
            library.registerGraphIdentityUndo(changeSetID: merge, name: "Merge People")
            undo.undo()
            try await waitUntil { await shown(other.id) != nil }
        } else {
            let separate = try await store.separateGraphIdentity(other.id, from: jon, at: now)
            library.registerGraphIdentityUndo(changeSetID: separate, name: "Separate Records")
        }
        let second = try #require(await shown(other.id))
        _ = try await store.mergeGraphIdentity(jon, into: second, at: Date())

        if command == .redo { undo.redo() } else { undo.undo() }
        try await waitUntil { !outcomes.isEmpty }
        #expect(outcomes == [.keptLaterChange(command)])
        #expect(
            outcomes.map(NoticeCatalog.library).first?.detail
                == "It changed again afterward, so \(command.rawValue) left the newer version.")
        #expect(try await store.ownerGraphDirectory(kind: .person).entries.map(\.id) == [other.id])
        #expect(try await store.mergedGraphIdentities(into: other.id).map(\.id) == [jon.id])
        #expect(!undo.canUndo)
        #expect(!undo.canRedo)
    }

    // MARK: Dictation first

    @Test func peopleWaitForADictationToFinish() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        _ = try await store.createGraphIdentity(kind: .person, displayName: "Jon Rivera", at: now)
        let gate = NotesWorkGate()
        let session = UUID()
        gate.keyDown(session)
        let admission = GraphCanvasAdmission(gate: gate, resources: Resources())
        let directory = GraphOwnerDirectoryModel()
        let watching = Task { await directory.observe(store) }
        defer { watching.cancel() }
        try await waitUntil { directory.observing }
        let reading = Task { await directory.load(directory.request, from: store, admission: admission) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(directory.loading && directory.entries.isEmpty)
        gate.settled(session)
        await reading.value
        #expect(directory.entries.map(\.displayName) == ["Jon Rivera"])
    }

    // MARK: By time

    @Test func oneMonthOpensInWebUntilALayoutIsChosen() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        let calendar = LibraryFixtures.calendar
        let december = NoteFixtures.local(day: 4, hour: 9, minute: 0)
        _ = try await store.createNote(title: "Plan", body: "Outline", at: december)
        _ = try await store.createNote(title: "Journal", body: "[[Plan]]", at: december)
        let reader = GraphStore(store: store)
        let scope = GraphOwnerTimelineModel.scope
        let one = try await GraphReviewModel.retrying { try await reader.load(scope: scope, time: .during(nil)) }
        let settings = GraphWindowSettings()
        settings.suggestLayout(for: one, calendar: calendar)
        #expect(settings.layout == .web)

        let chosen = GraphWindowSettings()
        chosen.layoutChosen = true
        chosen.suggestLayout(for: one, calendar: calendar)
        #expect(chosen.layout == .strata)

        let january = try #require(calendar.date(byAdding: .month, value: 1, to: december))
        _ = try await store.createNote(title: "Review", body: "[[Plan]]", at: january)
        let two = try await GraphReviewModel.retrying { try await reader.load(scope: scope, time: .during(nil)) }
        let later = GraphWindowSettings()
        later.suggestLayout(for: two, calendar: calendar)
        #expect(later.layout == .strata)

        let scene = try await GraphCanvasScene.build(snapshot: two, calendar: calendar, presentationID: UUID())
        let rows = try #require(scene.strata).rows(of: scene.nodes)
        #expect(
            rows.map(\.band) == [december, january].map { .month(calendar.dateInterval(of: .month, for: $0)!.start) })
        #expect(scene.nodes[rows[0].node].title == "Journal")
    }

    @Test func datesSayOnlyWhatIsKnown() {
        let day = Calendar.current.startOfDay(for: now)
        let noon = day.addingTimeInterval(12 * 3_600)
        func validity(_ time: GraphEvidenceTime) -> String {
            let node = GraphNodeSummary(id: "person:a", kind: .person, title: "Jon", taint: .firstParty)
            return GraphRelationshipLabels(
                source: node, target: node, predicate: .worksAt, status: .accepted, evidenceKind: .owner, time: time
            ).validity
        }
        let date = day.formatted(date: .abbreviated, time: .omitted)
        #expect(validity(.interval(start: day, end: nil)) == "From \(date)")
        let spoken = noon.formatted(date: .abbreviated, time: .shortened)
        #expect(validity(.interval(start: noon, end: noon.addingTimeInterval(3.5))) == spoken)
    }

    /// An invitation says who was asked to come. No surface may turn it into who came (add-knowledge-graph D3).
    @Test func aCalendarInvitationReadsAsInvited() {
        let person = GraphNodeSummary(id: "entity:a", kind: .person, title: "Jon", taint: .firstParty)
        let event = GraphNodeSummary(id: "entity:b", kind: .event, title: "Planning", taint: .mixed)
        for kind in [nil, GraphEvidenceLocation.Source.Kind.calendar] {
            let labels = GraphRelationshipLabels(
                source: person, target: event, predicate: .attended, status: .accepted, evidenceKind: kind,
                time: .point(now))
            #expect(labels.relationship == "Jon · Invited · Planning")
            #expect(labels.provenance == "Calendar invitation · Attendance unknown")
        }
        let recorded = GraphRelationshipLabels(
            source: event, target: event, predicate: .occurrenceOf, status: .accepted, evidenceKind: .calendar,
            time: .point(now))
        #expect(recorded.provenance == "Recorded Calendar occurrence")
    }

    // MARK: Helpers

    private func library(_ store: LocalStore) async throws -> (LibraryWindowModel, UndoManager) {
        let library = LibraryWindowModel(
            store: store, registry: .shipping, defaults: LibraryTestStore.defaults())
        let undo = UndoManager()
        library.undoManager = { undo }
        library.state.ownedSections = [.people, .graph, .inbox]
        await library.storeOpened()
        return (library, undo)
    }

    private func meeting(_ store: LocalStore, _ title: String, _ line: String) async throws {
        let id = try await store.createMeeting(
            createdAt: now, title: title, sourceApp: "Zoom", inPerson: false, language: "en",
            calendarSeriesKey: nil, occurrenceDate: nil)
        try await store.setMeetingState(id: id, .processing)
        try await store.replaceSegments(
            meetingID: id, track: .others, with: [.init(startMs: 0, endMs: 3_500, text: line)],
            engine: "parakeet-ultra", ms: 5)
        try await store.markFinalDone(id: id)
    }

    /// Reads every note and meeting with a fixed list of names, so the result does not depend on the system's model.
    private func readNames(_ store: LocalStore) async throws {
        let names: [(String, GraphOwnerIdentity.Kind)] = [
            ("Jon Rivera", .person), ("Jon Park", .person), ("Cameron Ortiz", .person),
        ]
        let indexer = GraphMentionAdapter { GraphFixtures.detect(names, in: $0) }
        for _ in 0..<200 {
            let note = try await store.advanceGraphNoteWork(indexer: indexer, mayProceed: { true })
            let meeting = try await store.advanceGraphMeetingWork(indexer: indexer, mayProceed: { true })
            if note == .idle, meeting == .idle { return }
        }
        Issue.record("Names are still waiting")
    }

    private func waitUntil(
        sourceLocation: SourceLocation = #_sourceLocation, _ condition: @MainActor () async -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(60)
        while ContinuousClock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Timed out", sourceLocation: sourceLocation)
        throw CancellationError()
    }
}
