import AppKit
import HaloCore
import HaloData
import HaloModels
import HaloPlatform
import SwiftUI
import Testing

@testable import Halo
@testable import HaloUI

@Suite(.serialized) @MainActor struct QuickAskPanelTests {
    @Test(arguments: [true, false]) func mountedLandingOffersOneTimeShortcutAcknowledgement(accepted: Bool) async throws
    {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let defaults = LibraryTestStore.defaults()
        let recorded = MenuKeyEquivalent(keyEquivalent: "j", modifierMask: [.control, .option])
        let lookup = ShortcutLookup.fixed(menuKeys: [.quickAsk: recorded])
        var registrations = 0
        let registration = QuickAskRegistration(
            register: { _ in registrations += 1 }, unregister: {}, hasShortcut: { true }, isEnabled: { accepted })
        func launch() async -> AppDelegate {
            let app = AppDelegate()
            app.configureLibrary(
                service: SearchOnlyService(), tier: .essentials,
                defaults: defaults, quickAskRegistration: registration, quickAskLookup: lookup,
                makeStore: { fixture.store })
            await app.openStore()
            return app
        }
        let app = await launch()
        let shortcut = try #require(app.quickAskShortcut)
        let menu = StatusItemController.Menu()
        var opens = 0
        menu.installQuickAsk(
            shortcut: shortcut, lookup: lookup,
            actions: .init(summon: { opens += 1 }, continueChat: { nil }, openChat: { _ in }, openAsk: {}))
        let item = try #require(menu.menu.item(withTitle: "Ask Halo…"))
        #expect(item.keyEquivalent.isEmpty)
        let window = app.makeMainWindowController().window
        window.setFrameAutosaveName("")
        defer { window.close() }
        try await selectAskInSidebar(of: window, model: app.libraryModel)
        _ = try await field(in: window)

        func doneButton() -> NSButton? {
            window.contentView.flatMap { root in
                allViews(in: root).compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "Done" }
            }
        }
        #expect(registrations == 0)
        #expect(!defaults.bool(forKey: QuickAskChordState.Key.seen))
        try await wait(in: window) { doneButton() != nil }
        let done = try #require(doneButton())
        #expect(done.accessibilityPerformPress())
        try await wait(in: window) { doneButton() == nil }
        #expect(registrations == 1)
        #expect(shortcut.quickAskChordRefused == !accepted)
        menu.refreshQuickAskChord()
        #expect(item.keyEquivalent == (accepted ? recorded.keyEquivalent : ""))
        #expect(item.keyEquivalentModifierMask == (accepted ? recorded.modifierMask : []))
        menu.menu.performActionForItem(at: menu.menu.index(of: item))
        #expect(opens == 1)

