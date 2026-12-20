#if DEBUG
    import AppKit
    import HaloCore
    import HaloData
    import HaloUI
    import SwiftUI

    /// The Memory section for `make snapshots` and its tests: the live main window over its own temporary library
    /// (in-memory keys, removed when the run ends), with Memory offered whatever this build ships.
    @MainActor enum MemoryFixtures {
        enum Scene: CaseIterable {
            case empty, full, past, search, noMatch, limit, off, notPassed
            case detail, taken, inTrash, history
            case new, edit, end
            case forgetSimple, forget, forgetSearching, forgetShown, forgetAll, removeVersion
            case keepQuestion, trashNotice, forgetSource
        }

        static let now = NoteFixtures.now
        private static var fixtures: [ObjectIdentifier: MemoryFixture] = [:]

        static func window(_ scene: Scene) -> NSWindow {
            let fixture = MemoryFixture(scene: scene)
            fixtures[ObjectIdentifier(fixture.controller.window)] = fixture
            return fixture.controller.window
        }

        static func prepare(_ window: NSWindow) async throws {
            try await fixtures[ObjectIdentifier(window)]?.prepare()
        }

        static func removeStores() {
            for fixture in fixtures.values { fixture.remove() }
            fixtures = [:]
        }

        /// A step of the editor that only a press reaches.
        static func editor(_ step: MemorySaveStep?, title: String = "Edit Memory", isWrong: Bool? = nil) -> NSWindow {
            let words = "Jon sits on floor 4"
            return sheet(
                MemoryEditorSheet(
                    title: title, input: AskInput(words, origins: [AskInputSpan(0..<words.utf16.count, .typed)]),
                    caption: "Halo keeps the old sentence in this memory’s history.", kind: .fact, step: step,
                    isWrong: isWrong,
                    save: { _, _ in .saved }, close: {}))
        }

        /// A dictation that is still being saved, so the box cannot be ticked.
        static func forgetWhileSaving() -> NSWindow {
            sheet(
                MemoryForgetSheet(
                    state: MemoryForgetState(
                        title: "Forget “Jon leads the Harbor project”?",
                        goes: [.init("The whole message where you said it, in every copy of the chat.")],
                        boxes: [
                            .init(
                                .dictations, title: "The dictation where you said it, with its audio.",
                                blocked: MemoryForgetModel.saving(1))
                        ],
                        stays: [.init("The dictation you don’t tick. Halo may answer from it.")],
                        end:
                            "This can’t be undone. Earlier backups, exports and answers in other words can still hold it.",
                        problem: "Not forgotten. Try again."),
                    chosen: .constant([]), open: { _ in }, cancel: {}, confirm: {}))
        }

        private static func sheet(_ view: some View) -> NSWindow {
            let host = NSHostingView(rootView: view)
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled, .closable],
                backing: .buffered, defer: false)
            window.title = "Halo"
            window.contentView = host
            return window
        }
    }

    @MainActor final class MemoryFixture {
        let scene: MemoryFixtures.Scene
        let controller: MainWindowController
        let store: LocalStore
        let library: LibraryWindowModel
        private(set) var memories: MemoryModel!
        private(set) var toasts: [NoticeCenter.FeatureToast] = []
        private(set) var ids: [String: String] = [:]
        var use = MemoryModel.Use.on
        private let support: URL
        private let defaults: UserDefaults
        private let suiteName: String

        init(scene: MemoryFixtures.Scene) {
            self.scene = scene
            support = FileManager.default.temporaryDirectory.appending(
                path: "halo-memory-fixture-\(UUID().uuidString)", directoryHint: .isDirectory)
            store = LocalStore(
                root: StoreLocation.root(applicationSupport: support, bundleIdentifier: "io.github.camkeith.halo.dev"),
                keys: MemoryKeyStore())
            suiteName = "io.github.camkeith.halo.memory-fixtures.\(UUID().uuidString)"
            defaults = UserDefaults(suiteName: suiteName)!
            library = LibraryWindowModel(
                store: store,
                registry: LibrarySectionRegistry(shipped: LibraryFixtures.shipping.shipped.union([.memory])),
                defaults: defaults, calendar: LibraryFixtures.calendar, currentDate: { MemoryFixtures.now })
            var make: (@MainActor () -> MemoryModel?)?
            controller = MainWindowController(model: library, memory: { make?() })
            controller.window.setFrameAutosaveName("")
            controller.window.setContentSize(
                NSSize(width: HaloTokens.Layout.mainWindowWidthIdeal, height: HaloTokens.Layout.mainWindowHeightIdeal))
            memories = MemoryModel(
                store: store, library: library,
                host: .init(
                    use: { [weak self] in self?.use ?? .on }, turnOn: { [weak self] in self?.use = .on },
                    post: { [weak self] in self?.toasts.append($0) },
                    forget: { [store, library] question, chosen in
                        try await store.forgetMemory(question, choices: chosen) {
                            library.memoryForgotten(in: $0.chatIDs)
                        }
                    },
                    present: { [weak self] in self?.controller.presentMemorySheet($0) ?? false }))
            make = { [weak self] in self?.memories }
        }

        func remove() {
            if let sheet = controller.window.attachedSheet { controller.window.endSheet(sheet) }
            controller.window.close()
            try? FileManager.default.removeItem(at: support)
            defaults.removePersistentDomain(forName: suiteName)
        }

        func prepare() async throws {
            await store.setNoteIndexer(NoteIndexAdapter())
            try await store.open()
            if scene != .empty { try await seed() }
            if scene == .forgetSource { try await importNote() }
            switch scene {
            case .off: use = .off
            case .notPassed: use = .modelNotPassed
            case .past: memories.showsPast = true
            case .limit: try await fill()
            default: break
            }
            await library.storeOpened()
            library.state.fixedNow = MemoryFixtures.now
            library.state.footer = LibraryFooter(modelName: "Parakeet Ultra")
            library.state.select(.section(.memory))
            memories.open()
            let start = ContinuousClock.now
            while memories.load != .ready, start.duration(to: .now) < .seconds(10) {
                try await Task.sleep(for: .milliseconds(20))
            }
            controller.window.makeKeyAndOrderFront(nil)
            try await press()
            try await Task.sleep(for: .seconds(1))
        }

        private func press() async throws {
            func id(_ name: String) -> String { ids[name] ?? "" }
            switch scene {
            case .search: library.state.lens.query = "harbor"
            case .noMatch: library.state.lens.query = "greenhouse"
            case .detail: library.state.open(.memory(id("harbor")))
            case .taken: library.state.open(.memory(id("launch")))
            case .inTrash: library.state.open(.memory(id("venue")))
            case .history: library.state.open(.memory(id("floor")))
            case .new: memories.newMemory()
            case .edit: memories.edit(id("floor"))
            case .end: memories.end(id("harbor"))
            case .forgetSimple: try await present(id("boston"))
            case .forget: try await present(id("harbor"))
            case .forgetSearching:
                controller.presentMemorySheet { close in
                    AnyView(
                        MemoryForgetSearchRoot(
                            search: MemoryForgetSearch {
                                try await Task.sleep(for: .seconds(3_600))
                                throw CancellationError()
                            }, close: close))
                }
            case .forgetShown: try await present(id("harbor"), shown: true)
            case .forgetAll: try await present(nil)
            case .removeVersion:
                let history = try await store.memoryHistory(id: id("floor"))
                try await present(id("floor"), version: history.first { $0.words == "Jon sits on floor 2" }?.id)
            case .keepQuestion:
                library.state.select(.section(.notes))
                library.state.alert = .deleteImmediately(rowIDs: [LibraryWindowState.rowID(.note, id("launch-note"))])
            case .trashNotice:
                library.state.select(.section(.notes))
                library.makeActions().moveToTrash([LibraryWindowState.rowID(.note, id("launch-note"))])
            case .forgetSource:
                guard let preview = try await store.vaultForgetPreview(sourceID: "source") else { return }
                controller.presentMemorySheet { [store] close in
                    AnyView(
                        VaultForgetSheet(
                            preview: preview, store: store, offersMemory: true, forgotten: { _, _ in }, close: close))
                }
            case .empty, .full, .past, .limit, .off, .notPassed: break
            }
        }

        private func present(_ id: String?, version: String? = nil, shown: Bool = false) async throws {
            let model = try await MemoryForgetModel(id: id, version: version, memories: memories)
            // Everything ticked and open.
            if shown { model.chosen = Set(model.state.boxes.map(\.choice)) }
            let lines = shown ? Set(model.state.stays.map(\.text) + model.state.boxes.map(\.title)) : []
            controller.presentMemorySheet { close in
                AnyView(MemoryForgetRoot(model: model, shown: lines, close: close))
            }
        }

        // MARK: The library

        private func at(_ month: Int, _ day: Int) -> Date {
            LibraryFixtures.calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 11))!
        }

        private func typed(_ words: String, _ kind: MemoryKind = .fact, at time: Date) async throws -> String {
            let saved = try await store.saveMemory(
                words, kind: kind, from: .typed([AskInputSpan(0..<words.utf16.count, .typed)]), confirmed: true,
                at: time)
            guard case .saved(let id, _) = saved else { throw NoteFixtureError.missingControl }
            return id
        }

        private func taken(_ words: String, from item: MemoryItem, at time: Date) async throws -> String {
            let saved = try await store.saveMemory(
                words, kind: .fact, from: .taken(item, edited: nil), confirmed: true, at: time)
            guard case .saved(let id, _) = saved else { throw NoteFixtureError.missingControl }
            return id
        }

        private func call(_ title: String, _ lines: [String], at time: Date) async throws -> String {
            let id = try await store.createMeeting(
                createdAt: time, title: title, sourceApp: "Zoom", inPerson: false, language: "en",
                calendarSeriesKey: nil, occurrenceDate: nil)
            try await store.setMeetingState(id: id, .processing)
            try await store.replaceSegments(
                meetingID: id, track: .others,
                with: lines.enumerated().map { .init(startMs: $0 * 4_000, endMs: $0 * 4_000 + 3_500, text: $1) },
                engine: "parakeet-ultra", ms: 5)
            try await store.markFinalDone(id: id)
            return id
        }

        private func seed() async throws {
            let ended = try await typed("The office closes at 6", at: at(9, 1))
            let closing = try await store.memories().first { $0.memoryID == ended }
            _ = try await store.endMemory(version: closing?.id ?? "", on: MemoryDate(at(10, 20)), at: at(10, 20))
            ids["boston"] = try await typed("I live in Boston since March 2024", at: at(10, 2))
            ids["short"] = try await typed("Keep answers short", .preference, at: at(10, 5))
            ids["dates"] = try await typed("Write dates as day, then month", .preference, at: at(10, 6))

            let venue = try await call(
                "Venue call", ["The venue holds 80 people.", "Doors open at nine."], at: at(11, 3))
            ids["venue-call"] = venue
            let line = try await store.meetingSegments(id: venue).first
            ids["venue"] = try await taken(
                "The venue holds 80 people.", from: MemoryItem(.meeting, id: venue, blockID: line?.id), at: at(11, 3))

            let floor = try await typed("Jon sits on floor 2", at: at(11, 4))
            ids["floor"] = floor
            func version(_ id: String) async throws -> String {
                try await store.memories().first { $0.memoryID == id }?.id ?? ""
            }
            let launch = try await store.createNote(
                title: "Launch plan", body: "The launch is on January 15.", at: at(11, 10))
            ids["launch-note"] = launch
            ids["launch"] = try await taken(
                "The launch is on January 15.", from: MemoryItem(.note, id: launch), at: at(11, 10))

            let harbor = "Jon leads the Harbor project"
            let spoken = "Remember that \(harbor). The Harbor demo is on Thursday."
            let dictation = try await store.insertDictation(
                rawText: spoken, cleanedText: nil, bundleID: nil, createdAt: at(11, 12))
            let words = (spoken as NSString).range(of: harbor)
            let crew = AskDraftAttachment(
                data: Data("Crew of five".utf8), kind: "text", extractedText: "Crew of five", lineCount: 1)
            let thread = AskThread.start(
                text: spoken, origins: [AskInputSpan(0..<spoken.utf16.count, .dictated, dictationID: dictation)],
                attachments: [AskAttachmentRef(blobHash: crew.hash, name: "Crew.txt")],
                lookIn: AskScope(shipped: [.dictations]), at: at(11, 12))
            guard let sent = thread.selectedPath().first else { return }
            try await store.createConversation(id: thread.id, firstVersion: sent, attachments: [crew], at: at(11, 12))
            let saved = try await store.saveMemory(
                harbor, kind: .fact,
                from: .asked(versionID: sent.id, range: words.location..<NSMaxRange(words)), confirmed: true,
                at: at(11, 12))
            guard case .saved(let id, _) = saved else { throw NoteFixtureError.missingControl }
            ids["harbor"] = id
            _ = try await taken(
                "The Harbor demo is on Thursday.", from: MemoryItem(.dictation, id: dictation), at: at(11, 12))
            _ = try await typed("Jon leads the Harbor project until spring", at: at(11, 14))

            let question = AskThread.start(
                text: "Who leads Harbor?", attachments: [], lookIn: AskScope(shipped: []), at: at(11, 15))
            guard let asked = question.selectedPath().first else { return }
            try await store.createConversation(id: question.id, firstVersion: asked, attachments: [], at: at(11, 15))
            let reply = try await store.beginReply(versionID: asked.id, at: at(11, 15))
            try await store.registerAskMeetingInputs(
                replyID: reply, sources: [], previousReplies: [], memories: [version(id)])
            try await store.finishReply(
                id: reply, state: .done, text: "Jon leads it.", modelID: "fixture", durationMs: 900, sources: [],
                at: at(11, 15))

            _ = try await store.createNote(
                title: "Harbor notes", body: "\(harbor). The budget is open.", at: at(11, 16))
            let crewNote = try await store.createNote(title: "Harbor crew", body: "\(harbor).", at: at(11, 16))
            _ = try await store.nameNoteVersion(id: crewNote, name: "First crew", at: at(11, 16))
            try await edit(crewNote, to: "Five people work on it.")
            _ = try await call("Harbor weekly", ["\(harbor) until spring."], at: at(11, 17))
            let old = try await store.createNote(title: "Old Harbor list", body: "\(harbor).", at: at(11, 18))
            _ = try await store.trashNote(id: old, at: at(11, 19))

            let talk = try await store.createNote(
                title: "Harbor talk", body: "Jon said who leads the project at Harbor.", at: at(11, 18))
            try await edit(talk, to: "The talk is in May.")

            let marks = [AskInputSpan(0..<19, .typed)]
            _ = try await store.correctMemory(
                version: version(floor), to: "Jon sits on floor 3", marks: marks, at: at(11, 5))
            _ = try await store.changeMemory(
                version: version(floor), to: "Jon sits on floor 4", marks: marks, on: MemoryDate(at(11, 20)),
                at: at(11, 21))
            // Only these two show what a changed note and a call in Trash do.
            if scene == .taken || scene == .full {
                try await edit(launch, to: "The launch moved to February.")
            }
            _ = try await store.trashMeeting(id: venue, at: at(12, 1))
        }

        private func importNote() async throws {
            try await store.beginVaultImport(sourceID: "source", at: at(11, 23))
            let words = "The harbor gate opens at seven."
            try await store.importVaultNote(
                VaultImportNote(
                    sourceID: "source", entryID: "Gate.md", noteID: "gate", title: "Gate", body: words, folders: [],
                    clipping: false, occurrences: []), at: at(11, 23))
            try await store.finishVaultImport(sourceID: "source")
            ids["gate"] = try await taken(words, from: MemoryItem(.note, id: "gate"), at: at(11, 24))
        }

        private func edit(_ note: String, to body: String) async throws {
            guard let saved = try await store.noteRecord(id: note) else { return }
            _ = try await store.saveNote(
                id: note, base: NoteBase(versionID: saved.versionID, title: saved.title), body: body, runs: nil,
                at: at(11, 25))
        }

        private func fill() async throws {
            let open = try await store.memories().count
            for number in open..<MemoryLimits.open { _ = try await typed("Desk \(number) is taken", at: at(11, 22)) }
        }
    }
#endif
