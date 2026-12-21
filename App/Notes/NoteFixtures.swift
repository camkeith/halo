#if DEBUG
    import AppKit
    import HaloCore
    import HaloData
    import HaloNotes
    import HaloPlatform
    import HaloUI
    import PDFKit

    /// Fixed note windows for `make snapshots` (add-notes-editor D25). Each window is the live main window over its
    /// own temporary library (in-memory keys, removed when the run ends) seeded with the fixed notes below at fixed
    /// instants, so the editor, the Reading view, the inspector, popovers, menus, sheets and confirmations are the
    /// real ones. Images and the PDF are drawn in code. Nothing reads the user's library or makes a network request:
    /// the link opener's loads and opens do nothing, and its questions are never answered.
    @MainActor enum NoteFixtures {
        enum Scene {
            case source, reading, properties, links, outline, historyDiff, asOf, asOfBefore, saveVersion
            case linkPopover, mentionPopover, tagPopover, headingPopover, blockPopover, slashMenu, formatMenu
            case templates, templateChooser, insertTemplate, today, dictateRest, dictateListening, titleTaken
            case propertyTypeMenu, refusedType, refusedSize, embedSelf, pdfSheet, remoteConfirm, remoteLoadAllConfirm
            case remoteOffline
            case schemeConfirm, removeHistoryConfirm
            case insert, insertSearch, insertEmpty, moreMenu
            // add-notes-live-editing task 1.10.
            case insertMenu, contextInsert, turnInto, insertBlocks
            case blockPlus, blockPlusForeign, tableSize, calloutType, codeLanguage, linkEditor, linkEditorNote
            case dateInsert
        }

        /// Monday 7 December 2026, 14:20 in Los Angeles, the library fixtures' time zone.
        static let now = LibraryFixtures.calendar.date(
            from: DateComponents(year: 2026, month: 12, day: 7, hour: 14, minute: 20))!

        private static var fixtures: [ObjectIdentifier: Fixture] = [:]

        static func window(_ scene: Scene) -> NSWindow {
            let fixture = Fixture(scene: scene)
            fixtures[ObjectIdentifier(fixture.window)] = fixture
            return fixture.window
        }

        /// Seeds the window's library, opens its note and brings it to the scene, once the window shows.
        static func prepare(_ window: NSWindow) async throws {
            try await fixtures[ObjectIdentifier(window)]?.prepare()
        }

        /// Closes the menu or sheet a scene opened, after the capture. A pending alert sheet keeps the next one from
        /// showing, and ordering a window out while its sheet still animates away fails the next capture
        /// (SCStreamError -3811), so the sheet ends and has time to go first.
        static func finish(_ window: NSWindow) async throws {
            fixtures[ObjectIdentifier(window)]?.finish()
            guard let sheet = window.attachedSheet else { return }
            window.endSheet(sheet)
            try await Task.sleep(for: .seconds(0.5))
        }

        /// The scene's step once its window shows: the "+" follows a pointer and the choosers open as popovers, which
        /// need the window on screen. The returned cleanup closes what it opened.
        static func afterShow(_ window: NSWindow) async throws -> @MainActor () -> Void {
            let fixture = fixtures[ObjectIdentifier(window)]
            try await fixture?.afterShow()
            return { fixture?.finish() }
        }

        /// Removes every temporary library the run made.
        static func removeStores() {
            for fixture in fixtures.values { fixture.remove() }
            fixtures = [:]
        }

        /// A local instant in December 2026.
        static func local(day: Int, hour: Int, minute: Int) -> Date {
            LibraryFixtures.calendar.date(
                from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
        }
    }

    enum NoteFixtureError: Error {
        case timeout
        case missingNote
        case missingControl
    }

    /// One snapshot window and the temporary library behind it.
    @MainActor private final class Fixture {
        let scene: NoteFixtures.Scene
        let support: URL
        let store: LocalStore
        let defaults: UserDefaults
        let settings: NotesSettings
        let coordinator: NotesCoordinator
        let model: LibraryWindowModel
        let context: NoteViewContext
        let controller: MainWindowController
        private let suiteName: String
        private var listening = false
        private var menu: NSMenu?
        private var ids: [String: String] = [:]
        private var host: NoteEditorHost?

        var window: NSWindow { controller.window }

        init(scene: NoteFixtures.Scene) {
            self.scene = scene
            support = FileManager.default.temporaryDirectory.appending(
                path: "halo-note-fixture-\(UUID().uuidString)", directoryHint: .isDirectory)
            store = LocalStore(
                root: StoreLocation.root(applicationSupport: support, bundleIdentifier: "io.github.camkeith.halo.dev"),
                keys: MemoryKeyStore())
            suiteName = "io.github.camkeith.halo.note-fixtures.\(UUID().uuidString)"
            defaults = UserDefaults(suiteName: suiteName)!
            settings = NotesSettings(defaults: defaults, history: DictationHistorySettings(defaults: defaults))
            let calendar = LibraryFixtures.calendar
            coordinator = NotesCoordinator(
                store: store, settings: settings, gate: NotesWorkGate(),
                days: DailyNoteCalendar(calendar: calendar, locale: Locale(identifier: "en_US")),
                now: { NoteFixtures.now })
            model = LibraryWindowModel(store: store, registry: .shipping, defaults: defaults, calendar: calendar)
            let attachments = NoteAttachments(store: store) { [coordinator] view in
                coordinator.session(for: view)?.noteID
            }
            // The live opener's questions, as sheets on this window; every load and open does nothing.
            let box = WindowBox()
            var links = LinkOpener.live(loader: RemoteImageLoader(), window: { box.window })
            links.openInBrowser = { _ in }
            links.openInMail = { _ in }
            links.openOutside = { _ in }
            links.loadImage = { _ in nil }
            links.isOffline = { [scene] in scene == .remoteOffline }
            context = NoteViewContext(
                coordinator: coordinator, readingStyle: ReadingStyle(defaults: defaults),
                paste: NotePasteSupport(settings: settings, attachments: attachments), links: links)
            controller = MainWindowController(model: model, notes: { [context] in context })
            box.window = controller.window
            wire()
        }

        private func wire() {
            let model = self.model
            context.clock = {
                NoteClock(
                    now: NoteFixtures.now, calendar: LibraryFixtures.calendar, locale: Locale(identifier: "en_US"),
                    timeZone: LibraryFixtures.calendar.timeZone)
            }
            context.openNote = { id in model.state.open(.item(.note, id)) }
            context.isOpenInWindow = { id in model.state.path.contains(.item(.note, id)) }
            context.notes = {
                model.state.snapshot.notes.map { NoteCandidate(title: $0.title) }
            }
            context.tags = { model.state.snapshot.tags.map(\.path) }
            context.dictation = NoteDictation(
                isReady: { true }, isListening: { [weak self] in self?.listening ?? false }, level: { -14 },
                toggle: { [weak self] in self?.listening.toggle() })
            coordinator.undoManager = { [weak window = controller.window] in window?.undoManager }
            coordinator.notesChanged = { Task { await model.reload() } }
            model.attachNotes(context)
            // The ideal size every run, never a saved frame.
            window.setFrameAutosaveName("")
            window.setContentSize(
                NSSize(width: HaloTokens.Layout.mainWindowWidthIdeal, height: HaloTokens.Layout.mainWindowHeightIdeal))
        }

        func remove() {
            try? FileManager.default.removeItem(at: support)
            defaults.removePersistentDomain(forName: suiteName)
        }

        /// Indexes the fixture notes with one shared direction, so the Links tab has Related notes to show.
        private func relate(_ host: NoteEditorHost) async throws {
            let embedder = FixtureEmbedder()
            try await store.useSemanticSpace(embedder.space)
            let words = RetrievalBackfillRunner(
                store: store, mayRun: { true }, shouldPause: { false }, onError: { _ in })
            let first = Task { await words.run() }
            defer { first.cancel() }
            var total = 0
            for _ in 0..<40 {
                try await Task.sleep(for: .milliseconds(100))
                let now = try await store.semanticProgress().total
                if now > 0, now == total { break }
                total = now
            }
            let meaning = RetrievalBackfillRunner(
                store: store, embedder: embedder, mayRun: { true }, shouldPause: { false }, onError: { _ in })
            let second = Task { await meaning.run() }
            defer { second.cancel() }
            for _ in 0..<40 where host.inspector.links.related.isEmpty {
                try await Task.sleep(for: .milliseconds(100))
                await host.refresh()
            }
        }

        private struct FixtureEmbedder: PassageEmbedder {
            let space = EmbeddingSpace(modelID: "fixture", revision: "1", dimensions: 2, scheme: 1, floor: 0)

            /// Longer passages turn slightly away, which fixes the order.
            func embed(_ texts: [String], purpose: EmbeddingPurpose) async throws -> [[Float]] {
                texts.map { [1, Float($0.count) / 4_000] }
            }
        }

        /// Closes the scene's menu.
        func finish() {
            menu?.cancelTrackingWithoutAnimation()
            menu = nil
        }

        // MARK: Scenes

        func prepare() async throws {
            await store.setNoteIndexer(NoteIndexAdapter())
            try await store.open()
            try await seed()
            await model.storeOpened()
            model.state.fixedNow = NoteFixtures.now
            // The library fixtures' installed model, so the footer reads as a set-up Mac.
            model.state.footer = LibraryFooter(modelName: "Parakeet Ultra")
            model.state.select(.section(.notes))
            let host = try await open(noteTitle)
            self.host = host
            switch scene {
            case .source, .dictateRest:
                break
            case .reading:
                host.showReading()
                try await wait { host.editor.documentView === host.editor.readingView }
                // The source scene shows the top; this one shows the embeds, the remote image and the footnote.
                host.editor.readingView.scrollToEndOfDocument(nil)
            case .properties:
                host.inspectorTab = .properties
            case .links:
                host.mentionsExpanded = true
                host.inspectorTab = .links
                try await wait { !host.inspector.links.mentions.isEmpty }
                try await relate(host)
            case .outline:
                host.inspectorTab = .outline
            case .historyDiff:
                host.inspectorTab = .history
                try await wait { !host.inspector.history.rows.isEmpty }
                host.selectVersion(host.inspector.history.rows[0].id)
                try await wait { host.diff != nil }
            case .asOf:
                host.inspectorTab = .history
                await host.openAsOf(NoteFixtures.local(day: 4, hour: 18, minute: 0))
            case .asOfBefore:
                host.inspectorTab = .history
                await host.openAsOf(NoteFixtures.local(day: 1, hour: 9, minute: 0))
            case .saveVersion:
                host.savingVersion = true
            case .insert, .insertSearch, .insertEmpty:
                host.showInsert()
                guard let picker = host.insertPicker else { throw NoteFixtureError.missingControl }
                if scene != .insert { picker.query = scene == .insertSearch ? "budget" : "zeppelin" }
                await picker.reload()
            case .moreMenu:
                try await popUpMoreMenu()
            case .removeHistoryConfirm:
                host.inspectorTab = .history
                try await wait { host.inspector.history.rows.count > 1 }
                host.confirmingRemoveHistory = true
            case .linkPopover:
                type("Next: [[Q", in: host)
            case .mentionPopover:
                type("Ask @Pri", in: host)
            case .tagPopover:
                type("Filed under #pro", in: host)
            case .headingPopover:
                try await warmCompletion(title: "Offsite agenda")
                type("Dates are in [[Offsite agenda#", in: host)
            case .blockPopover:
                try await warmCompletion(title: "Q1 planning")
                type("As agreed in [[Q1 planning#^", in: host)
            case .slashMenu:
                type("/", in: host)
            case .formatMenu:
                try popUpFormatMenu(over: "customer", in: host)
            case .templates:
                controller.presentTemplates(.manage)
            case .templateChooser:
                controller.presentTemplates(.newNote)
            case .insertTemplate:
                controller.presentTemplates(.insert)
            case .today:
                break
            case .dictateListening:
                host.dictate()
            case .titleTaken:
                await host.rename(to: "Weekly review")
            case .propertyTypeMenu:
                host.inspectorTab = .properties
                try await popUpTypeMenu(in: host)
            case .refusedType:
                context.paste.attachments.caption = NoteAttachments.typeRefusal
            case .refusedSize:
                context.paste.attachments.caption = NoteAttachments.sizeRefusal
            case .embedSelf:
                host.showReading()
                try await wait { host.editor.documentView === host.editor.readingView }
            case .pdfSheet:
                host.showReading()
                try await wait { host.editor.documentView === host.editor.readingView }
                guard let data = try await store.attachmentData(name: "Venue agreement.pdf")?.data,
                    let document = PDFDocument(data: data)
                else { throw NoteFixtureError.missingNote }
                PDFSheet(document: document, name: "Venue agreement.pdf", policy: LinkPolicy(opener: context.links))
                    .present(on: window)
            case .remoteConfirm:
                host.showReading()
                let image = RemoteImage(url: URL(string: "https://cdn.example.com/q1/usage.png")!, isTainted: true)
                Task { _ = await LinkPolicy(opener: context.links).load(image) }
            case .remoteLoadAllConfirm:
                host.showReading()
                let images = [
                    RemoteImage(url: URL(string: "https://cdn.example.com/q1/usage.png")!, isTainted: true),
                    RemoteImage(url: URL(string: "https://images.example.org/venue.jpg")!, isTainted: false),
                ]
                Task { _ = await LinkPolicy(opener: context.links).loadAll(images) }
            case .schemeConfirm:
                LinkPolicy(opener: context.links).open(URL(filePath: "/Users/Shared/Budget 2027.numbers"))
            case .insertMenu:
                let view = try caret(atEndOf: NoteFixtureText.goalsEnd, in: host)
                popUp(MainMenu.insertMenu(), at: point(at: view.selectedRange(), in: view), in: view)
            case .contextInsert, .turnInto:
                let view = try caret(atEndOf: NoteFixtureText.goalsEnd, in: host)
                let at = point(at: view.selectedRange(), in: view)
                let menu = try contextMenu(at: at, in: view)
                if scene == .contextInsert {
                    popUp(menu, at: at, in: view)
                } else {
                    // The submenu as it opens beside its item.
                    guard let item = menu.items.first(where: { $0.title == "Turn Into" }), let turn = item.submenu
                    else { throw NoteFixtureError.missingControl }
                    item.submenu = nil
                    popUp(turn, at: at, in: view)
                }
            case .insertBlocks:
                host.showInsert()
                guard let picker = host.insertPicker else { throw NoteFixtureError.missingControl }
                picker.query = "list"
                await picker.reload()
            case .blockPlus, .blockPlusForeign, .tableSize, .calloutType, .codeLanguage, .dateInsert:
                _ = try caret(atEndOf: NoteFixtureText.goalsEnd, in: host)
            case .linkEditor, .linkEditorNote:
                break
            case .remoteOffline:
                // Load pressed while Offline is on (merge decision M4): the placeholder says why nothing loaded.
                host.showReading()
                try await wait { host.editor.documentView === host.editor.readingView }
                host.editor.readingView.scrollToEndOfDocument(nil)
                try await wait { host.editor.renderer.remoteImages != nil }
                await host.editor.renderer.remoteImages?.load(0)
            }
        }

        /// The step after the window shows (`NoteFixtures.afterShow`).
        func afterShow() async throws {
            guard let host else { throw NoteFixtureError.missingNote }
            let view = host.editor.sourceView
            window.makeFirstResponder(view)
            switch scene {
            case .blockPlus:
                let button = try hoverPlus(beside: "Goals for the quarter", in: view)
                try await openMenu { button.performClick(nil) }
            case .blockPlusForeign:
                // The pasted customer quote is from outside Halo: its margin rule with the "+" beside it.
                _ = try hoverPlus(beside: "From the Northwind call", in: view)
            case .tableSize:
                view.insertComponent(.table, placement: .atCaret)
            case .calloutType:
                view.insertComponent(.callout, placement: .atCaret)
            case .codeLanguage:
                view.insertComponent(.codeBlock, placement: .atCaret)
            case .dateInsert:
                view.insertComponent(.date, placement: .atCaret)
            case .linkEditor:
                try select("the quarter", in: view)
                view.formatLink(nil)
            case .linkEditorNote:
                let range = try select("Weekly review", in: view)
                view.setSelectedRange(NSRange(location: range.location + 3, length: 0))
                view.editLink(nil)
            default:
                break
            }
        }

        /// The note the scene opens.
        private var noteTitle: String {
            switch scene {
            case .linkPopover, .mentionPopover, .tagPopover, .headingPopover, .blockPopover, .slashMenu:
                "Launch checklist"
            case .today: "2026-12-07"
            case .embedSelf: "Reading list"
            case .pdfSheet: "Offsite agenda"
            default: "Q1 planning"
            }
        }

        private func open(_ title: String) async throws -> NoteEditorHost {
            guard let id = ids[title] else { throw NoteFixtureError.missingNote }
            model.state.open(.item(.note, id))
            var found: NoteEditorHost?
            try await wait {
                found = self.context.shownHost(path: self.model.state.path)
                return found?.noteID == id
            }
            guard let host = found else { throw NoteFixtureError.missingNote }
            window.contentView?.layoutSubtreeIfNeeded()
            return host
        }

        /// Types `text` on a new last line, as keystrokes would, so completion opens as it does for a person.
        private func type(_ text: String, in host: NoteEditorHost) {
            let view = host.editor.sourceView
            window.makeFirstResponder(view)
            let end = (view.string as NSString).length
            view.setSelectedRange(NSRange(location: end, length: 0))
            view.insertText("\n", replacementRange: view.selectedRange())
            view.insertText(text, replacementRange: view.selectedRange())
            view.scrollRangeToVisible(view.selectedRange())
        }

        /// The caret at the end of the line holding `needle`, in Source, scrolled into view.
        private func caret(atEndOf needle: String, in host: NoteEditorHost) throws -> HaloTextView {
            let view = host.editor.sourceView
            window.makeFirstResponder(view)
            let text = view.string as NSString
            let found = text.range(of: needle)
            guard found.location != NSNotFound else { throw NoteFixtureError.missingControl }
            view.setSelectedRange(NSRange(location: NSMaxRange(found), length: 0))
            view.scrollRangeToVisible(view.selectedRange())
            window.contentView?.layoutSubtreeIfNeeded()
            return view
        }

        /// Selects `needle`'s first occurrence and returns its range.
        @discardableResult
        private func select(_ needle: String, in view: HaloTextView) throws -> NSRange {
            let range = (view.string as NSString).range(of: needle)
            guard range.location != NSNotFound else { throw NoteFixtureError.missingControl }
            view.setSelectedRange(range)
            view.scrollRangeToVisible(range)
            return range
        }

        /// The bottom left of `range`'s first line, in the view's coordinates.
        private func point(at range: NSRange, in view: HaloTextView) -> NSPoint {
            let screen = view.firstRect(forCharacterRange: range, actualRange: nil)
            return view.convert(window.convertPoint(fromScreen: NSPoint(x: screen.minX, y: screen.minY)), from: nil)
        }

        /// The text view's context menu for a right-click at `point`.
        private func contextMenu(at point: NSPoint, in view: HaloTextView) throws -> NSMenu {
            guard
                let event = NSEvent.mouseEvent(
                    with: .rightMouseDown, location: view.convert(point, to: nil), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: 1),
                let menu = view.menu(for: event)
            else { throw NoteFixtureError.missingControl }
            return menu
        }

        /// Moves the pointer, as an event, over the first line holding `needle`, so the "+" shows beside its block.
        private func hoverPlus(beside needle: String, in view: HaloTextView) throws -> NSButton {
            let range = (view.string as NSString).range(of: needle)
            guard range.location != NSNotFound else { throw NoteFixtureError.missingControl }
            view.scrollRangeToVisible(range)
            window.contentView?.layoutSubtreeIfNeeded()
            let screen = view.firstRect(
                forCharacterRange: NSRange(location: range.location, length: 0), actualRange: nil)
            guard
                let event = NSEvent.mouseEvent(
                    with: .mouseMoved,
                    location: window.convertPoint(fromScreen: NSPoint(x: screen.minX + 8, y: screen.midY)),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
            else { throw NoteFixtureError.missingControl }
            view.mouseMoved(with: event)
            guard
                let button = view.subviews.compactMap({ $0 as? NSButton }).first(where: {
                    !$0.isHidden && $0.accessibilityLabel() == "Insert block"
                })
            else { throw NoteFixtureError.missingControl }
            return button
        }

        /// Runs `open` from the run loop, as a click would, and keeps the menu it starts tracking for `finish`.
        private func openMenu(_ open: @escaping @MainActor () -> Void) async throws {
            let began = NotificationCenter.default.addObserver(
                forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil
            ) { [weak self] note in
                nonisolated(unsafe) let menu = note.object as? NSMenu
                MainActor.assumeIsolated { if self?.menu == nil { self?.menu = menu } }
            }
            defer { NotificationCenter.default.removeObserver(began) }
            RunLoop.main.perform(inModes: [.default]) { MainActor.assumeIsolated { open() } }
            try await wait { self.menu != nil }
        }

        /// Heading and block candidates come from the target note's parse, read on first use.
        private func warmCompletion(title: String) async throws {
            let source = context.completionSource()
            try await wait { !source.headings(title).isEmpty }
        }

        /// The Format menu over the selected word, where the selection is.
        private func popUpFormatMenu(over word: String, in host: NoteEditorHost) throws {
            let view = host.editor.sourceView
            window.makeFirstResponder(view)
            let range = (view.string as NSString).range(of: word)
            guard range.location != NSNotFound else { throw NoteFixtureError.missingControl }
            view.setSelectedRange(range)
            view.scrollRangeToVisible(range)
            let screen = view.firstRect(forCharacterRange: range, actualRange: nil)
            let point = view.convert(
                window.convertPoint(fromScreen: NSPoint(x: screen.minX, y: screen.minY)), from: nil)
            // Calendar owns the italic chord when that section is visible.
            popUp(MainMenu.formatMenu(italicKey: false), at: point, in: view)
        }

        /// The Properties panel's type menu for `due`, opened as a click opens it.
        private func popUpTypeMenu(in host: NoteEditorHost) async throws {
            var button: NSPopUpButton?
            try await wait {
                button = self.window.contentView.flatMap { Self.popUpButton(titled: "Date", in: $0) }
                return button != nil
            }
            guard let button, let menu = button.menu else { throw NoteFixtureError.missingControl }
            self.menu = menu
            // A run loop timer, not a task: the click tracks the menu until `finish`.
            button.perform(#selector(NSButton.performClick(_:)), with: nil, afterDelay: 0, inModes: [.default])
        }

        /// The toolbar's More menu, opened by a click sent to this window once it is key: taking activation would
        /// close a menu opened sooner. SwiftUI draws the button itself, so there is no `NSPopUpButton` to press.
        private func popUpMoreMenu() async throws {
            var item: NSToolbarItem?
            try await wait {
                item = self.window.toolbar?.items.first { $0.label == NoteModePicker.more }
                return item?.view?.window != nil
            }
            guard let view = item?.view else { throw NoteFixtureError.missingControl }
            Task { [weak self, window] in
                guard (try? await self?.wait { window.isKeyWindow }) != nil else { return }
                let opened = NotificationCenter.default.addObserver(
                    forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil
                ) { note in
                    nonisolated(unsafe) let menu = note.object as? NSMenu
                    MainActor.assumeIsolated { self?.menu = menu }
                }
                defer { NotificationCenter.default.removeObserver(opened) }
                let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    guard
                        let event = NSEvent.mouseEvent(
                            with: type, location: point, modifierFlags: [],
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                            context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                    else { return }
                    NSApp.postEvent(event, atStart: false)
                }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }

        private static func popUpButton(titled title: String, in view: NSView) -> NSPopUpButton? {
            if let button = view as? NSPopUpButton, button.titleOfSelectedItem == title || button.title == title {
                return button
            }
            return view.subviews.lazy.compactMap { popUpButton(titled: title, in: $0) }.first
        }

        /// Opens `menu` from the run loop rather than a task, so the snapshot's own tasks keep running while it
        /// tracks; `finish` closes it.
        private func popUp(_ menu: NSMenu, at point: NSPoint, in view: NSView) {
            self.menu = menu
            // A main-thread menu, handed to a block the main run loop runs.
            nonisolated(unsafe) let menu = menu
            RunLoop.main.perform(inModes: [.default]) {
                MainActor.assumeIsolated { _ = menu.popUp(positioning: nil, at: point, in: view) }
            }
        }

        private func wait(_ condition: @escaping @MainActor () async -> Bool) async throws {
            for _ in 0..<250 {
                if await condition() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw NoteFixtureError.timeout
        }

        // MARK: The library

        private func seed() async throws {
            let at = NoteFixtures.local
            try await note("Priya Shah", NoteFixtureText.person, at: at(1, 10, 0))
            try await note("Northwind call", NoteFixtureText.northwind, at: at(3, 15, 30))
            let offsite = try await note("Offsite agenda", NoteFixtureText.offsite, at: at(2, 11, 0))
            _ = try await store.addAttachment(
                noteID: offsite, name: "Venue agreement.pdf", contentType: "application/pdf",
                data: NoteFixtureArt.venuePDF(), taint: .thirdParty, at: at(2, 11, 5))
            try await note("Hiring rubric", NoteFixtureText.hiring, at: at(4, 10, 25))
            try await note("Daily", NoteFixtureText.dailyTemplate, template: true, at: at(1, 9, 0))
            try await note("Meeting", NoteFixtureText.meetingTemplate, template: true, at: at(1, 9, 5))
            try await note("1:1", NoteFixtureText.oneOnOneTemplate, template: true, at: at(1, 9, 10))
            settings.dailyTemplateID = ids["Daily"]
            _ = try await store.setPropertyType(name: "due", type: .date, at: at(3, 9, 0))

            // Q1 planning: three versions, the pasted customer quote from outside Halo, a chart drawn in code.
            let drafts = NoteFixtureText.planningDrafts
            let planning = try await note("Q1 planning", drafts[0], at: at(3, 9, 12))
            _ = try await store.addAttachment(
                noteID: planning, name: "Budget chart.png", contentType: "image/png", data: NoteFixtureArt.chartPNG(),
                taint: .firstParty, at: at(3, 9, 20))
            _ = try await store.commitNote(
                id: planning, title: "Q1 planning", body: drafts[1], author: .owner, runs: runs(drafts[1]),
                at: at(4, 16, 40))
            _ = try await store.commitNote(
                id: planning, title: "Q1 planning", body: drafts[2], author: .owner, runs: runs(drafts[2]),
                at: at(7, 11, 5))
            try await note("Weekly review", NoteFixtureText.weekly, at: at(4, 16, 30))
            try await note("Launch checklist", NoteFixtureText.launch, at: at(6, 9, 40))
            try await note("Reading list", NoteFixtureText.readingList, at: at(5, 20, 40))

            if [.insert, .insertSearch, .insertEmpty].contains(scene) {
                try await store.insertMeeting(title: "Q1 planning with Northwind", createdAt: at(3, 15, 0))
                try await store.insertMeeting(title: "Design weekly", createdAt: at(7, 10, 0))
                try await store.insertDictation(
                    rawText: "Move two of the Q4 budget seats to design before the review on Friday.",
                    cleanedText: nil, bundleID: nil, createdAt: at(7, 13, 12))
            }

            // Today: three dictations spoken with no text field, then the note opens.
            if scene == .today {
                for (text, hour, minute) in NoteFixtureText.todayDictations {
                    ids["2026-12-07"] = try await coordinator.appendToToday(
                        text: text, at: at(7, hour, minute))
                }
            }
        }

        /// The customer quote's UTF-16 span, from outside Halo.
        private func runs(_ body: String) -> [TaintRun] {
            let range = (body as NSString).range(of: NoteFixtureText.pastedQuote)
            guard range.location != NSNotFound else { return [] }
            return [TaintRun(start: range.location, end: NSMaxRange(range), label: .thirdParty)]
        }

        @discardableResult
        private func note(_ title: String, _ body: String, template: Bool = false, at time: Date) async throws
            -> String
        {
            let id = try await store.createNote(
                title: title, body: body, runs: runs(body), isTemplate: template, at: time)
            ids[title] = id
            return id
        }
    }

    /// The weak window a fixture's link questions present on, set once the window exists.
    @MainActor private final class WindowBox {
        weak var window: NSWindow?
    }

    /// The fixture notes' text: invented sample prose, never user data.
    private enum NoteFixtureText {
        /// The end of Q1 planning's first paragraph, where the Insert, chooser and Date scenes put the caret.
        static let goalsEnd = "Ship notes to every customer by March.=="

        static let pastedQuote =
            "The export took four clicks, and nobody on our team found the setting without asking support."

        static let frontMatter = """
            ---
            status: In progress
            due: mid January
            owner: "[[Priya Shah]]"
            tags: [planning, project/halo]
            reviewers:
              lead: Ana
              backup: Marcus
            ---

            """

        static let planningDrafts: [String] = [
            frontMatter + """
                Goals for the quarter.

                ## Budget

                - Hire one more designer
                - Keep research at eight

                """,
            frontMatter + """
                Goals for the quarter, agreed in the [[Weekly review]]. ==Ship notes to every customer by March.==

                ## Budget

                | Area | Q4 | Q1 |
                | --- | ---: | ---: |
                | Design | 12 | 15 |
                | Research | 8 | 8 |

                - Hire one more designer #hiring
                - Keep research at eight

                """,
            frontMatter + """
                Goals for the quarter, agreed in the [[Weekly review]]. ==Ship notes to every customer by March.==

                From the Northwind call: \(pastedQuote)[^1]

                > [!note] Decision
                > Research moves to the second half, so design gets the extra seat.

                ## Budget

                | Area | Q4 | Q1 |
                | --- | ---: | ---: |
                | Design | 12 | 15 |
                | Research | 8 | 6 |

                ### Next steps

                - Hire one more designer #hiring
                - Move the offsite to [[Offsite agenda#Dates|the January dates]]
                - [x] Share the draft with [[Priya Shah]]
                - [ ] Book the venue walkthrough

                ```swift
                let total = areas.map(\\.cost).reduce(0, +)
                ```

                ![[Northwind call]]

                ![[Budget chart.png]]

                ![](https://cdn.example.com/q1/usage.png)

                [^1]: Said on the call on 3 December by their operations lead.

                """,
        ]

        static let person = """
            Design lead. Prefers written proposals before a meeting.
            """

        static let northwind = """
            Their operations team exports every Friday. They want one click and a saved destination, which belongs \
            in Q1 planning.
            """

        static let offsite = """
            ## Dates

            The week of 18 January, Tuesday to Thursday.

            ## Venue

            ![[Venue agreement.pdf]]
            """

        static let weekly = """
            - Agreed the goals in [[Q1 planning]].
            - Priya to send the budget table from [[Q1 planning#Budget]] to finance.
            """

        static let hiring = """
            Scores from one to four on craft, judgment and writing.
            """

        static let launch = """
            - [x] Release notes in one file
            - [ ] Screenshots in light and dark
            - [ ] Tell the support team the export moved
            """

        static let readingList = """
            Books and essays to read over the break.

            ![[Reading list]]
            """

        static let dailyTemplate = """
            ## Plan

            ## Notes
            """

        static let meetingTemplate = """
            Attendees:

            ## Decisions

            ## Action items
            - [ ]
            """

        static let oneOnOneTemplate = """
            ## Wins

            ## Blockers
            """

        /// Words spoken with no text field, with the local time each was added. The Northwind line mentions Q1
        /// planning without a link, so it is an unlinked mention there.
        static let todayDictations: [(String, Int, Int)] = [
            ("Call the venue about the Tuesday walkthrough.", 9, 14),
            ("Northwind wants the export in one click; fold that into Q1 planning.", 11, 52),
            ("Priya's budget numbers go to finance by Thursday.", 14, 2),
        ]
    }

    /// The fixture's image and PDF, drawn in code with the design tokens (no third-party art).
    private enum NoteFixtureArt {
        /// A bar chart of the budget table, 640 by 240 points at 2x, in the light appearance.
        @MainActor static func chartPNG() -> Data {
            let size = NSSize(width: 640, height: 240)
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0)!
            rep.size = size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
                HaloTokens.Color.sunken.nsColor.setFill()
                NSBezierPath(roundedRect: NSRect(origin: .zero, size: size), xRadius: 16, yRadius: 16).fill()
                HaloTokens.Color.rule.nsColor.setFill()
                NSRect(x: 48, y: 48, width: 544, height: 1).fill()
                let values: [CGFloat] = [12, 15, 8, 6]
                for (index, value) in values.enumerated() {
                    let color = index.isMultiple(of: 2) ? HaloTokens.Color.ink3 : HaloTokens.Color.ink2
                    color.nsColor.setFill()
                    let x = 96 + CGFloat(index) * 120 + (index.isMultiple(of: 2) ? 0 : -24)
                    NSBezierPath(
                        roundedRect: NSRect(x: x, y: 49, width: 56, height: value * 11), xRadius: 6, yRadius: 6
                    ).fill()
                }
            }
            NSGraphicsContext.restoreGraphicsState()
            return rep.representation(using: .png, properties: [:])!
        }

        /// A one-page agreement on white paper, as a scanned contract reads.
        static func venuePDF() -> Data {
            let data = NSMutableData()
            var box = CGRect(x: 0, y: 0, width: 612, height: 792)
            guard let consumer = CGDataConsumer(data: data as CFMutableData),
                let context = CGContext(consumer: consumer, mediaBox: &box, nil)
            else { return Data() }
            context.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            let title: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 22, weight: .semibold), .foregroundColor: NSColor.black,
            ]
            let body: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.black,
            ]
            NSAttributedString(string: "Venue agreement", attributes: title).draw(at: NSPoint(x: 72, y: 690))
            let lines = [
                "Event: team offsite, 19 to 21 January 2027.",
                "Rooms: one plenary room for 24 and two breakout rooms.",
                "Catering: lunch and two coffee breaks each day.",
                "Cancellation: free until 4 January 2027.",
            ]
            for (index, line) in lines.enumerated() {
                NSAttributedString(string: line, attributes: body)
                    .draw(at: NSPoint(x: 72, y: 650 - CGFloat(index) * 22))
            }
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
            context.closePDF()
            return data as Data
        }
    }
#endif
