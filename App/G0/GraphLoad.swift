#if DEBUG
    import Foundation
    import HaloCore
    import HaloData
    import HaloNotes
    import Synchronization

    /// The graph's background work for `make g0 G0_LOAD=brain-saturated` (add-knowledge-graph 5.4): the app's own passes
    /// over a temporary library, at the app's priority, behind the run's `NotesWorkGate`. The first start seeds people,
    /// companies and `noteCount` notes that name them, and grants a made-up calendar. No permission is asked and no real
    /// calendar or contact is read: every invitation comes from this file. Whenever the passes run dry, `edits` notes
    /// are rewritten and the calendar is published again with moved meetings, so they have names to find, invitations
    /// to link, pairs and days to count. One step is one pass that wrote something. A failure ends the run instead of
    /// measuring no load.
    final class GraphLoad: G0Load {
        let name = "graph"
        let noteCount: Int
        let edits: Int
        private let gate: NotesWorkGate
        private let root: URL
        private let meter = GraphLoadMeter()
        private var library: Library?
        private var loop: Task<String?, Never>?

        nonisolated struct Library: Sendable {
            static let words = 200
            static let people = (0..<40).map { "\($0.isMultiple(of: 2) ? "Jon" : "Cameron") Load\(letter($0))" }
            static let companies = ["Oak Load", "Pine Load", "Elm Load"]
            static let calendar = CalendarGraphScope(sourceID: "g0", calendarID: "g0")
            static let start = Date(timeIntervalSince1970: 1_780_000_000)

            let store: LocalStore
            let notes: [String]
            let grant: CalendarGraphGrant

            /// A name without digits, as a person's is.
            private static func letter(_ index: Int) -> String {
                let letters = Array("abcdefghijklmnopqrstuvwxyz")
                return "\(letters[index / 26])\(letters[index % 26])"
            }

            static func title(_ index: Int) -> String { "G0 graph \(index + 1)" }

            /// Ordinary text with three people and a company in it, different in each round.
            static func body(_ index: Int, round: Int) -> String {
                let named = (0..<3).map { people[(index * 7 + round * 11 + $0 * 13) % people.count] }
                return NoteFixture.large(words: words, seed: UInt64(round * 10_000 + index + 1))
                    + "\n\n\(named[0]) met \(named[1]) and \(named[2]) at \(companies[index % companies.count])."
            }

            /// Eight weekly meetings over a year, moved a little in each round. `ready` is asked before each page.
            func publishCalendar(
                round: Int, ready: @Sendable () async throws -> Void, mayProceed: @escaping @Sendable () -> Bool
            ) async throws {
                let refresh = try await store.beginCalendarGraphRefresh(grant: grant, mayProceed: mayProceed)
                var from = grant.interval.start
                while from < grant.interval.end {
                    try await ready()
                    let until = min(from.addingTimeInterval(31 * 86_400), grant.interval.end)
                    let page = try await store.admitCalendarGraphPage(
                        refresh: refresh, scope: Self.calendar, interval: DateInterval(start: from, end: until))
                    let events = (0..<8 * 52).compactMap { slot -> CalendarGraphOccurrence? in
                        let original = grant.interval.start.addingTimeInterval(Double(slot / 8 * 7 + slot % 8) * 86_400)
                        let start = original.addingTimeInterval(Double((round + slot) % 4) * 900)
                        guard start >= from, start < until else { return nil }
                        return CalendarGraphOccurrence(
                            itemID: "series-\(slot % 8)", original: original, title: "G0 review \(slot % 8 + 1)",
                            interval: DateInterval(start: start, duration: 1_800), timeZone: nil,
                            inviteeNames: (0..<5).map { Self.people[(slot % 8 * 5 + $0) % Self.people.count] })
                    }
                    try await store.stageCalendarGraph(events, page: page, refresh: refresh, mayProceed: mayProceed)
                    from = until
                }
                try await store.publishGraphSource(refresh, mayProceed: mayProceed)
            }

            /// Gives the passes something new to read. It waits for the gate like the passes: these writes are the
            /// load's, not the owner's.
            func refill(
                round: Int, edits: Int, ready: @Sendable () async throws -> Void,
                mayProceed: @escaping @Sendable () -> Bool
            ) async throws {
                for step in 0..<min(edits, notes.count) {
                    try Task.checkCancellation()
                    try await ready()
                    let index = (round * edits + step) % notes.count
                    try await store.commitNote(
                        id: notes[index], title: Self.title(index), body: Self.body(index, round: round),
                        author: .owner, at: Self.start.addingTimeInterval(Double(notes.count + round)))
                }
                try await publishCalendar(round: round, ready: ready, mayProceed: mayProceed)
            }
        }

        init(
            gate: NotesWorkGate,
            root: URL = FileManager.default.temporaryDirectory.appending(
                path: "halo-g0-brain-graph", directoryHint: .isDirectory),
            noteCount: Int = 400, edits: Int = 20
        ) {
            self.gate = gate
            self.root = root
            self.noteCount = noteCount
            self.edits = edits
        }

        /// Opens the temporary library and seeds it once. A library left by an earlier run is removed first.
        func prepare() async throws {
            guard library == nil else { return }
            try? FileManager.default.removeItem(at: root)
            let store = LocalStore(root: root, keys: MemoryKeyStore())
            await store.setNoteIndexer(NoteIndexAdapter())
            try await store.open()
            for name in Library.people {
                _ = try await store.createGraphIdentity(kind: .person, displayName: name, at: Library.start)
            }
            for name in Library.companies {
                _ = try await store.createGraphIdentity(kind: .company, displayName: name, at: Library.start)
            }
            var notes: [String] = []
            for index in 0..<noteCount {
                notes.append(
                    try await store.createNote(
                        title: Library.title(index), body: Library.body(index, round: 0),
                        at: Library.start.addingTimeInterval(Double(index))))
            }
            let grant = try await store.grantCalendarGraphAccess(
                scopes: [Library.calendar], endingAt: Library.start, calendar: Calendar(identifier: .gregorian))
            let library = Library(store: store, notes: notes, grant: grant)
            try await library.publishCalendar(round: 0, ready: {}, mayProceed: { true })
            self.library = library
        }

        func start() async {
            do {
                try await prepare()
            } catch {
                G0Runner.fail("graph load: \(error)")
            }
            guard loop == nil, let library else { return }
            meter.reset()
            let gate = self.gate
            let admission = gate.workAdmission
            let meter = self.meter
            let edits = self.edits
            loop = Task.detached(priority: .utility) {
                let indexer = GraphMentionAdapter()
                let ready: @Sendable () async throws -> Void = {
                    if !admission.allowsWork { try await gate.waitForVaultWork() }
                }
                while !Task.isCancelled {
                    do {
                        try await ready()
                        let start = ContinuousClock.now
                        switch try await library.store.advanceGraphForLoad(
                            noteIndexer: indexer, meetingIndexer: indexer, mayProceed: { admission.allowsWork })
                        {
                        case .worked: meter.append(SpinShared.milliseconds(start.duration(to: .now)))
                        case .waited: await Task.yield()
                        case .idle:
                            try await library.refill(
                                round: meter.nextRound(), edits: edits, ready: ready,
                                mayProceed: { admission.allowsWork })
                        }
                    } catch is CancellationError {
                        // The gate closed inside the step, or the run is over. Neither is a failure.
                        continue
                    } catch {
                        return Task.isCancelled ? nil : String(describing: error)
                    }
                }
                return nil
            }
        }

        func stop() async {
            guard let loop else { return }
            loop.cancel()
            let failure = await loop.value
            self.loop = nil
            if let failure { G0Runner.fail("graph load: \(failure)") }
        }

        func steps() -> [Double] { meter.steps.withLock { $0 } }

        /// Relations of each kind in the temporary library, so a test can tell real work from an empty loop.
        func relations() async throws -> Set<GraphNeighbor.Predicate> {
            guard let library else { return [] }
            let scope = GraphEvidenceScope(
                notes: .all, meetings: .all, relationScopes: ["owner", "calendar"], ownerIdentities: true)
            let person = try await library.store.confirmedPerson(name: Library.people[0])
            guard case .confirmed(let owner) = person else { return [] }
            var found: Set<GraphNeighbor.Predicate> = []
            // One page each: a page of mentions would hide everything behind it.
            for predicate in [GraphNeighbor.Predicate.mentions, .attended] {
                let page = try await library.store.graphNeighbors(
                    GraphNeighborQuery(
                        nodeID: owner.id, scope: scope, time: .during(nil), includeMentions: true,
                        predicates: [predicate]))
                if !page.neighbors.isEmpty { found.insert(predicate) }
            }
            return found
        }

        /// Closes the temporary library (tests; a g0 run ends with the process).
        func close() async {
            await stop()
            await library?.store.close()
            library = nil
            try? FileManager.default.removeItem(at: root)
        }
    }

    nonisolated final class GraphLoadMeter: Sendable {
        let steps = Mutex<[Double]>([])
        private let rounds = Mutex(0)

        /// Never repeats, over all trials of a run: writing a note's own text again is not an edit, and is refused.
        func nextRound() -> Int {
            rounds.withLock { rounds in
                rounds += 1
                return rounds
            }
        }

        func reset() { steps.withLock { $0 = [] } }
        func append(_ step: Double) { steps.withLock { $0.append(step) } }
    }
#endif
