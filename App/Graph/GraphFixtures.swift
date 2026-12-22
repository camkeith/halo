#if DEBUG
    import AppKit
    import HaloCore
    import HaloData
    import HaloModels
    import HaloUI

    /// People, Companies, Inbox and Graph windows for `make snapshots`. Each is the live main window over its own
    /// temporary library (in-memory keys, removed when the run ends) with the fixed notes and meetings below. Names are
    /// found by a fixed list, so the pictures do not depend on the system's language data.
    @MainActor enum GraphFixtures {
        enum Scene {
            case people, newPeople, companies, person, newPerson, company, merge, forget, split
            case inbox, emptyInbox, web, strata, asOf, list, newGraph
            /// A month with more items than its row draws, and one note most of the others link to.
            case dense, hubs, hiddenHubs
            /// The local Graph of a note that links to that hub, which the page leaves out.
            case localHub
            case personInspector, locked, failed, webContrast, strataContrast

            /// One meeting and no notes or people yet.
            var isNewLibrary: Bool { self == .newPeople || self == .newGraph }
            var isDense: Bool { self == .dense || self == .hubs || self == .hiddenHubs || self == .localHub }
            /// Strata needs more than one month to show its rows.
            var showsRows: Bool { self == .strata || self == .strataContrast || self == .dense }
            var showsWeb: Bool { self == .web || self == .asOf || self == .webContrast || isDense && !showsRows }
        }

        static let now = NoteFixtures.now
        private static var fixtures: [ObjectIdentifier: GraphFixture] = [:]

        static func window(_ scene: Scene) -> NSWindow {
            let fixture = GraphFixture(scene: scene)
            fixtures[ObjectIdentifier(fixture.controller.window)] = fixture
            return fixture.controller.window
        }

        static func prepare(_ window: NSWindow) async throws {
            try await fixtures[ObjectIdentifier(window)]?.prepare()
        }

        /// The library behind a window, for the test that checks what its entry shows.
        static func store(of window: NSWindow) -> LocalStore? { fixtures[ObjectIdentifier(window)]?.store }

        static func removeStores() {
            for fixture in fixtures.values { fixture.remove() }
            fixtures = [:]
        }

        fileprivate static let names: [(String, GraphOwnerIdentity.Kind)] = [
            ("Cameron Blake", .person), ("Globex", .company), ("Jon Rivera", .person), ("Cameron Ortiz", .person),
            ("Northwind", .company),
        ]

        /// The fixed list as detected names, in the order of the text.
        nonisolated static func detect(
            _ names: [(String, GraphOwnerIdentity.Kind)], in text: String
        ) -> [GraphDetectedName] {
            names.flatMap { name, kind -> [GraphDetectedName] in
                var found: [GraphDetectedName] = []
                var start = text.startIndex
                while let range = text.range(of: name, range: start..<text.endIndex) {
                    let place = NSRange(range, in: text)
                    found.append(.init(kind: kind, range: place.location..<NSMaxRange(place)))
                    start = range.upperBound
                }
                return found
            }
        }
    }

    @MainActor private final class GraphFixture {
        /// Nothing is dictating while the pictures are taken.
        private final class Resources: LanguageModelInstalls {
            var readiness: [ModelSpec.ID: ModelReadiness] { [:] }
            var isGuardHeld: Bool { false }
            func register(_ specs: [ModelSpec]) {}
            func guardChanges() -> AsyncStream<Bool> { AsyncStream { $0.finish() } }
        }

        let scene: GraphFixtures.Scene
        let controller: MainWindowController
        private let support: URL
        fileprivate let store: LocalStore
        private let model: LibraryWindowModel
        private let resources = Resources()
        private let defaults: UserDefaults
        private let suiteName: String
        private var jon: GraphOwnerIdentity?
        private var northwind: GraphOwnerIdentity?
        private var kickoff: String?

        init(scene: GraphFixtures.Scene) {
            self.scene = scene
            support = FileManager.default.temporaryDirectory.appending(
                path: "halo-graph-fixture-\(UUID().uuidString)", directoryHint: .isDirectory)
            store = LocalStore(
                root: StoreLocation.root(applicationSupport: support, bundleIdentifier: "io.github.camkeith.halo.dev"),
                keys: MemoryKeyStore())
            suiteName = "io.github.camkeith.halo.graph-fixtures.\(UUID().uuidString)"
            defaults = UserDefaults(suiteName: suiteName)!
            model = LibraryWindowModel(
                store: store, registry: LibraryFixtures.shipping, defaults: defaults,
                calendar: LibraryFixtures.calendar)
            controller = MainWindowController(
                model: model, graphStore: store,
                graphAdmission: GraphCanvasAdmission(gate: NotesWorkGate(), resources: resources))
            controller.window.setFrameAutosaveName("")
            controller.window.setContentSize(
                NSSize(width: HaloTokens.Layout.mainWindowWidthIdeal, height: HaloTokens.Layout.mainWindowHeightIdeal))
        }

        func remove() {
            controller.window.close()
            try? FileManager.default.removeItem(at: support)
            defaults.removePersistentDomain(forName: suiteName)
        }

        func prepare() async throws {
            GraphCanvasView.fixtureContrast = scene == .webContrast || scene == .strataContrast
            GraphSectionModel.fixtureFailingStore = scene == .failed ? store : nil
            if scene == .locked {
                // The library's key could not be read, so nothing of it was opened.
                model.storeOpenFailed()
            } else {
                await store.setNoteIndexer(NoteIndexAdapter())
                try await store.open()
                try await seed()
                try await readNames()
                await model.storeOpened()
            }
            model.state.fixedNow = GraphFixtures.now
            model.state.footer = LibraryFooter(modelName: "Parakeet Ultra")
            switch scene {
            case .people, .newPeople, .companies: model.state.select(.section(.people))
            case .person, .newPerson, .merge, .forget, .split, .personInspector:
                if let jon { model.state.open(.graphIdentity(jon.id)) }
            case .company: if let northwind { model.state.open(.graphIdentity(northwind.id)) }
            case .inbox, .emptyInbox: model.state.select(.section(.inbox))
            case .localHub:
                if let kickoff {
                    let focus = GraphFocus.note(kickoff)
                    model.state.open(focus.origin)
                    model.state.open(
                        .localGraph(LocalGraphRoute(focus: focus, time: .during(nil), followsLens: true)))
                }
            default:
                GraphWindowSettings.latest?.layoutChosen = scene.showsRows
                model.state.select(.section(.graph))
            }
            // The page reads its first rows, and the canvas settles.
            try await Task.sleep(for: .seconds(1.5))
            try press()
            try await Task.sleep(for: .seconds(scene.showsWeb || scene == .personInspector ? 2 : 1))
        }

        /// Reaches the scene through the same controls a person uses.
        private func press() throws {
            switch scene {
            case .companies: try select(segment: "Companies")
            case .web, .webContrast, .hubs: GraphWindowSettings.latest?.layout = .web
            case .hiddenHubs:
                GraphWindowSettings.latest?.layout = .web
                GraphWindowSettings.latest?.hideHubs = true
            case .personInspector: GraphOwnerIdentityView.fixtureAction?(.graph)
            case .list: GraphWindowSettings.latest?.showsCanvas = false
            case .asOf:
                GraphWindowSettings.latest?.layout = .web
                GraphWindowSettings.latest?.asOf = NoteFixtures.local(day: 3, hour: 18, minute: 0)
            case .merge: GraphOwnerIdentityView.fixtureAction?(.merge)
            case .forget: GraphOwnerIdentityView.fixtureAction?(.forget)
            case .split: GraphOwnerIdentityView.fixtureAction?(.split)
            default: break
            }
        }

        private func select(segment title: String) throws {
            func controls(in view: NSView) -> [NSSegmentedControl] {
                (view as? NSSegmentedControl).map { [$0] } ?? view.subviews.flatMap(controls)
            }
            for control in controller.window.contentView.map(controls) ?? [] {
                for index in 0..<control.segmentCount where control.label(forSegment: index) == title {
                    control.selectedSegment = index
                    control.sendAction(control.action, to: control.target)
                    return
                }
            }
            throw NoteFixtureError.missingControl
        }

        // MARK: The library

        private func seed() async throws {
            if scene.isDense { return try await seedDense() }
            let at: (Int, Int, Int) -> Date = { [scene] day, hour, minute in
                let date = NoteFixtures.local(day: day, hour: hour, minute: minute)
                guard scene.showsRows, day < 4 else { return date }
                return LibraryFixtures.calendar.date(byAdding: .month, value: day - 4, to: date)!
            }
            if scene.isNewLibrary {
                try await meeting(
                    "Intro call",
                    ["Hi, this is Jon Rivera from Northwind.", "Good to meet you. Cameron Ortiz sends regards."],
                    at: at(7, 10, 0))
                return
            }
            if scene == .newPerson {
                jon = try await person("Jon Rivera", at: at(7, 9, 0))
                return
            }
            let jon = try await person("Jon Rivera", at: at(1, 9, 0))
            self.jon = jon
            let cameron = try await person("Cameron Ortiz", at: at(1, 9, 1))
            let northwind = try await company("Northwind", at: at(1, 9, 2))
            self.northwind = northwind
            let acme = try await company("Acme Robotics", at: at(1, 9, 3))
            _ = try await store.confirmGraphAlias("Jon", for: jon, at: at(1, 9, 5))
            _ = try await store.createWorksAt(person: jon, company: northwind, start: day(2025, 3, 3), at: at(1, 9, 6))
            _ = try await store.createWorksAt(
                person: cameron, company: northwind, start: day(2024, 9, 2), at: at(1, 9, 7))
            let record = try await person("J. Rivera", at: at(1, 9, 8))
            _ = try await store.mergeGraphIdentity(record, into: jon, at: at(1, 9, 9))
            if scene != .emptyInbox {
                let park = try await person("Jon Park", at: at(1, 9, 10))
                _ = try await person("Jon Park", at: at(1, 9, 11))
                _ = try await store.createWorksAt(
                    person: park, company: acme, start: day(2026, 1, 12), at: at(1, 9, 12))
            }
            try await note(
                "Northwind kickoff", "Jon Rivera runs the rollout. Cameron Ortiz owns support.", at: at(1, 10, 30))
            try await note("Pricing", "See [[Northwind kickoff]]. Jon asked for a yearly plan.", at: at(2, 15, 0))
            try await note("Robotics pilot", "Acme Robotics wants a pilot in March.", at: at(3, 11, 15))
            try await note("Q1 planning", "Build on [[Pricing]] and [[Robotics pilot]].", at: at(4, 9, 40))
            try await meeting(
                "Northwind weekly", ["Jon Rivera has the new dates.", "Cameron Ortiz will update the help page."],
                at: at(4, 14, 0))
            if scene == .emptyInbox { return }
            try await meeting(
                "Pilot review",
                ["Jon Park can join on Thursday.", "Cameron Blake from Globex will send the contract."],
                at: at(5, 13, 0))
            try await note("Contract", "Cameron Blake sent the Globex contract.", at: at(6, 16, 20))
        }

        /// Fifty-six notes about seven accounts, most of which link to the handbook and make it a hub. All but a few
        /// were last touched this month, so its row holds more than it draws.
        private func seedDense() async throws {
            let jon = try await person("Jon Rivera", at: NoteFixtures.local(day: 1, hour: 8, minute: 0))
            self.jon = jon
            try await note(
                "Team handbook", "Jon Rivera keeps this up to date.",
                at: LibraryFixtures.calendar.date(
                    byAdding: .month, value: -3, to: NoteFixtures.local(day: 1, hour: 9, minute: 0))!)
            for (title, body) in [("Offsite budget", "Rooms and travel."), ("Offsite", "See [[Offsite budget]].")] {
                try await note(
                    title, body,
                    at: LibraryFixtures.calendar.date(
                        byAdding: .month, value: -2, to: NoteFixtures.local(day: 2, hour: 10, minute: 0))!)
            }
            let accounts = ["Northwind", "Globex", "Acme", "Contoso", "Fabrikam", "Initech", "Umbrella"]
            let topics = [
                "kickoff", "pricing", "rollout", "support", "training", "security", "feedback", "renewal",
            ]
            for (row, topic) in topics.enumerated() {
                for (column, account) in accounts.enumerated() {
                    let index = row * accounts.count + column
                    var time = NoteFixtures.local(day: 1 + index % 6, hour: 9 + row, minute: column * 7)
                    if index < 10 { time = LibraryFixtures.calendar.date(byAdding: .month, value: -1, to: time)! }
                    var links = index % 4 == 3 ? [] : ["[[Team handbook]]"]
                    if row > 0 { links.append("[[\(account) \(topics[row - 1])]]") }
                    if index == 20 { links.append("Jon Rivera") }
                    let body = links.isEmpty ? "First call." : "See " + links.joined(separator: " and ") + "."
                    let id = try await note("\(account) \(topic)", body, at: time)
                    if index == 0 { kickoff = id }
                }
            }
        }

        private func person(_ name: String, at time: Date) async throws -> GraphOwnerIdentity {
            try await store.createGraphIdentity(kind: .person, displayName: name, at: time).identity
        }

        private func company(_ name: String, at time: Date) async throws -> GraphOwnerIdentity {
            try await store.createGraphIdentity(kind: .company, displayName: name, at: time).identity
        }

        @discardableResult
        private func note(_ title: String, _ body: String, at time: Date) async throws -> String {
            try await store.createNote(title: title, body: body, at: time)
        }

        private func meeting(_ title: String, _ lines: [String], at time: Date) async throws {
            let id = try await store.createMeeting(
                createdAt: time, title: title, sourceApp: "Zoom", inPerson: false, language: "en",
                calendarSeriesKey: nil, occurrenceDate: nil)
            try await store.setMeetingState(id: id, .processing)
            try await store.replaceSegments(
                meetingID: id, track: .others,
                with: lines.enumerated().map { .init(startMs: $0 * 4_000, endMs: $0 * 4_000 + 3_500, text: $1) },
                engine: "parakeet-ultra", ms: 5)
            try await store.markFinalDone(id: id)
        }

        private func day(_ year: Int, _ month: Int, _ day: Int) -> GraphRelationshipBound {
            let calendar = LibraryFixtures.calendar
            return GraphRelationshipBound(
                instant: calendar.date(from: DateComponents(year: year, month: month, day: day))!,
                zone: calendar.timeZone.identifier, precision: .day)
        }

        /// Runs the app's own background reader until every note and meeting is read.
        private func readNames() async throws {
            let names = GraphFixtures.names
            let indexer = GraphMentionAdapter { GraphFixtures.detect(names, in: $0) }
            let runner = RetrievalBackfillRunner(
                store: store, mayRun: { true }, shouldPause: { false }, graphNoteIndexer: indexer,
                graphMeetingIndexer: indexer, onError: { _ in })
            let task = Task { await runner.run() }
            defer { task.cancel() }
            for _ in 0..<500 {
                if try await !store.graphNamesPending() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw NoteFixtureError.timeout
        }
    }
#endif