        let reopened = await launch()
        let restored = try #require(reopened.quickAskShortcut)
        #expect(restored.state.seen)
        #expect(restored.state.checked)
        #expect(restored.isRegistered == accepted)
        #expect(registrations == 2)
    }

    @Test func appCompositionRunsAskOnTheOwnerLibrary() async throws {
        let support = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: support) }
        let identifier = "io.github.camkeith.halo.test"
        let root = StoreLocation.root(applicationSupport: support, bundleIdentifier: identifier)
        let ownerKeys = MemoryKeyStore()
        let defaults = LibraryTestStore.defaults()
        let service = SearchOnlyService()
        var namespaces: [String] = []
        let keys: (String) -> any KeyStore = { name in
            namespaces.append(name)
            return ownerKeys
        }
        // Reopen an owner library with a dictation that was stored before Ask was composed.
        let before = LocalStore(root: root, keys: ownerKeys)
        try await before.open()
        let quote = "We promised Dev the deck."
        let sourceID = try await before.insertDictation(
            rawText: quote, cleanedText: nil, bundleID: nil, createdAt: .now)
        await before.close()

        func launch() async throws -> (AppDelegate, LocalStore) {
            let app = AppDelegate()
            var store: LocalStore?
            app.configureLibrary(
                service: service, tier: .essentials, defaults: defaults,
                makeStore: {
                    let library = AppDelegate.makeLibraryStore(root: root, identifier: identifier, keys: keys)
                    store = library
                    return library
                })
            await app.openStore()
            let library = try #require(store)
            // openStore reports a failed open without throwing. A busy file from the previous
            // close fails at once under load, so this library can still be closed when the
            // assertions read it. Open it and wait until the window has loaded it. notOpen is
            // not caught: a library that never opens still fails the test.
            let deadline = ContinuousClock.now + waitLimit(.seconds(4))
            while app.libraryModel.state.load != .ready {
                do {
                    try await library.open()
                    await app.libraryModel.storeOpened()
                } catch StoreError.fileSystem where ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(20))
                    continue
                }
                if app.libraryModel.state.load == .ready || ContinuousClock.now >= deadline { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            return (app, library)
        }

        let (app, store) = try await launch()
        #expect(namespaces == [identifier])
        #expect(app.libraryModel.state.registry.shipped.contains(.ask))
        let expectedMigrations = [
            "v6-ask", "v6-meeting-capture", "v7-notes-editor", "v8-speech-timing",
            "v9-dictionary-snippet-trash", "v10-dictation-field-groups",
            "v11-dictation-start-precision", "v12-trash", "v13-notes-vault",
            "v14-meeting-notes", "v15-meeting-purge", "v16-meeting-redaction",
            "v17-ask-meeting-sources", "v18-ask-meeting-lineage", "v19-ask-meeting-citation-writes",
            "v20-context-retrieval", "v21-meeting-retrieval-revisions", "v22-note-retrieval-revisions",
            "v23-knowledge-graph", "v24-retrieval-projection", "v25-ask-retrieval-lineage",
            "v26-graph-note-work", "v27-graph-meeting-work", "v28-dictation-publication",
            "v29-graph-alias", "v30-calendar-graph-grant", "v31-graph-meeting-roots",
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
            "v49-mcp-servers",
            "v50-item-titles",
            "v51-ask-cards",
            "v52-meeting-marks",
            "v53-writing-signs",
        ]
        #expect(try await store.migrationIdentifiers().suffix(expectedMigrations.count) == expectedMigrations)
        #expect(FileManager.default.fileExists(atPath: root.appending(path: "dictation-journal.db").path))
        #expect(try await store.dictationRawText(id: sourceID) == quote)
        let window = app.makeMainWindowController().window
        window.setFrameAutosaveName("")
        defer { window.close() }
        try #require(app.libraryModel.state.ownedSections.contains(.ask), "The window did not mount Ask")
        try await selectAskInSidebar(of: window, model: app.libraryModel)
        let composer = try await field(in: window)
        try #require(window.makeFirstResponder(composer))
        let question = "What did we promise Dev?"
        composer.insertText(question, replacementRange: NSRange(location: NSNotFound, length: 0))
        composer.keyDown(with: key("\r", code: 36, in: window))
        let model = app.libraryModel
        try await wait(in: window) { model.state.path.last != nil }
        guard case .item(.chat, let chatID)? = model.state.path.last else {
            Issue.record("The composer did not open a chat")
            return
        }
        let runner = try #require(model.askRunner)
        await runner.waitForReply(in: chatID)
        window.close()
        await store.close()

        let (reopenedApp, reopened) = try await launch()
        let thread = try #require(try await reopened.conversation(id: chatID))
        let version = try #require(thread.selectedPath().first)
        #expect(version.text == question)
        #expect(version.reply?.state == .searchOnly)
        let details = try await reopened.replyDetails(conversationID: chatID)[version.id]
        #expect(details?.sources.map(\.itemID) == [sourceID])
        let reopenedWindow = reopenedApp.makeMainWindowController().window
        reopenedWindow.setFrameAutosaveName("")
        defer { reopenedWindow.close() }
        try await selectAskInSidebar(of: reopenedWindow, model: reopenedApp.libraryModel)
        reopenedApp.libraryModel.state.open(.item(.chat, chatID))
        try await wait(in: reopenedWindow) {
            guard let content = reopenedWindow.contentView else { return false }
            return allViews(in: content).contains { $0.toolTip?.contains(quote) == true }
        }
        #expect(namespaces == [identifier, identifier])
        await reopened.close()
    }

    @Test func unseenCompletionMarksTheMountedRecentRowUnread() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        let service = NewChatHeldReply(release: release.stream)
        let app = AppDelegate()
        let visibility = NoticeVisibility()
        visibility.value.mainIsActiveAndKey = true
        app.configureLibrary(
            service: service, tier: .essentials,
            defaults: LibraryTestStore.defaults(), askVisibility: { visibility.value },
            makeStore: { fixture.store })
        await app.openStore()
        let runner = try #require(app.libraryModel.askRunner)
        let version = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: "What did we decide?", sentAt: .now,
            lookIn: AskScope(shipped: [.dictations, .chats]))
        let title = "Fixture decision"
        let chat = try await fixture.store.createConversation(
            title: title, firstVersion: version, attachments: [], at: version.sentAt)
        let main = app.makeMainWindowController()
        let window = main.window
        window.setFrameAutosaveName("")
        defer { window.close() }
        try await selectAskInSidebar(of: window, model: app.libraryModel)
        let content = try #require(window.contentView)
        func recentValue() -> String? {
            allViews(in: content).first { $0.accessibilityLabel() == title }?.accessibilityValue() as? String
        }
        try await wait(in: window) { recentValue() != nil }
        try await runner.enqueue(
            chatID: chat, versionID: version.id, model: .init(id: HardwareModelTiers.qwen4B, contextTokens: 4096))
        try await wait(in: window) { recentValue()?.contains("Writing") == true }
        release.continuation.finish()
        try #require(
            await eventuallyAsync {
                (try? await fixture.store.conversation(id: chat)?.version(id: version.id)?.reply?.state) == .done
            }, "The released reply never reached the stored done state.")
        let notices = try #require(main.askNotices)
        try #require(
            await eventually { notices.notice?.chatID == chat },
            "The saved reply did not publish its completion notice.")
        try #require(
            await eventuallyAsync { await !runner.hasPendingReply(in: chat) },
            "The runner still has a pending reply after publishing the completion notice.")
        try await wait(in: window) { recentValue()?.contains("Unread") == true }
        #expect(notices.unread == [chat])
        // The toast's words are fixed: the chat's title never reaches it (add-ask D25).
        #expect(notices.notice?.outcome == .ready)
        #expect(notices.notice?.key == AskNotices.toastKey(chat))

        let recent = try #require(allViews(in: content).first { $0.accessibilityLabel() == title })
        visibility.value.mainChat = chat
        try #require(recent.accessibilityPerformPress())
        try await wait(in: window) { app.libraryModel.state.path.last == .item(.chat, chat) && notices.unread.isEmpty }
        #expect(notices.notice == nil)
        notices.completed(chatID: chat, title: title)
        #expect(notices.unread.isEmpty)
        #expect(notices.notice == nil)
    }

    @Test func unseenQuickAskNoticeReopensTheOriginalChat() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        let service = NewChatHeldReply(release: release.stream)
        let visibility = NoticeVisibility()
        let notices = AskNotices(
            visibility: { visibility.value },
            openChat: { id, quick in
                guard quick else { return false }
                return visibility.panel?.openChat(id) == true
            })
        let clock = Date(timeIntervalSince1970: 1_000)
        let runner = AskRunner(
            store: fixture.store, service: service, tier: .essentials, now: { clock },
            replyCompleted: { chat, title in notices.completed(chatID: chat, title: title) })
        let session = AskSession(
            store: fixture.store, runner: runner,
            resolveModel: { .init(id: HardwareModelTiers.qwen4B, contextTokens: 4096) })
        session.notices = notices
        let panel = QuickAskController(
            session: session, visibleFrame: { CGRect(x: 100, y: 40, width: 1512, height: 940) },
            dictationKey: { "Fn" }, present: { _ in }, openInHalo: { _, _ in false })
        visibility.panel = panel
        defer { panel.hide() }
        panel.summon()
        let composer = try await field(in: panel.panel)
        composer.insertText("What did we decide?", replacementRange: NSRange(location: NSNotFound, length: 0))
        composer.keyDown(with: key("\r", code: 36, in: panel.panel))
        try await wait(in: panel.panel) { session.preview?.text == "Working" }
        let chat = try #require(panel.chatID)
        try await wait(in: panel.panel) { session.activity[chat] == .writing(since: clock) }
        // An open main window on the same route still does not count if it is not the active, key window.
        visibility.value.mainChat = chat
        panel.newChat()
        panel.hide()
        release.continuation.finish()
        try #require(
            await eventuallyAsync {
                (try? await fixture.store.conversation(id: chat)?.selectedPath().last?.reply?.state) == .done
            }, "The released Quick Ask reply never reached the stored done state.")
        try #require(
            await eventually { notices.notice?.chatID == chat },
            "The saved Quick Ask reply did not publish its completion notice.")
        try #require(
            await eventuallyAsync { await !runner.hasPendingReply(in: chat) },
            "The runner still has a pending Quick Ask reply after publishing the notice.")
        let notice = try #require(notices.notice)
        #expect(notices.unread == [chat])
        notices.open(notice)
        #expect(panel.isPresented)
        #expect(panel.chatID == chat)
        #expect(notices.unread.isEmpty)
        #expect(notices.notice == nil)
        try await wait(in: panel.panel) { session.transcript?.thread.selectedPath().last?.reply?.text == "Finished" }
        visibility.value.quickChat = chat
        notices.completed(chatID: chat, title: "Fixture")
        #expect(notices.unread.isEmpty)
        #expect(notices.notice == nil)
    }

    private final class NoticeVisibility {
        var value = AskNotices.Visibility()
        weak var panel: QuickAskController?
    }

    private func selectAskInSidebar(of window: NSWindow, model: LibraryWindowModel) async throws {
        let content = try #require(window.contentView)
        let sections = model.state.registry.visibleSections(in: .primary)
        let row = try #require(sections.firstIndex(of: .ask), "Ask is missing from the preview sidebar")
        func sidebar() -> NSTableView? {
            let split = allViews(in: content).compactMap { $0 as? NSSplitView }.first
            return split?.arrangedSubviews.first.flatMap {
                allViews(in: $0).compactMap { $0 as? NSTableView }.first
            }
        }
        try await wait(in: window) { (sidebar()?.numberOfRows ?? 0) > row }
        let table = try #require(sidebar())
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        try await wait(in: window) { model.state.destination == .section(.ask) }
    }

    @Test(arguments: [false, true], [false, true])
    func mountedWebReviewSendsOnlyTheSeparateQuery(quick: Bool, firstSend: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let (responses, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        let recorder = WebRecorder(responses: responses)
        let endpoint = try #require(URL(string: "https://search.example.invalid/query"))
        let app = AppDelegate(networkDefaults: LibraryTestStore.defaults())
        let web = try #require(
            AskWebSearch(
                provider: "Synthetic Search", endpoint: endpoint, maximumQueryBytes: 64,
                egress: app.modelEgressSettings.policy
            ) { request in
                .results(await recorder.search(request))
            })
        let service = RecordingService()
        let runner = AskRunner(store: fixture.store, service: service, tier: .essentials, webSearch: web)
        var copied: String?
        let session = AskSession(
            store: fixture.store, runner: runner,
            writeToPasteboard: {
                copied = $0
                return true
            },
            resolveModel: { .init(id: HardwareModelTiers.qwen4B, contextTokens: 4096) })
        let library = LibraryWindowModel(
            store: fixture.store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        let main = quick ? nil : MainWindowController(model: library, ask: session)
        let quickController =
            quick
            ? QuickAskController(
                session: session, visibleFrame: { CGRect(x: 0, y: 0, width: 430, height: 940) },
                dictationKey: { "Fn" }, present: { _ in }, openInHalo: { _, _ in false }) : nil
        quickController?.summon()
        let window = try #require(quickController?.panel as NSWindow? ?? main?.window)
        window.setFrameAutosaveName("")
        defer {
            quickController?.hide()
            main?.window.close()
        }

        func button(_ match: (NSButton) -> Bool) async throws -> NSButton {
            func control() -> NSButton? {
                guard let root = window.contentView else { return nil }
                return allViews(in: root).compactMap { $0 as? NSButton }.first(where: match)
            }
            try await wait(in: window) { control() != nil }
            return try #require(control())
        }

        func press(_ title: String) async throws {
            let control = try await button { $0.accessibilityLabel() == title }
            try #require(control.accessibilityPerformPress())
        }

        let originalQuery = "Public weather"
        let composedQuery = "Public caf\u{00E9}"
        let decomposedQuery = "Public cafe\u{0301}"

        func openWebAndReview(from composer: AskComposerTextView) async throws {
            let control = try await button { $0.accessibilityLabel() == "Web" }
            try #require(window.makeFirstResponder(control))
            control.keyDown(with: key("\r", code: 36, in: window))
            func publicField() -> AskComposerTextView? {
                guard let root = window.contentView else { return nil }
                return allViews(in: root).compactMap { $0 as? AskComposerTextView }.first { $0 !== composer }
            }
            try await wait(in: window) { publicField() != nil }
            let input = try #require(publicField())
            #expect(input.string.isEmpty, "The public field does not inherit the private draft.")
            try await wait(in: window) { window.firstResponder === input }
            #expect(await recorder.requests.isEmpty)
            input.insertText(originalQuery, replacementRange: NSRange(location: NSNotFound, length: 0))
            // Return in the public field only reviews. Confirming is a separate action.
            input.keyDown(with: key("\r", code: 36, in: window))
            try await wait(in: window) { publicField() == nil }
            #expect(await recorder.requests.isEmpty)

            func editReviewedQuery(_ expected: String) async throws -> AskComposerTextView {
                try await press("Edit query")
                try await wait(in: window) { publicField() != nil }
                let field = try #require(publicField())
                try #require(field.string.utf8.elementsEqual(expected.utf8))
                return field
            }

            func replace(_ field: AskComposerTextView, with text: String) {
                field.selectAll(nil)
                field.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            }

            let restored = try await editReviewedQuery(originalQuery)
            replace(restored, with: "Public weather and draft")
            replace(restored, with: originalQuery)
            restored.keyDown(with: key("\r", code: 36, in: window))
            try await wait(in: window) { publicField() == nil }

            let composed = try await editReviewedQuery(originalQuery)
            replace(composed, with: composedQuery)
            composed.keyDown(with: key("\r", code: 36, in: window))
            try await wait(in: window) { publicField() == nil }

            let decomposed = try await editReviewedQuery(composedQuery)
            replace(decomposed, with: decomposedQuery)
            try #require(decomposed.string.utf8.elementsEqual(decomposedQuery.utf8))
            decomposed.keyDown(with: key("\r", code: 36, in: window))
            try await wait(in: window) { publicField() == nil }

            let approved = try await editReviewedQuery(decomposedQuery)
            approved.keyDown(with: key("\r", code: 36, in: window))
            try await wait(in: window) { publicField() == nil }
            #expect(await recorder.requests.isEmpty)
        }

        try #require(session.webEnabled)
        session.updateScope(AskScope.Kind.chats.rawValue)
        // Meetings ships too (add-ask D26): leave it out so the scope is the two-kind one this test reads.
        session.updateScope(AskScope.Kind.meetings.rawValue)
        let originalScope = session.scope
        #expect(originalScope.kinds == [.notes, .dictations])
        if !firstSend {
            let composer = try await field(in: window)
            composer.insertText("Private local draft", replacementRange: NSRange(location: NSNotFound, length: 0))
            try await openWebAndReview(from: composer)
            composer.keyDown(with: key("\r", code: 36, in: window))
            try await wait(in: window) {
                session.preview == nil && session.transcript?.thread.selectedPath().last?.reply?.state == .done
            }
            #expect(await recorder.requests.isEmpty)
        }

        let composer = try await field(in: window)
        composer.insertText("PRIVATE-DRAFT-CANARY", replacementRange: NSRange(location: NSNotFound, length: 0))
        let file = fixture.support.appending(path: "PRIVATE-FILENAME.txt")
        try Data("PRIVATE-ATTACHMENT-CANARY".utf8).write(to: file)
        let drag = ComposerFileDrag(window: window)
        defer { drag.draggingPasteboard.releaseGlobally() }
        try #require(drag.draggingPasteboard.writeObjects([file as NSURL]))
        try #require(composer.performDragOperation(drag))
        try await wait(in: window) { !session.isAttaching && session.draftFiles.count == 1 }
        #expect(await recorder.requests.isEmpty)
        let existingChatID = firstSend ? nil : session.transcript?.thread.id
        try await wait(in: window) { session.canReviewWeb(in: existingChatID) }
        try await openWebAndReview(from: composer)
        try await press("Search and Send")

        let deadline = ContinuousClock.now + waitLimit(.seconds(4))
        while await recorder.requests.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let requests = await recorder.requests
        #expect(requests.count == 1)
        let body = try #require(requests.first?.http.httpBody)
        let query = try #require(JSONDecoder().decode([String: String].self, from: body)["query"])
        #expect(query.utf8.elementsEqual(decomposedQuery.utf8))
        #expect(requests.first?.destination.provider == "Synthetic Search")
        #expect(session.scope == originalScope)
        if firstSend {
            app.modelEgressSettings.setOffline(true)
            #expect(session.webEnabled)
            try await wait(in: window) {
                session.transcript?.thread.selectedPath().last?.text == "PRIVATE-DRAFT-CANARY"
                    && session.transcript?.thread.selectedPath().last?.reply?.state == .done
            }
            app.modelEgressSettings.setOffline(false)
            #expect(await recorder.requests.count == 1)
        }
        try await press("Web")
        try await press("Turn Web off")
        #expect(!session.webEnabled)
        _ = try await button { $0.accessibilityLabel() == "Web off" }
        try await wait(in: window) {
            session.transcript?.thread.selectedPath().last?.text == "PRIVATE-DRAFT-CANARY"
                && session.transcript?.thread.selectedPath().last?.reply?.state == .done
        }
        let version = try #require(session.transcript?.thread.selectedPath().last)
        #expect(version.lookIn == originalScope)
        #expect(version.attachments.map(\.name) == [file.lastPathComponent])
        let copy = try await button {
            $0.identifier?.rawValue == "Copy" && $0.superview?.menu?.item(withTitle: "Show Work") != nil
        }
        copy.performClick(nil)
        #expect(copied == "Synthetic answer")

        let local = try await field(in: window)
        local.insertText("Local question with Web off", replacementRange: NSRange(location: NSNotFound, length: 0))
        local.keyDown(with: key("\r", code: 36, in: window))
        try await wait(in: window) {
            session.transcript?.thread.selectedPath().last?.text == "Local question with Web off"
                && session.transcript?.thread.selectedPath().last?.reply?.state == .done
        }
        #expect(await recorder.requests.count == 1)
    }

    private actor WebRecorder {
        let responses: AsyncStream<Void>
        private(set) var requests: [AskWebSearch.Request] = []

        init(responses: AsyncStream<Void>) { self.responses = responses }

        func search(_ request: AskWebSearch.Request) async -> [AskWebSearch.Result] {
            requests.append(request)
            for await _ in responses {}
            return [.init(title: "Synthetic source", url: "https://source.example.invalid/")]
        }
    }

    @Test(arguments: [false, true]) func mountedComposerAttachesDroppedFiles(quick: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let runner = AskRunner(store: fixture.store, service: SearchOnlyService(), tier: .essentials)
        let session = AskSession(
            store: fixture.store, runner: runner,
            chooseFiles: { _ in
                Issue.record("A drop should not open the file chooser")
                return []
            })
        let library = LibraryWindowModel(
            store: fixture.store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        let main = quick ? nil : MainWindowController(model: library, ask: session)
        let panel =
            quick
            ? QuickAskController(
                session: session, visibleFrame: { CGRect(x: 0, y: 0, width: 1512, height: 940) },
                dictationKey: { "Fn" }, present: { _ in }, openInHalo: { _, _ in false }) : nil
        panel?.summon()
        let window = try #require(panel?.panel as NSWindow? ?? main?.window)
        window.setFrameAutosaveName("")
        defer {
            panel?.hide()
            main?.window.close()
        }
        let composer = try await field(in: window)
        let question = "Summarize the dropped files"
        composer.insertText(question, replacementRange: NSRange(location: NSNotFound, length: 0))
        let urls = (1...14).map { fixture.support.appending(path: "plan-\($0).txt") }
        let attachments = fixture.root.appending(path: "Attachments", directoryHint: .isDirectory)
        func encryptedFiles() throws -> [String] {
            guard FileManager.default.fileExists(atPath: attachments.path) else { return [] }
            return try FileManager.default.contentsOfDirectory(atPath: attachments.path).sorted()
        }
        let filesBeforeDrop = try encryptedFiles()

        func drop(_ urls: [URL]) throws {
            let drag = ComposerFileDrag(window: window)
            defer { drag.draggingPasteboard.releaseGlobally() }
            try #require(drag.draggingPasteboard.writeObjects(urls.map { $0 as NSURL }))
            #expect(composer.draggingEntered(drag) == .copy)
            try #require(composer.performDragOperation(drag), "The mounted field did not accept a file drop")
        }

        // The source disappears before Halo can read it. The owner can drop it again without retyping.
        let first = try #require(urls.first)
        try drop([first])
        try await wait(in: window) { session.notice == "Couldn't attach plan-1.txt." }
        #expect(session.draftFiles.isEmpty)
        #expect(composer.string == question)
        for url in urls { try Data(url.lastPathComponent.utf8).write(to: url) }
        try drop(urls)
        try await wait(in: window) {
            guard let content = window.contentView else { return false }
            return !session.isAttaching && allViews(in: content).contains { $0 is NSHostingView<AskPreviewCard> }
        }
        #expect(session.draftFiles.map(\.file.reference.name) == urls.prefix(10).map(\.lastPathComponent))
        #expect(session.notice == "Attached 10 of 14 files. Add up to 10 at a time.")
        #expect(composer.string == question)
        #expect(try encryptedFiles() == filesBeforeDrop)
        #expect(try await fixture.store.recentConversations(limit: 1).isEmpty)

        composer.keyDown(with: key("\r", code: 36, in: window))
        try await wait(in: window) { session.transcript?.thread.selectedPath().first?.reply?.state == .searchOnly }
        let chatID = try #require(session.transcript?.thread.id)
        let version = try #require(try await fixture.store.conversation(id: chatID)?.selectedPath().first)
        #expect(version.text == question)
        #expect(version.attachments.map(\.name) == urls.prefix(10).map(\.lastPathComponent))
        let reference = try #require(version.attachments.first)
        #expect(try await fixture.store.blobData(hash: reference.blobHash) == Data(first.lastPathComponent.utf8))
    }

    @Test(arguments: [false, true], [false, true])
    func mountedLongPasteStaysInDraftUntilSend(quick: Bool, byLines: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        var duringChoice: () -> Void = {}
        let session = AskSession(
            store: store, runner: AskRunner(store: store, service: SearchOnlyService(), tier: .essentials),
            chooseFiles: { _ in
                duringChoice()
                return []
            })
        let library = LibraryWindowModel(store: store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        let main = quick ? nil : MainWindowController(model: library, ask: session)
        let panel =
            quick
            ? QuickAskController(
                session: session, visibleFrame: { CGRect(x: 0, y: 0, width: 1512, height: 940) },
                dictationKey: { "Fn" }, present: { _ in }, openInHalo: { _, _ in false }) : nil
        panel?.monitorsOutsideClicks = false
        panel?.summon()
        let window = try #require(panel?.panel as NSWindow? ?? main?.window)
        window.setFrameAutosaveName("")
        defer {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
            panel?.hide()
            main?.window.close()
        }
        let composer = try await field(in: window)
        window.makeKeyAndOrderFront(nil)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        composer.pasteboard = board
        func paste(_ text: String) throws {
            board.clearContents()
            try #require(board.setString(text, forType: .string))
            composer.paste(nil)
        }
        let short =
            byLines ? Array(repeating: "line", count: 20).joined(separator: "\n") : String(repeating: "x", count: 1_000)
        let long = short + (byLines ? "\nextra" : "y")
        try paste(short)
        #expect(composer.string == short)
        #expect(session.draftFiles.isEmpty)
        #expect(window.attachedSheet == nil)
        duringChoice = { composer.paste(nil) }
        board.clearContents()
        try #require(board.setString(long, forType: .string))
        await session.attachFiles(in: window)
        duringChoice = {}
        #expect(session.pasteRetryNotice?.contains("Paste again") == true)
        #expect(composer.string == short)
        #expect(session.draftFiles.isEmpty)
        #expect(window.attachedSheet == nil)
        try paste(long)
        #expect(session.pasteRetryNotice == nil)
        try #require(composer.string == short, "Long paste must leave the mounted field unchanged")
        let originalCard = try #require(session.draftFiles.first)
        let originalHash = originalCard.file.reference.blobHash
        #expect(originalCard.file.reference.name == "Pasted text")
        try await wait(in: window) { window.attachedSheet?.isVisible == true }
        let sheet = try #require(window.attachedSheet)
        func editor() -> NSTextView? {
            guard let root = sheet.contentView else { return nil }
            return allViews(in: root).compactMap { $0 as? NSTextView }.first {
                $0.isEditable && !$0.isHiddenOrHasHiddenAncestor && $0.window === sheet
            }
        }
        try await wait(in: sheet) { editor()?.string == long }
        let sheetRoot = try #require(sheet.contentView)
        let textView = try #require(editor())
        func replaceEditorText(_ text: String) {
            textView.insertText(text, replacementRange: NSRange(location: 0, length: textView.string.utf16.count))
            sheetRoot.layoutSubtreeIfNeeded()
        }
        func done() {
            _ = sheetRoot.performKeyEquivalent(with: key("\r", code: 36, flags: .command, in: sheet))
        }
        replaceEditorText(" \n")
        await Task.yield()
        done()
        #expect(window.attachedSheet === sheet)
        #expect(session.draftFiles.first?.file.reference.blobHash == originalHash)
        #expect(try await store.recentConversations(limit: 1).isEmpty)
        let edited = "Edited first line\nSecond line"
        replaceEditorText(edited)
        await Task.yield()
        done()
        try await wait(in: window) { window.attachedSheet == nil }
        let editedCard = try #require(session.draftFiles.first)
        #expect(editedCard.id == originalCard.id)
        let ref = editedCard.file.reference
        #expect(ref.blobHash != originalHash)
        #expect(!ref.ownWriting)
        #expect(AskViewInputs.draftCard(editedCard).firstLine == "Edited first line")
        #expect(AskViewInputs.draftCard(editedCard).wordCount == 5)
        #expect(try await store.recentConversations(limit: 1).isEmpty)
        let attachmentRoot = fixture.root.appending(path: "Attachments")
        let filesBeforeSend = (try? FileManager.default.contentsOfDirectory(atPath: attachmentRoot.path)) ?? []
        #expect(filesBeforeSend.isEmpty)
        composer.keyDown(with: key("\r", code: 36, in: window))
        try await wait(in: window) { session.transcript?.thread.selectedPath().first?.reply?.state == .searchOnly }
        let version = try #require(session.transcript?.thread.selectedPath().first)
        let chatID = try #require(session.transcript?.thread.id)
        #expect(version.attachments == [ref])
        session.beginEdit(version)
        let edit = try #require(session.edit)
        session.changeEdit(edit.id) { $0.text = "An edited question" }
        await session.sendEdit(edit.id)
        let persisted = try #require(try await store.conversation(id: chatID))
        let fork = try #require(persisted.selectedPath().first)
        #expect(fork.id != version.id)
        #expect(fork.attachments == [ref])
        #expect(persisted.version(id: version.id)?.attachments == [ref])
        #expect(try await store.blobData(hash: ref.blobHash) == Data(edited.utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: attachmentRoot.path).count == 1)
    }

    @Test func hiddenDraftReopensAndMovesToHaloWithoutMovingTheBottomEdge() async throws {
        _ = NSApplication.shared
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let file = fixture.support.appending(path: "plan.txt")
        try Data("Synthetic plan".utf8).write(to: file)
        let runner = AskRunner(store: fixture.store, service: SearchOnlyService(), tier: .essentials)
        var duringChoice: () -> Void = {}
        let session = AskSession(
            store: fixture.store, runner: runner,
            chooseFiles: { _ in
                duringChoice()
                return [file]
            })
        let mainSession = AskSession(store: fixture.store, runner: runner)
        let library = LibraryWindowModel(
            store: fixture.store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.home))
        library.state.lens.query = "Another view's search"
        let main = MainWindowController(model: library, ask: mainSession)
        main.window.setFrameAutosaveName("")
        defer { main.window.close() }
        var presented = 0
        var handedOff: String?
        let controller = QuickAskController(
            session: session, visibleFrame: { CGRect(x: 100, y: 40, width: 1512, height: 940) },
            dictationKey: { "Fn" }, present: { _ in presented += 1 },
            openInHalo: { chatID, draft in
                guard AskOwnerView.acceptQuickAsk(chatID, draft: draft, session: mainSession, library: library) else {
                    return false
                }
                handedOff = chatID
                return true
            })
        controller.monitorsOutsideClicks = false
        let panel = controller.panel
        defer { controller.hide() }
        controller.summon()
        #expect(presented == 1)
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.canBecomeKey && !panel.canBecomeMain && !panel.hidesOnDeactivate)
        let first = try await field(in: panel)
        let bottom = CGFloat(303)
        #expect(panel.frame.minY == bottom)
        #expect(panel.frame.width == 640)
        let emptyHeight = panel.frame.height
        first.insertText("What did we plan?", replacementRange: NSRange(location: NSNotFound, length: 0))
        await session.attachFiles(in: panel)
        try await wait(in: panel) { panel.frame.height > emptyHeight }
        let firstCard = try #require(session.draftFiles.first?.id)
        #expect(panel.frame.minY == bottom)
        first.keyDown(with: key("\u{1B}", code: 53, in: panel))
        #expect(!controller.isPresented)
        controller.summon()
        #expect(presented == 2)
        #expect(try await field(in: panel) === first)
        #expect(first.string == "What did we plan?")
        #expect(session.draftFiles.map(\.id) == [firstCard])
        #expect(panel.frame.minY == bottom)
        first.keyDown(with: key("\r", code: 36, in: panel))
        try await wait(in: panel) { session.transcript?.thread.selectedPath().first?.reply?.state == .searchOnly }
        let chat = try #require(session.transcript?.thread)
        #expect(chat.selectedPath().first?.text == "What did we plan?")
        #expect(chat.selectedPath().first?.attachments.map(\.name) == ["plan.txt"])
        #expect(panel.frame.minY == bottom)
        #expect(panel.frame.height > emptyHeight)
        #expect(panel.frame.maxY <= 968)
        #expect(try await field(in: panel) === first)
        first.insertText("Keep this draft", replacementRange: NSRange(location: NSNotFound, length: 0))
        duringChoice = { [weak session] in _ = session?.attachPastedText("Paste during file selection") }
        await session.attachFiles(in: panel)
        session.updateScope("chats")
        // Meetings ships too (add-ask D26): leave it out so the scope is the two-kind one this test reads.
        session.updateScope("meetings")
        let draftCard = try #require(session.draftFiles.first?.id)
        #expect(draftCard != firstCard)
        mainSession.draft = "Independent draft"
        #expect(panel.performKeyEquivalent(with: key("j", code: 38, flags: .command, in: panel)))
        #expect(controller.isPresented)
        #expect(handedOff == nil)
        #expect(mainSession.draft == "Independent draft")
        #expect(session.draftFiles.map(\.id) == [draftCard])
        #expect(session.pasteRetryNotice != nil)
        mainSession.draft = ""
        let panelContent = try #require(panel.contentView)
        func handoffButton() -> NSButton? {
            allViews(in: panelContent).compactMap { $0 as? NSButton }.first { $0.toolTip == "Open in Halo (⌘J)" }
        }
        try await wait(in: panel) { handoffButton()?.isEnabled == true }
        try #require(handoffButton()).performClick(nil)
        #expect(handedOff == chat.id)
        #expect(!controller.isPresented)
        #expect(library.state.destination == .section(.ask))
        #expect(library.state.path == [.item(.chat, chat.id)])
        #expect(library.state.lens.query.isEmpty)
        try await wait(in: main.window) { mainSession.transcript?.thread.id == chat.id }
        let mainComposer = try await field(in: main.window)
        #expect(mainComposer.string == "Keep this draft")
        #expect(mainSession.draft == "Keep this draft")
        #expect(mainSession.draftFiles.map(\.id) == [draftCard])
        #expect(mainSession.scope.kinds == [.notes, .dictations])
        controller.summon()
        try await wait(in: panel) { first.string.isEmpty && session.transcript == nil }
        #expect(session.draftFiles.isEmpty)
        #expect(session.pasteRetryNotice == nil)
        #expect(panel.frame.minY == bottom)
    }

    @Test(arguments: [false, true], [false, true])
    func newChatLeavesTheReplyRunningAndKeepsTheDraft(quick: Bool, keyboard: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        let service = NewChatHeldReply(release: release.stream)
        let runner = AskRunner(store: fixture.store, service: service, tier: .essentials)
        let session = AskSession(
            store: fixture.store, runner: runner,
            resolveModel: { .init(id: HardwareModelTiers.qwen4B, contextTokens: 4096) })
        let independent = AskSession(store: fixture.store, runner: runner)
        independent.draft = "Draft in the other host"
        let library = LibraryWindowModel(
            store: fixture.store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        let main = quick ? nil : MainWindowController(model: library, ask: session)
        let quickAsk =
            quick
            ? QuickAskController(
                session: session, visibleFrame: { CGRect(x: 100, y: 40, width: 1512, height: 940) },
                dictationKey: { "Fn" }, present: { _ in }, openInHalo: { _, _ in false }) : nil
        quickAsk?.summon()
        let window = try #require(quickAsk?.panel as NSWindow? ?? main?.window)
        window.setFrameAutosaveName("")
        defer {
            quickAsk?.hide()
            main?.window.close()
        }
        let composer = try await field(in: window)
        try #require(window.makeFirstResponder(composer))
        composer.insertText("First question", replacementRange: NSRange(location: NSNotFound, length: 0))
        composer.keyDown(with: key("\r", code: 36, in: window))
        try await wait(in: window) { session.preview?.text == "Working" && composer.string.isEmpty }
        let threadID = try #require(session.transcript?.thread.id)
        composer.insertText("Unsent draft", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await wait(in: window) { session.draft == "Unsent draft" }
        try #require(window.makeFirstResponder(window))

        let event = key("n", code: 45, flags: [.option, .command], in: window)
        if let panel = quickAsk?.panel {
            let content = try #require(panel.contentView)
            func button() -> NSButton? {
                allViews(in: content).compactMap { $0 as? NSButton }.first {
                    $0.toolTip == "New Chat (⌥⌘N)" && $0.isEnabled
                }
            }
            // The shortcut belongs to the same button: pressed before it is enabled, a slow Mac drops it.
            try await wait(in: panel) { button() != nil }
            if keyboard {
                try #require(panel.performKeyEquivalent(with: event), "Quick Ask did not handle Option-Command-N")
            } else {
                try #require(button()).performClick(nil)
            }
            #expect(quickAsk?.chatID == nil)
            #expect(quickAsk?.isPresented == true)
        } else {
            let main = try #require(main)
            let menu = withAppMenusKept { MainMenu.make(registry: library.state.registry) }
            let askMenu = try #require(menu.item(withTitle: "Ask")?.submenu)
            let action = try #require(askMenu.item(withTitle: "New Chat"), "Ask is missing its New Chat menu item")
            #expect(action.target == nil)
            #expect(action.keyEquivalent == "n")
            #expect(action.keyEquivalentModifierMask == [.option, .command])
            #expect(main.validateMenuItem(action))
            let selector = try #require(action.action)
            if keyboard {
                // Resolve the nil target explicitly so this offscreen test cannot dispatch to another fixture.
                action.target = main
                try #require(askMenu.performKeyEquivalent(with: event))
            } else {
                #expect(NSApp.sendAction(selector, to: main, from: action))
            }
            #expect(library.state.destination == .section(.ask))
            #expect(library.state.path.isEmpty)
        }
        try await wait(in: window) { window.firstResponder is AskComposerTextView }
        let landingComposer = try #require(window.firstResponder as? AskComposerTextView)
        #expect(landingComposer.string == "Unsent draft")
        #expect(independent.draft == "Draft in the other host")
        #expect(await service.cancellations.isEmpty)
        #expect(try await fixture.store.conversation(id: threadID)?.selectedPath().map(\.text) == ["First question"])
        release.continuation.finish()
        await runner.waitForReply(in: threadID)
        #expect(try await fixture.store.conversation(id: threadID)?.selectedPath().first?.reply?.state == .done)
        #expect(try await fixture.store.recentConversations(limit: 5).map(\.id) == [threadID])
    }

    @Test func firstThreeQuickAskSummonsShowTheEscapeHintThenNameTheCurrentScope() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let session = AskSession(
            store: fixture.store,
            runner: AskRunner(store: fixture.store, service: SearchOnlyService(), tier: .essentials))
        let frame = CGRect(x: 100, y: 40, width: 1512, height: 940)
        var visibleFrame: CGRect?
        let controller = QuickAskController(
            session: session, visibleFrame: { visibleFrame }, dictationKey: { "Fn" },
            present: { _ in }, openInHalo: { _, _ in false })
        defer { controller.hide() }
        let panel = controller.panel
        controller.summon()
        #expect(!controller.isPresented)

        visibleFrame = frame
        let version = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: "Earlier question", sentAt: .now, lookIn: session.scope)
        let chat = try await fixture.store.createConversation(
            title: "Earlier chat", firstVersion: version, attachments: [], at: version.sentAt)
        try #require(controller.openChat(chat))
        let threadComposer = try await field(in: panel)
        try await wait(in: panel) { threadComposer.visiblePlaceholder == "Ask anything" }
        controller.newChat()
        try #require(controller.chatID == nil)
        controller.hide()

        let hint = "Ask Halo. Esc hides this and keeps your draft."
        for _ in 1...3 {
            controller.summon()
            let composer = try await field(in: panel)
            try await wait(in: panel) { composer.visiblePlaceholder == hint }
            // The no-op presenter leaves the panel non-key. Refocusing it should not use another summon.
            controller.summon()
            controller.hide()
        }

        session.updateScope("dictations")
        // Meetings and Notes ship too (add-ask D26, add-notes-editor): leave them out so the scope is the two-kind one
        // this test reads.
        session.updateScope("meetings")
        session.updateScope("notes")
        controller.summon()
        let composer = try await field(in: panel)
        try await wait(in: panel) { composer.visiblePlaceholder == "Ask about your chats" }
        session.presetScope(for: "dictations")
        try await wait(in: panel) { composer.visiblePlaceholder == "Ask about your dictations" }
        composer.insertText("Unsent draft", replacementRange: NSRange(location: NSNotFound, length: 0))
        controller.hide()
        controller.summon()
        try await wait(in: panel) { composer.string == "Unsent draft" }
        #expect(session.draft == "Unsent draft")
    }

    /// The panel's SwiftUI content keeps escaping closures (the composer's observation scope, the occlusion
    /// subscriber) for as long as it is mounted. They must not hold the controller, which owns the panel.
    @Test func mountedQuickAskReleasesItsController() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let session = AskSession(
            store: fixture.store,
            runner: AskRunner(store: fixture.store, service: SearchOnlyService(), tier: .essentials))
        weak var released: QuickAskController?
        weak var releasedPanel: QuickAskPanel?
        do {
            let controller = QuickAskController(
                session: session, visibleFrame: { CGRect(x: 100, y: 40, width: 1512, height: 940) },
                dictationKey: { "Fn" }, present: { _ in }, openInHalo: { _, _ in false })
            released = controller
            releasedPanel = controller.panel
            controller.summon()
            _ = try await field(in: controller.panel)
            controller.hide()
        }
        try #require(
            await eventually { released == nil && releasedPanel == nil },
            "Quick Ask's mounted content kept its controller alive after the last owner let go.")
    }

    @Test func idleSummonKeepsRunningChatThenStartsFreshWithItsDraft() async throws {
        _ = NSApplication.shared
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        let service = NewChatHeldReply(release: release.stream)
        let runner = AskRunner(store: fixture.store, service: service, tier: .essentials)
        let session = AskSession(
            store: fixture.store, runner: runner,
            resolveModel: { .init(id: HardwareModelTiers.qwen4B, contextTokens: 4096) })
        var now = ContinuousClock.now
        var presentations = 0
        let controller = QuickAskController(
            session: session, visibleFrame: { CGRect(x: 100, y: 40, width: 1512, height: 940) },
            dictationKey: { "Fn" }, present: { _ in presentations += 1 }, now: { now },
            openInHalo: { _, _ in false })
        defer { controller.hide() }
        let panel = controller.panel
        controller.summon()
        let composer = try await field(in: panel)
        composer.insertText("First question", replacementRange: NSRange(location: NSNotFound, length: 0))
        composer.keyDown(with: key("\r", code: 36, in: panel))
        // Text cannot be attached while the question is still being sent, and its reply can show before that ends.
        try await wait(in: panel) {
            session.preview?.text == "Working" && composer.string.isEmpty && !session.isSending
        }
        let chatID = try #require(controller.chatID)
        composer.insertText("Unsent draft", replacementRange: NSRange(location: NSNotFound, length: 0))
        _ = try #require(session.attachPastedText(String(repeating: "Fixture words. ", count: 100)))
        session.updateScope("chats")
        let draft = session.draftForHandoff
        try #require(draft.files.count == 1)
        #expect(draft.text == "Unsent draft")

        controller.hide()
        now += .seconds(40 * 60)
        controller.summon()
        try await wait(in: panel) { presentations == 2 }
        #expect(controller.chatID == chatID)
        #expect(await service.cancellations.isEmpty)
        release.continuation.finish()
        await runner.waitForReply(in: chatID)

        controller.hide()
        now += .seconds(15 * 60 - 1)
        controller.summon()
        try await wait(in: panel) { presentations == 3 }
        #expect(controller.chatID == chatID)
        controller.hide()
        now += .seconds(15 * 60)
        controller.summon()
        try await wait(in: panel) { presentations == 4 }
        #expect(controller.chatID == nil)
        #expect(controller.isPresented)
        #expect(session.draft == draft.text)
        #expect(session.scope == draft.scope)
        #expect(session.draftFiles.map(\.id) == draft.files.map(\.id))
        #expect(try await fixture.store.recentConversations(limit: 5).map(\.id) == [chatID])
        #expect(try await fixture.store.conversation(id: chatID)?.selectedPath().last?.reply?.state == .done)
        // After lunch: the empty composer shows, and the status item still offers the chat it replaced.
        #expect(controller.continueChat?.id == chatID)
        #expect(controller.continueChat?.title == "First question")
        controller.hide()
        #expect(controller.continueChat?.id == chatID)
        #expect(controller.openChat(chatID))
        #expect(controller.chatID == chatID)
        #expect(controller.continueChat == nil)

        // A chat that went to Trash is let go of, with the draft kept and nothing to continue.
        controller.chatRemoved(chatID)
        #expect(controller.chatID == nil)
        #expect(controller.continueChat == nil)
        #expect(session.draft == draft.text)
    }

    /// Settings › Ask › Start a new chat after drives the idle reset: Never keeps the chat, 5 minutes resets after 5.
    @Test func idleResetFollowsTheSetting() async throws {
        _ = NSApplication.shared
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let session = AskSession(
            store: fixture.store,
            runner: AskRunner(store: fixture.store, service: SearchOnlyService(), tier: .essentials))
        let thread = AskThread.start(
            text: "Idle fixture", attachments: [], lookIn: AskScope(shipped: [.dictations]), at: .now)
        try await fixture.store.createConversation(
            id: thread.id, firstVersion: try #require(thread.selectedPath().first), attachments: [], at: .now)
        var now = ContinuousClock.now
        var timeout = AskSettingsView.IdleTimeout.never
        let controller = QuickAskController(
            session: session, visibleFrame: { CGRect(x: 100, y: 40, width: 1512, height: 940) },
            dictationKey: { "Fn" }, present: { _ in }, now: { now }, idleTimeout: { timeout },
            openInHalo: { _, _ in false })
        defer { controller.hide() }
        #expect(controller.openChat(thread.id))
        controller.hide()
        now += .seconds(24 * 60 * 60)
        controller.summon()
        #expect(controller.chatID == thread.id)

        timeout = .fiveMinutes
        controller.hide()
        now += .seconds(5 * 60 - 1)
        controller.summon()
        #expect(controller.chatID == thread.id)
        controller.hide()
        now += .seconds(5 * 60)
        controller.summon()
        // The idle summon checks for a running reply off the main actor before it detaches the chat.
        let deadline = ContinuousClock.now + waitLimit(.seconds(3))
        while controller.chatID != nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(controller.chatID == nil)
    }

    /// The status menu's Continue row names the chat, and its title can be the sentence that was forgotten.
    @Test func continueForgetsATitleMadeFromAForgottenRequest() async throws {
        _ = NSApplication.shared
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let session = AskSession(
            store: store, runner: AskRunner(store: store, service: SearchOnlyService(), tier: .essentials))
        let text = "Remember that Jon leads Harbor"
        let origins = [AskInputSpan(0..<text.utf16.count, .typed)]
        var thread = AskThread.start(text: text, origins: origins, lookIn: AskScope(shipped: []), at: .now)
        let sent = try #require(thread.selectedPath().first)
        thread.title = text
        try await store.createConversation(id: thread.id, firstVersion: sent, attachments: [], at: .now)
        let words = (text as NSString).range(of: "Jon leads Harbor")
        let saved = try await store.saveMemory(
            "Jon leads Harbor", kind: .fact,
            from: .asked(versionID: sent.id, range: words.location..<NSMaxRange(words)), confirmed: false, at: .now)
        guard case .saved(let id, _) = saved else { return #expect(Bool(false)) }
        var now = ContinuousClock.now
        let controller = QuickAskController(
            session: session, visibleFrame: { CGRect(x: 100, y: 40, width: 1512, height: 940) },
            dictationKey: { "Fn" }, present: { _ in }, now: { now }, idleTimeout: { .fiveMinutes },
            openInHalo: { _, _ in false })
        defer { controller.hide() }
        #expect(controller.openChat(thread.id))
        func wait(_ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + waitLimit(.seconds(5))
            while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
            try #require(condition())
        }
        try await wait { session.transcript?.thread.id == thread.id }
        controller.hide()
        now += .seconds(5 * 60)
        controller.summon()
        try await wait { controller.chatID == nil }
        #expect(controller.continueChat?.title.contains("Jon leads Harbor") == true)

        _ = try await store.forgetMemory(try await store.memoryForgetQuestion(id: id), choices: [])
        try await wait { controller.continueChat?.title.contains("Jon") == false }
        #expect(controller.continueChat?.id == thread.id, "the chat itself stays")
    }

    @Test func quickAskRestoresDraggedOriginWhenReturningToADisplay() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let session = AskSession(
            store: fixture.store,
            runner: AskRunner(store: fixture.store, service: SearchOnlyService(), tier: .essentials))
        let laptop = CGRect(x: 0, y: 30, width: 1512, height: 940)
        let external = CGRect(x: 1512, y: -220, width: 2560, height: 1400)
        var display = QuickAskController.Display(id: 1, visibleFrame: laptop)
        let controller = QuickAskController(
            session: session, display: { display }, dictationKey: { "Fn" },
            present: { _ in }, openInHalo: { _, _ in false })
        defer { controller.hide() }
        controller.summon()
        _ = try await field(in: controller.panel)
        let draggedOrigin = CGPoint(x: 95, y: 434)
        controller.panel.setFrameOrigin(draggedOrigin)
        controller.hide()

        display = .init(id: 2, visibleFrame: external)
        controller.summon()
        #expect(controller.panel.frame.midX == external.midX)
        #expect(controller.panel.frame.minY == 172)
        controller.hide()

        display = .init(id: 1, visibleFrame: laptop)
        controller.summon()
        #expect(controller.panel.frame.origin == draggedOrigin)
        controller.hide()

        display = .init(id: 1, visibleFrame: CGRect(x: -1280, y: -100, width: 1280, height: 500))
        controller.summon()
        #expect(controller.panel.frame.origin == CGPoint(x: -1185, y: 188))
        #expect(controller.panel.frame.maxY <= display.visibleFrame.maxY - 12)
    }

    @Test func returnInIdlePanelSavesFollowUpInSameChat() async throws {
        _ = NSApplication.shared
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let runner = AskRunner(store: store, service: SearchOnlyService(), tier: .essentials)
        let session = AskSession(store: store, runner: runner)
        let controller = QuickAskController(
            session: session, visibleFrame: { CGRect(x: 100, y: 40, width: 1512, height: 940) },
            dictationKey: { "Fn" }, present: { _ in }, openInHalo: { _, _ in false })
        defer { controller.hide() }
        controller.summon()
        let panel = controller.panel
        let composer = try await field(in: panel)
        let bottom = panel.frame.minY
        composer.insertText("What did we plan?", replacementRange: NSRange(location: NSNotFound, length: 0))
        composer.keyDown(with: key("\r", code: 36, in: panel))
        try await wait(in: panel) { session.transcript?.thread.selectedPath().first?.reply?.state == .searchOnly }
        let chatID = try #require(controller.chatID)
        await runner.waitForReply(in: chatID)
        try await wait(in: panel) { session.preview == nil && composer.string.isEmpty }
        let parent = try #require(session.transcript?.thread.selectedPath().first)

        composer.insertText("When did we plan it?", replacementRange: NSRange(location: NSNotFound, length: 0))
        composer.keyDown(with: key("\r", code: 36, in: panel))
        try await wait(in: panel) {
            guard let path = session.transcript?.thread.selectedPath() else { return false }
            return path.count == 2 && path.last?.reply?.state == .searchOnly
        }
        await runner.waitForReply(in: chatID)
        #expect(controller.chatID == chatID)
        #expect(panel.frame.minY == bottom)
        #expect(try await field(in: panel) === composer)
        try await wait(in: panel) { composer.string.isEmpty }

        let reopened = try await fixture.reopened()
        let saved = try #require(try await reopened.conversation(id: chatID))
        #expect(saved.turns.count == 2)
        #expect(saved.turns.last?.parentVersionID == parent.id)
        #expect(saved.selectedPath().map(\.text) == ["What did we plan?", "When did we plan it?"])
        #expect(saved.selectedPath().allSatisfy { $0.reply?.state == .searchOnly })
        #expect(try await reopened.recentConversations(limit: 5).map(\.id) == [chatID])
        await reopened.close()
    }

    @Test func returnQueuesInThePanelAndCommandReturnSendsWithoutMovingTheComposer() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let service = HeldFirstReply()
        let runner = AskRunner(store: fixture.store, service: service, tier: .essentials)
        let session = AskSession(
            store: fixture.store, runner: runner,
            resolveModel: { .init(id: HardwareModelTiers.qwen4B, contextTokens: 4096) })
        let controller = QuickAskController(
            session: session, visibleFrame: { CGRect(x: 100, y: 40, width: 1512, height: 940) },
            dictationKey: { "Fn" }, present: { _ in }, openInHalo: { _, _ in false })
        defer { controller.hide() }
        controller.summon()
        let panel = controller.panel
        let composer = try await field(in: panel)
        try #require(panel.makeFirstResponder(composer))
        func type(_ text: String) {
            composer.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        func composerBottom() -> CGFloat { panel.convertToScreen(composer.convert(composer.bounds, to: nil)).minY }
        func buttons(_ title: String) -> [NSButton] {
            func find(_ view: NSView) -> [NSButton] {
                let local = (view as? NSButton).flatMap { $0.title == title ? $0 : nil }
                return (local.map { [$0] } ?? []) + view.subviews.flatMap(find)
            }
            return panel.contentView.map(find) ?? []
        }

        type("What is the plan?")
        composer.keyDown(with: key("\r", code: 36, in: panel))
        try await wait(in: panel) { session.preview?.text == "First partial" && composer.string.isEmpty }
        let chatID = try #require(controller.chatID)
        let parent = try #require(session.preview?.versionID)
        let bottom = composerBottom()
        let panelBottom = panel.frame.minY
        type("When is it due?")
        composer.keyDown(with: key("\r", code: 36, in: panel))
        try await wait(in: panel) {
            session.queuedMessage?.version.text == "When is it due?" && composer.string.isEmpty
        }
        let queued = try #require(session.queuedMessage?.version)
        try await wait(in: panel) { buttons("Send Now").count == 1 }
        #expect(try await fixture.store.conversation(id: chatID)?.selectedPath().map(\.id) == [parent])
        #expect(await service.requests.count == 1)
        #expect(abs(composerBottom() - bottom) <= 1)

        type("Keep this draft")
        try #require(buttons("Remove").first).performClick(nil)
        try await wait(in: panel) { buttons("Send Now").isEmpty && buttons("Undo").count == 1 }
        try #require(buttons("Undo").first).performClick(nil)
        try await wait(in: panel) { session.queuedMessage?.version == queued && buttons("Send Now").count == 1 }
        try #require(panel.makeFirstResponder(composer))
        composer.keyDown(with: key("\r", code: 36, flags: .command, in: panel))
        try await wait(in: panel) {
            session.transcript?.thread.selectedPath().last?.id == queued.id
                && session.transcript?.thread.selectedPath().last?.reply?.state == .done
        }
        await runner.waitForReply(in: chatID)
        #expect(panel.firstResponder === composer)
        #expect(composer.string == "Keep this draft")
        #expect(panel.frame.minY == panelBottom)
        #expect(abs(composerBottom() - bottom) <= 1)
        #expect(await service.requests.count == 2)
        #expect(await service.cancellations == Array(service.requests.prefix(1)))
        let reopened = try await fixture.reopened()
        let saved = try #require(try await reopened.conversation(id: chatID))
        #expect(saved.selectedPath().map(\.id) == [parent, queued.id])
        #expect(saved.turns.last?.parentVersionID == parent)
        #expect(saved.selectedPath().first?.reply?.state == .stopped)
        #expect(saved.selectedPath().first?.reply?.text == "First partial")
        #expect(saved.selectedPath().last?.text == "When is it due?")
        await reopened.close()
    }

    @Test(arguments: [true, false])
    func panelSendUsesTheCurrentAskModelOrSearchesWithoutOne(hasQualifiedModels: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let defaults = LibraryTestStore.defaults()
        let main = ModelRegistry.qwen35_4B
        let preferred = ModelRegistry.qwen35_9B
        defaults.set(main.id, forKey: LanguageModelCoordinator.mainModelKey)
        let specs = [main, preferred]
        let checks = Dictionary(
            uniqueKeysWithValues: specs.map {
                (LanguageModelCoordinator.checkKey($0), QuickCheckResult(passed: hasQualifiedModels, stages: [:]))
            })
        defaults.set(try JSONEncoder().encode(checks), forKey: LanguageModelCoordinator.quickChecksKey)
        let models = LanguageModelCoordinator(
            client: UnusedService(), installs: ModelInstalls(specs),
            probes: LanguageModelCoordinatorTests().probes(), defaults: defaults)
        let service = RecordingService()
        let runner = AskRunner(store: fixture.store, service: service, tier: .gigabytes16)
        let mainSession = AskSession(store: fixture.store, runner: runner, languageModels: models)
        let panelSession = AskSession(store: fixture.store, runner: runner, languageModels: models)
        let controller = QuickAskController(
            session: panelSession, visibleFrame: { CGRect(x: 100, y: 40, width: 1512, height: 940) },
            dictationKey: { "Fn" }, present: { _ in }, openInHalo: { _, _ in false })
        defer { controller.hide() }
        controller.summon()
        let panel = controller.panel
        let composer = try await field(in: panel)
        #expect(panelSession.modelID == (hasQualifiedModels ? main.id : nil))
        mainSession.chooseModel(preferred.id)
        #expect(mainSession.modelID == (hasQualifiedModels ? preferred.id : nil))
        #expect(panelSession.modelID == (hasQualifiedModels ? preferred.id : nil))
        #expect(models.mainModelID == (hasQualifiedModels ? main.id : nil))

        composer.insertText("What did we plan?", replacementRange: NSRange(location: NSNotFound, length: 0))
        composer.keyDown(with: key("\r", code: 36, in: panel))
        let expectedState: AskReplyState = hasQualifiedModels ? .done : .searchOnly
        try await wait(in: panel) {
            panelSession.transcript?.thread.selectedPath().first?.reply?.state == expectedState
        }
        let chatID = try #require(controller.chatID)
        await runner.waitForReply(in: chatID)
        let saved = try #require(try await fixture.store.conversation(id: chatID)?.selectedPath().first)
        #expect(saved.reply?.state == expectedState)
        #expect(saved.reply?.modelID == (hasQualifiedModels ? preferred.id : nil))
        #expect(await service.boundModels == (hasQualifiedModels ? [preferred.id] : []))
    }

    private final class ModelInstalls: LanguageModelInstalls {
        let readiness: [ModelSpec.ID: ModelReadiness]
        let isGuardHeld = false

        init(_ specs: [ModelSpec]) {
            readiness = Dictionary(uniqueKeysWithValues: specs.map { ($0.id, .ready(URL(filePath: "/fixture"))) })
        }

        func register(_ specs: [ModelSpec]) {}
        func guardChanges() -> AsyncStream<Bool> { AsyncStream { $0.finish() } }
    }

    private actor RecordingService: AskStreamingService {
        private(set) var boundModels: [ModelSpec.ID] = []

        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            let id = try #require(request.expectedModelID)
            boundModels.append(id)
            #expect(request.role == .agent)
            return .init(text: "Synthetic answer", finish: .stop, stats: .init(modelID: id))
        }

        func cancel(requestID: UUID) async {}
    }

    /// The panel's style and flags (composer spec section 9) and, at the height cap, adding a card keeps the top
    /// edge where it was: the panel grows upward until the cap and then the transcript scrolls.
    @Test func panelAtTheCapKeepsItsTopEdgeWhenACardIsAdded() async throws {
        _ = NSApplication.shared
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let file = fixture.support.appending(path: "plan.txt")
        try Data("Synthetic plan".utf8).write(to: file)
        let runner = AskRunner(store: fixture.store, service: SearchOnlyService(), tier: .essentials)
        let session = AskSession(store: fixture.store, runner: runner, chooseFiles: { _ in [file] })
        // A short visible frame: bottom 160, cap 328, so a chat reaches the cap at once.
        let controller = QuickAskController(
            session: session, visibleFrame: { CGRect(x: 0, y: 0, width: 1280, height: 500) },
            dictationKey: { "Fn" }, present: { _ in }, openInHalo: { _, _ in false })
        let panel = controller.panel
        defer { controller.hide() }
        #expect(panel.styleMask == [.nonactivatingPanel, .borderless, .fullSizeContentView])
        #expect(panel.isFloatingPanel && panel.level == .floating)
        #expect(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        #expect(panel.collectionBehavior.contains(.moveToActiveSpace))
        controller.summon()
        let composer = try await field(in: panel)
        composer.insertText("What did we plan?", replacementRange: NSRange(location: NSNotFound, length: 0))
        composer.keyDown(with: key("\r", code: 36, in: panel))
        try await wait(in: panel) { session.transcript?.thread.selectedPath().first?.reply?.state == .searchOnly }
        try await wait(in: panel) { panel.frame.height == 328 }
        let top = panel.frame.maxY
        #expect(panel.frame.minY == 160)
        #expect(panel.performKeyEquivalent(with: key("a", code: 0, flags: [.shift, .command], in: panel)))
        try await wait(in: panel) { session.draftFiles.count == 1 }
        panel.contentView?.layoutSubtreeIfNeeded()
        #expect(abs(panel.frame.maxY - top) <= 1)
        #expect(panel.frame.minY == 160)
    }

    /// ⌘. in the panel stops the reply writing in its chat and keeps the partial text.
    @Test func commandPeriodStopsTheWritingReply() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let service = HeldFirstReply()
        let runner = AskRunner(store: fixture.store, service: service, tier: .essentials)
        let session = AskSession(
            store: fixture.store, runner: runner,
            resolveModel: { .init(id: HardwareModelTiers.qwen4B, contextTokens: 4096) })
        let controller = QuickAskController(
            session: session, visibleFrame: { CGRect(x: 100, y: 40, width: 1512, height: 940) },
            dictationKey: { "Fn" }, present: { _ in }, openInHalo: { _, _ in false })
        defer { controller.hide() }
        let panel = controller.panel
        #expect(!panel.performKeyEquivalent(with: key(".", code: 47, flags: .command, in: panel)))
        controller.summon()
        let composer = try await field(in: panel)
        composer.insertText("What is the plan?", replacementRange: NSRange(location: NSNotFound, length: 0))
        composer.keyDown(with: key("\r", code: 36, in: panel))
        try await wait(in: panel) { session.preview?.text == "First partial" }
        let chatID = try #require(controller.chatID)
        #expect(panel.performKeyEquivalent(with: key(".", code: 47, flags: .command, in: panel)))
        await runner.waitForReply(in: chatID)
        try await wait(in: panel) { session.transcript?.thread.selectedPath().first?.reply?.state == .stopped }
        #expect(session.transcript?.thread.selectedPath().first?.reply?.text == "First partial")
        #expect(await service.cancellations.count == 1)
    }

    /// The composer advertises ⌘. and ⇧⌘A in both hosts, so the main window's Ask menu carries them too.
    @Test func mainWindowAskMenuStopsTheReplyAndAttachesFiles() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let service = HeldFirstReply()
        let runner = AskRunner(store: fixture.store, service: service, tier: .essentials)
        var chooserWindows: [NSWindow] = []
        let session = AskSession(
            store: fixture.store, runner: runner,
            chooseFiles: { window in
                chooserWindows.append(window)
                return []
            },
            resolveModel: { .init(id: HardwareModelTiers.qwen4B, contextTokens: 4096) })
        let library = LibraryWindowModel(
            store: fixture.store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        let controller = MainWindowController(model: library, ask: session)
        let window = controller.window
        window.setFrameAutosaveName("")
        window.orderFrontRegardless()
        defer { window.close() }
        let menu = MainMenu.make(registry: library.state.registry)
        func item(_ title: String) throws -> NSMenuItem {
            try #require(ShortcutCollisions.items(in: menu).first { $0.title == title })
        }
        let stop = try item("Stop Reply")
        let attach = try item("Attach Files…")
        #expect(stop.keyEquivalent == "." && stop.keyEquivalentModifierMask == .command)
        #expect(attach.keyEquivalent == "a" && attach.keyEquivalentModifierMask == [.shift, .command])
        #expect(!controller.validateMenuItem(stop))
        #expect(controller.validateMenuItem(attach))

        controller.attachAskFiles(attach)
        try await wait(in: window) { chooserWindows.count == 1 }
        #expect(chooserWindows.first === window)

        let composer = try await field(in: window)
        composer.insertText("What is the plan?", replacementRange: NSRange(location: NSNotFound, length: 0))
        composer.keyDown(with: key("\r", code: 36, in: window))
        try await wait(in: window) { session.preview?.text == "First partial" }
        let chatID = try #require(session.transcript?.thread.id)
        try await wait(in: window) { controller.validateMenuItem(stop) }
        controller.stopAskReply(stop)
        await runner.waitForReply(in: chatID)
        try await wait(in: window) { session.transcript?.thread.selectedPath().first?.reply?.state == .stopped }
        #expect(session.transcript?.thread.selectedPath().first?.reply?.text == "First partial")
        #expect(await service.cancellations.count == 1)
        #expect(!controller.validateMenuItem(stop))
    }

    private func key(
        _ text: String, code: UInt16, flags: NSEvent.ModifierFlags = [], in window: NSWindow
    ) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: text,
            charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
    }

    private func field(in window: NSWindow) async throws -> AskComposerTextView {
        func find(_ view: NSView) -> AskComposerTextView? {
            (view as? AskComposerTextView) ?? view.subviews.lazy.compactMap { find($0) }.first
        }
        let root = try #require(window.contentView)
        try await wait(in: window) { find(root) != nil }
        return try #require(find(root))
    }

    private func wait(
        in window: NSWindow, sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + waitLimit(.seconds(4))
        repeat {
            window.contentView?.layoutSubtreeIfNeeded()
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        } while ContinuousClock.now < deadline
        try #require(condition(), sourceLocation: sourceLocation)
    }

    actor NewChatHeldReply {
        let release: AsyncStream<Void>
        private(set) var cancellations: [UUID] = []

        init(release: AsyncStream<Void>) { self.release = release }

        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            onEvent(.init(requestID: request.id, sequence: 0, kind: .text("Working")))
            for await _ in release {}
            try Task.checkCancellation()
            return .init(text: "Finished", finish: .stop, stats: .init(modelID: HardwareModelTiers.qwen4B))
        }

        func cancel(requestID: UUID) async { cancellations.append(requestID) }
    }

    private actor HeldFirstReply: AskStreamingService {
        private(set) var requests: [UUID] = []
        private(set) var cancellations: [UUID] = []

        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            requests.append(request.id)
            if requests.count == 1 {
                onEvent(.init(requestID: request.id, sequence: 0, kind: .text("First partial")))
                try await Task.sleep(for: waitLimit(.seconds(10)))
                Issue.record("First reply should be stopped by Command-Return")
            }
            return .init(text: "Second reply", finish: .stop, stats: .init(modelID: HardwareModelTiers.qwen4B))
        }

        func cancel(requestID: UUID) async { cancellations.append(requestID) }
    }

    @MainActor private final class ComposerFileDrag: NSObject, NSDraggingInfo {
        let draggingDestinationWindow: NSWindow?
        let draggingSourceOperationMask: NSDragOperation = .copy
        let draggingLocation = NSPoint.zero
        let draggedImageLocation = NSPoint.zero
        let draggedImage: NSImage? = nil
        let draggingPasteboard = NSPasteboard.withUniqueName()
        let draggingSource: Any? = nil
        let draggingSequenceNumber = 1
        var draggingFormation: NSDraggingFormation = .none
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 0
        let springLoadingHighlight: NSSpringLoadingHighlight = .none

        init(window: NSWindow) { draggingDestinationWindow = window }

        func slideDraggedImage(to screenPoint: NSPoint) {}

        func resetSpringLoading() {}
        func enumerateDraggingItems(
            options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?, classes classArray: [AnyClass],
            searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
            using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
        ) {}
    }

    private actor SearchOnlyService: AskStreamingService {
        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            Issue.record("Search-only Quick Ask called the language model")
            throw LLMServiceError.cancelled
        }

        func cancel(requestID: UUID) async {}
    }
}

/// Apart from the actor, for the reason `AskRememberTests.Model` gives.
extension QuickAskPanelTests.NewChatHeldReply: AskStreamingService {}
