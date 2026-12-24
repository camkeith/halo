import AppKit
import HaloCore
import HaloData
import HaloModels
import HaloPlatform
import HaloUI
import SwiftUI
import Testing

@testable import Halo

@Suite @MainActor struct AskSectionTests {
    @Test func showAllOpensSixthChatAndBackReturnsToTheList() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let now = Date.now
        var ids: [String] = []
        let titles = (1...6).map { "Orchard conversation \($0)" }
        for (index, title) in titles.enumerated() {
            let date = now.addingTimeInterval(-Double(index) * 60)
            let version = AskVersion(
                turnID: UUID().uuidString, ordinal: 1, text: title, sentAt: date,
                lookIn: .init(shipped: [.dictations]))
            let id = try await store.createConversation(firstVersion: version, attachments: [], at: date)
            ids.append(id)
        }
        let library = LibraryWindowModel(store: store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        let service = AskFirstSendTests.RecordingService()
        let session = AskSession(store: store, runner: AskRunner(store: store, service: service, tier: .essentials))
        let controller = MainWindowController(model: library, ask: session)
        let window = controller.window
        window.setFrameAutosaveName("")
        defer { window.close() }
        let content = try #require(window.contentView)

        try await AskFirstSendTests.waitForAsk { session.recent.map(\.id) == Array(ids.prefix(5)) }
        try await AskFirstSendTests.waitForAsk {
            Self.button("Show All", in: content) != nil
                && titles.prefix(5).allSatisfy { Self.button($0, in: content) != nil }
        }
        let showAll = try #require(Self.button("Show All", in: content))
        #expect(Self.button(titles[5], in: content) == nil)
        #expect(showAll.accessibilityPerformPress())
        try await AskFirstSendTests.waitForAsk { titles.allSatisfy { Self.button($0, in: content) != nil } }
        let sixth = try #require(Self.button(titles[5], in: content))
        #expect(sixth.accessibilityPerformPress())
        try await AskFirstSendTests.waitForAsk {
            session.transcript?.thread.id == ids[5] && allViews(in: content).contains { $0 is AskThreadView }
        }
        #expect(session.transcript?.thread.selectedPath().first?.text == titles[5])
        library.perform(.back)
        try await AskFirstSendTests.waitForAsk { Self.button(titles[5], in: content) != nil }
        library.perform(.back)
        try await AskFirstSendTests.waitForAsk { Self.button("Show All", in: content) != nil }
        #expect(library.state.path.isEmpty)
        #expect(Self.button(titles[5], in: content) == nil)
        #expect(await service.requests == 0)
    }

    static func button(_ label: String, in content: NSView) -> (any NSAccessibilityProtocol)? {
        content.layoutSubtreeIfNeeded()
        var pending: [Any] = [content]
        var visited = Set<ObjectIdentifier>()
        while let next = pending.popLast() {
            guard let element = next as? any NSAccessibilityProtocol,
                visited.insert(ObjectIdentifier(element)).inserted
            else { continue }
            if element.accessibilityRole() == .button, element.accessibilityLabel() == label {
                return element
            }
            pending.append(contentsOf: element.accessibilityChildren() ?? [])
            if let view = element as? NSView { pending.append(contentsOf: view.subviews) }
        }
        return nil
    }
}

@Suite(.serialized) @MainActor struct AskLandingStarterTests {
    @Test(arguments: [
        (true, false, "Ask reads your notes on this Mac."),
        (false, true, "Ask reads your meetings on this Mac."),
        (true, true, "Ask reads your meetings and notes on this Mac."),
    ])
    func landingNamesAvailableSourcesWithoutDictations(
        hasNotes: Bool, hasMeetings: Bool, introduction: String
    ) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        if hasNotes {
            _ = try await store.insertNote(
                title: "Cameron's orchard plan", body: "Jon will review it.", createdAt: .now)
        }
        if hasMeetings {
            _ = try await store.insertMeeting(title: "Orchard check-in with Jon", createdAt: .now)
        }
        let library = LibraryWindowModel(store: store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        let service = AskFirstSendTests.RecordingService()
        let session = AskSession(store: store, runner: AskRunner(store: store, service: service, tier: .essentials))
        let owner = AskOwnerView(session: session, library: library, dictations: nil)
        let state = owner.landingState(starters: [])
        #expect(state.hasLibraryItems)
        #expect(state.introduction == introduction)
    }

    @Test(arguments: [false, true]) func landingStarterFillsTheComposerWithoutSending(hasDictations: Bool) async throws
    {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let yesterday = try #require(calendar.date(byAdding: .hour, value: -12, to: today))
        let quote = "Yesterday we approved the orchard plan."
        var sourceID: String?
        if hasDictations {
            sourceID = try await store.insertDictation(
                rawText: quote, cleanedText: nil, bundleID: nil, createdAt: yesterday)
            _ = try await store.insertDictation(
                rawText: "Today we reviewed the greenhouse.", cleanedText: nil, bundleID: nil, createdAt: today)
        }
        let library = LibraryWindowModel(store: store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        let service = AskFirstSendTests.RecordingService()
        let session = AskSession(store: store, runner: AskRunner(store: store, service: service, tier: .essentials))
        let controller = MainWindowController(model: library, ask: session)
        let window = controller.window
        window.setFrameAutosaveName("")
        defer { window.close() }
        let content = try #require(window.contentView)
        let question = "Summarize yesterday's dictations"
        try await AskFirstSendTests.waitForAsk {
            content.layoutSubtreeIfNeeded()
            return allViews(in: content).contains { $0 is AskComposerTextView }
        }
        guard let sourceID else {
            #expect(starterButton(in: content, label: question) == nil)
            #expect(starterButton(in: content, label: "What did I dictate this morning?") == nil)
            #expect(try await store.recentConversations(limit: 1).isEmpty)
            #expect(await service.requests == 0)
            return
        }
        try await AskFirstSendTests.waitForAsk { starterButton(in: content, label: question) != nil }
        let starter = try #require(starterButton(in: content, label: question))
        #expect(starter.accessibilityRole() == .button)
        #expect(starter.accessibilityPerformPress())
        let composer = try #require(allViews(in: content).compactMap { $0 as? AskComposerTextView }.first)
        try await AskFirstSendTests.waitForAsk { composer.string == question && window.firstResponder === composer }
        #expect(library.state.path.isEmpty)
        #expect(try await store.recentConversations(limit: 1).isEmpty)

        composer.keyDown(with: Key.returnKey.event(in: window))
        try await AskFirstSendTests.waitForAsk {
            session.transcript?.thread.selectedPath().first?.reply?.state == .searchOnly
        }
        let thread = try #require(session.transcript?.thread)
        let version = try #require(thread.selectedPath().first)
        #expect(version.text == question)
        let details = try await store.replyDetails(conversationID: thread.id)[version.id]
        #expect(details?.sources.map(\.itemID) == [sourceID])
        #expect(details?.sources.map(\.excerpt) == [quote])
        #expect(await service.requests == 0)
    }

    private func starterButton(in content: NSView, label: String) -> NSButton? {
        content.layoutSubtreeIfNeeded()
        return allViews(in: content).compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == label }
    }
}

@Suite(.serialized) @MainActor struct AskSettingsTests {
    @Test func getModelSelectsTierRow() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let quote = "We promised Dev the deck."
        let item = try await fixture.store.insertDictation(
            rawText: quote, cleanedText: nil, bundleID: nil, createdAt: .now)
        let service = AskFirstSendTests.RecordingService()
        let library = LibraryWindowModel(
            store: fixture.store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        let runner = AskRunner(store: fixture.store, service: service, tier: .essentials)
        let modelRoot = URL(filePath: NSTemporaryDirectory()).appending(path: "ask-models-\(UUID())")
        defer { try? FileManager.default.removeItem(at: modelRoot) }
        let fileSource = CountingFileSource()
        let egress = ModelEgressSettings(defaults: LibraryTestStore.defaults()).policy
        let modelStore = ModelStore(
            root: modelRoot, source: fileSource, egress: egress, availableCapacity: { _ in Int64.max })
        let resources = ResourceCoordinator(store: modelStore, models: [])
        let models = LanguageModelCoordinator(
            client: UnusedService(), installs: resources,
            probes: LanguageModelCoordinatorTests().probes(memory: 24 * HardwareModelTiers.gibibyte),
            defaults: LibraryTestStore.defaults())
        let settingsWorld = SettingsWindowTests.FakeWorld()
        var sources = SettingsWindowTests.sources(settingsWorld)
        sources.languageModels = models
        sources.coordinator = resources
        let settings = SettingsWindowController(sources: sources)
        defer { settings.window?.close() }
        var modelIDs: [ModelSpec.ID] = []
        let session = AskSession(
            store: fixture.store, runner: runner, languageModels: models,
            openModels: { id in
                modelIDs.append(id)
                settings.show(tab: "Models", selectingModel: id)
            })
        let controller = MainWindowController(model: library, ask: session)
        let window = controller.window
        window.setFrameAutosaveName("")
        defer { window.close() }
        let content = try #require(window.contentView)
        func views() -> [NSView] {
            content.layoutSubtreeIfNeeded()
            return allViews(in: content)
        }
        try await AskFirstSendTests.waitForAsk { views().contains { $0 is AskComposerTextView } }
        let composer = try #require(views().compactMap { $0 as? AskComposerTextView }.first)
        try #require(window.makeFirstResponder(composer))
        let question = "What did we promise Dev?"
        composer.insertText(question, replacementRange: NSRange(location: NSNotFound, length: 0))
        composer.keyDown(with: Key.returnKey.event(in: window))
        try await AskFirstSendTests.waitForAsk {
            session.transcript?.thread.selectedPath().first?.reply?.state == .searchOnly
                && views().contains { $0.toolTip?.contains(quote) == true }
        }
        func getModel() -> NSButton? {
            views().compactMap { $0 as? NSButton }.first { $0.title == "Get Model…" }
        }
        #expect(settings.window == nil)
        #expect(modelIDs.isEmpty)
        let button = try #require(getModel(), "The search-only thread offers Get Model in its composer")
        button.performClick(nil)
        #expect(modelIDs == [HardwareModelTiers.qwen9B])
        let tabs = try #require(settings.window?.contentViewController as? NSTabViewController)
        #expect(tabs.tabViewItems[tabs.selectedTabViewItemIndex].label == "Models")
        #expect(settings.selectedLanguageModel == HardwareModelTiers.qwen9B)
        let input = LanguageModelFacts.live(models, resources: resources).input
        let displayed = LanguageModelsViewState.make(input, selectedID: settings.selectedLanguageModel)
        #expect(displayed.rows.map(\.id) == [HardwareModelTiers.qwen9B])
        #expect(displayed.rows.first?.actions == [.download])
        #expect(displayed.showsLeavesMac)
        #expect(settingsWorld.downloads.isEmpty)
        #expect(resources.readiness[HardwareModelTiers.qwen9B] == .missing)
        #expect(fileSource.count == 0)
        let transcript = try #require(session.transcript)
        let version = try #require(transcript.thread.selectedPath().first)
        #expect(version.text == question)
        #expect(transcript.replies[version.id]?.sources.map(\.itemID) == [item])
        #expect(await service.requests == 0)
    }
}

@Suite @MainActor struct AskAdmissionStatusTests {
    @Test func mountedQueueShowsItsPredecessorAndCancelMovesTheNextChatUp() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let service = HeldStreams()
        let admissionTime = Date.now.addingTimeInterval(-60)
        let runner = AskRunner(store: store, service: service, tier: .essentials, now: { admissionTime })
        defer { Task { await runner.stopAll() } }
        let library = LibraryWindowModel(store: store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        let session = AskSession(store: store, runner: runner)
        let controller = MainWindowController(model: library, ask: session)
        let window = controller.window
        window.setFrameAutosaveName("")
        defer { window.close() }
        let content = try #require(window.contentView)
        let model = AskRunner.Model(id: HardwareModelTiers.qwen4B, contextTokens: 8_192)

        func send(_ title: String) async throws -> String {
            let version = AskVersion(
                turnID: UUID().uuidString, ordinal: 1, text: title, sentAt: .now,
                lookIn: .init(shipped: [.dictations]))
            let id = try await store.createConversation(firstVersion: version, attachments: [], at: .now)
            try await runner.enqueue(chatID: id, versionID: version.id, model: model)
            return id
        }

        let first = try await send("Orchard plan")
        try await waitFor { await service.requestCount == 1 }
        let cancelled = try await send("Greenhouse plan")
        try await waitFor { await runner.queuePosition(in: cancelled) == 1 }
        let next = try await send("Hedge plan")
        try await waitFor { await runner.queuePosition(in: next) == 2 }
        await session.refreshRecent()
        try await AskFirstSendTests.waitForAsk { self.element("Hedge plan", in: content) != nil }
        #expect(await service.requestCount == 1)
        try await AskFirstSendTests.waitForAsk {
            library.state.askWorkingCount == 3
                && self.value(of: "Hedge plan", in: content).contains("Waiting · starts after Greenhouse plan · #2")
                && self.value(of: "Orchard plan", in: content).contains("Writing · 1:")
        }
        #expect(!value(of: "Hedge plan", in: content).contains("Writing ·"))

        let waiting = try #require(element("Greenhouse plan", in: content))
        #expect(waiting.accessibilityPerformPress())
        try await AskFirstSendTests.waitForAsk {
            session.transcript?.thread.id == cancelled && self.element("Cancel", in: content) != nil
        }
        #expect(element("Halo", in: content, containing: "Waiting · starts after Orchard plan · #1") != nil)
        let cancel = try #require(element("Cancel", in: content))
        #expect(cancel.accessibilityPerformPress())
        try await waitFor {
            try await store.conversation(id: cancelled)?.selectedPath().first?.reply?.state == .stopped
        }
        #expect(await service.requestCount == 1)
        library.perform(.back)
        try await AskFirstSendTests.waitForAsk {
            library.state.askWorkingCount == 2
                && self.value(of: "Hedge plan", in: content).contains("Waiting · starts after Orchard plan · #1")
        }
        await service.finishFirst()
        await runner.waitForReply(in: first)
        try await waitFor { await service.requestCount == 2 }
        try await AskFirstSendTests.waitForAsk {
            library.state.askWorkingCount == 1 && self.value(of: "Hedge plan", in: content).contains("Writing · 1:")
        }
        #expect(!value(of: "Orchard plan", in: content).contains("Writing ·"))
        #expect(!value(of: "Hedge plan", in: content).contains("Waiting"))
        await service.finishFirst()
        await runner.waitForReply(in: next)
        try await AskFirstSendTests.waitForAsk { library.state.askWorkingCount == 0 }
    }

    private func waitFor(
        _ condition: () async throws -> Bool, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let deadline = ContinuousClock.now + waitLimit(.seconds(4))
        while try await !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        let ready = try await condition()
        try #require(ready, sourceLocation: sourceLocation)
    }

    private func value(of label: String, in content: NSView) -> String {
        element(label, in: content)?.accessibilityValue() as? String ?? ""
    }

    private func element(
        _ label: String, in content: NSView, containing value: String? = nil
    ) -> (any NSAccessibilityProtocol)? {
        content.layoutSubtreeIfNeeded()
        var pending: [Any] = [content]
        var visited = Set<ObjectIdentifier>()
        while let next = pending.popLast() {
            guard let element = next as? any NSAccessibilityProtocol,
                visited.insert(ObjectIdentifier(element)).inserted
            else { continue }
            if element.accessibilityLabel() == label,
                value.map({ (element.accessibilityValue() as? String)?.contains($0) == true }) ?? true
            {
                return element
            }
            pending.append(contentsOf: element.accessibilityChildren() ?? [])
            if let view = element as? NSView { pending.append(contentsOf: view.subviews) }
        }
        return nil
    }

    private actor HeldStreams: AskStreamingService {
        private(set) var requestCount = 0
        private var waiters: [(UUID, CheckedContinuation<Void, Never>)] = []

        func streamAsk(
            _ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void
        ) async throws -> LLMResult {
            requestCount += 1
            onEvent(.init(requestID: request.id, sequence: 0, kind: .phase(.writing)))
            await withCheckedContinuation { waiters.append((request.id, $0)) }
            return .init(text: "Done.", finish: .stop, stats: .init(modelID: HardwareModelTiers.qwen4B))
        }

        func finishFirst() {
            if !waiters.isEmpty { waiters.removeFirst().1.resume() }
        }

        func cancel(requestID: UUID) {
            if let index = waiters.firstIndex(where: { $0.0 == requestID }) {
                waiters.remove(at: index).1.resume()
            }
        }
    }
}

@Suite @MainActor struct AskPausedStatusTests {
    @Test func bothMountedRepliesShowDictationPauseAndResumeInPlace() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let service = HeldReplies()
        let runner = AskRunner(store: store, service: service, tier: .gigabytes16)
        defer { Task { await runner.stopAll() } }
        let model = AskRunner.Model(id: HardwareModelTiers.qwen4B, contextTokens: 8_192)
        let library = LibraryWindowModel(store: store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        let session = AskSession(store: store, runner: runner)
        let window = MainWindowController(model: library, ask: session).window
        window.setFrameAutosaveName("")
        defer { window.close() }
        // What VoiceOver reads in the conversation: on macOS 27 a reply's value reaches an accessibility client but
        // not an in-process walk of the views (issue #209).
        let client = AccessibilityClientWindow(window)
        for _ in 0..<20 where !window.isOnActiveSpace { try await Task.sleep(for: .milliseconds(50)) }
        guard window.isOnActiveSpace else {
            withOffSpaceKnownIssue(window) { Issue.record("The accessibility client cannot list the window") }
            return
        }
        func hasMountedCopy(_ text: String) -> Bool { client.contains(text, inside: "AXScrollArea(Conversation)") }
        func reading() -> String { client.texts(inside: "AXScrollArea(Conversation)").joined(separator: " | ") }
        let paused = "Paused while you dictate"
        let partial = "The first part of the answer."
        var chats: [String] = []
        for question in ["What happened to the orchard?", "What happened to the greenhouse?"] {
            let version = AskVersion(
                turnID: UUID().uuidString, ordinal: 1, text: question, sentAt: .now,
                lookIn: .init(shipped: [.dictations]))
            let chat = try await store.createConversation(firstVersion: version, attachments: [], at: .now)
            chats.append(chat)
            try await runner.enqueue(chatID: chat, versionID: version.id, model: model)
        }
        try #require(await service.waitUntilBothStarted())
        // Hold and release actual guard state at the fake service boundary. No audio or model is started.
        let dictation = UUID()
        let start = ContinuousClock.now
        await service.holdGuard(session: dictation, at: start)
        func waitForCopy(_ text: String, in chat: String) async throws {
            do {
                try await AskFirstSendTests.waitForAsk { session.transcript?.thread.id == chat && hasMountedCopy(text) }
            } catch {
                Issue.record("The conversation reads: \(reading())")
                throw error
            }
        }
        for chat in chats {
            library.state.open(.item(.chat, chat))
            try await waitForCopy(partial, in: chat)
            try await waitForCopy(paused, in: chat)
        }
        await service.releaseGuard(session: dictation, at: start)
        for chat in chats.reversed() {
            library.state.open(.item(.chat, chat))
            try await waitForCopy(partial + " Now it continues.", in: chat)
            #expect(!hasMountedCopy(paused))
        }
        await service.finish()
        for chat in chats { await runner.waitForReply(in: chat) }
    }

    private actor HeldReplies: AskStreamingService {
        private var sinks: [UUID: @Sendable (LLMStreamEvent) -> Void] = [:]
        private var held: [UUID: CheckedContinuation<Void, Never>] = [:]
        private var guardState = DictationGuard()
        private var sequence = 0

        func streamAsk(
            _ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void
        ) async throws -> LLMResult {
            sinks[request.id] = onEvent
            onEvent(.init(requestID: request.id, sequence: 0, kind: .text("The first part of the answer.")))
            await withCheckedContinuation { held[request.id] = $0 }
            sinks.removeValue(forKey: request.id)
            return .init(
                text: "The first part of the answer. Now it continues.", finish: .stop,
                stats: .init(modelID: HardwareModelTiers.qwen4B))
        }

        func waitUntilBothStarted() async -> Bool {
            let deadline = ContinuousClock.now + waitLimit(.seconds(4))
            while held.count != 2, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(10))
            }
            return held.count == 2
        }

        func holdGuard(session: UUID, at instant: ContinuousClock.Instant) {
            guardState.keyDown(session: session)
            if guardState.isHeld(at: instant) { emit(.phase(.pausedForDictation)) }
        }

        func releaseGuard(session: UUID, at instant: ContinuousClock.Instant) {
            guardState.settled(session: session, at: instant)
            if !guardState.isHeld(at: instant + DictationGuard.holdOver) {
                emit(.phase(.writing))
                emit(.text(" Now it continues."))
            }
        }

        private func emit(_ kind: LLMStreamEvent.Kind) {
            sequence += 1
            for (id, sink) in sinks { sink(.init(requestID: id, sequence: sequence, kind: kind)) }
        }

        func finish() {
            for waiter in held.values { waiter.resume() }
            held.removeAll()
        }

        func cancel(requestID: UUID) async { held.removeValue(forKey: requestID)?.resume() }
    }
}

@Suite(.serialized) @MainActor struct ComposerDictationTests {
    @Test(arguments: [false, true])
    func dictationInsertsAtTheCaretInTheKeyComposer(quickAsk: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let defaults = LibraryTestStore.defaults()
        let library = LibraryWindowModel(store: fixture.store, registry: .shipping, defaults: defaults)
        await library.storeOpened()
        library.state.select(.section(.ask))
        let runner = AskRunner(store: fixture.store, service: AskFirstSendTests.RecordingService(), tier: .essentials)
        let mainSession = AskSession(store: fixture.store, runner: runner)
        let panelSession = AskSession(store: fixture.store, runner: runner)
        let main = MainWindowController(model: library, ask: mainSession)
        main.window.setFrameAutosaveName("")
        let panel = QuickAskController(
            session: panelSession, visibleFrame: { CGRect(x: 0, y: 0, width: 1512, height: 940) },
            dictationKey: { "Fn" }, present: { _ in }, openInHalo: { _, _ in false })
        defer {
            panel.hide()
            main.window.close()
        }
        panel.summon()
        let mainField = try await composer(in: main.window)
        let panelField = try await composer(in: panel.panel)
        try #require(main.window.makeFirstResponder(mainField))
        try #require(panel.panel.makeFirstResponder(panelField))
        // Both fields remember their responder status; only the key window may receive dictation.
        let focus = KeyWindow()
        focus.window = quickAsk ? panel.panel : main.window
        let field = quickAsk ? panelField : mainField
        let session = quickAsk ? panelSession : mainSession
        let otherSession = quickAsk ? mainSession : panelSession
        field.insertText("the  today", replacementRange: NSRange(location: 0, length: 0))
        field.setSelectedRange(NSRange(location: 4, length: 0))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let changeCount = board.changeCount
        let dictation = makeDictation(defaults: defaults, board: board)
        defer { dictation.stopListening() }
        AskComposerDictation.install(on: dictation, main: { main }, quickAsk: { panel }, isKey: { $0 === focus.window })

        dictation.startFromMenu()
        try #require(dictation.presenter == .composer)
        dictation.stop()
        try await AskFirstSendTests.waitForAsk { dictation.lastOutcome != nil }
        #expect(dictation.lastOutcome == .inserted(.verified))
        #expect(field.string == "the blue deck today")
        #expect(session.draft == "the blue deck today")
        #expect(otherSession.draft.isEmpty)
        #expect(board.changeCount == changeCount)

        let target = try #require(dictation.inProcessTarget?())
        focus.window = quickAsk ? main.window : panel.panel
        let otherTarget = try #require(dictation.inProcessTarget?())
        #expect(otherTarget.id != target.id)
        #expect(!target.insert("stale", []))
        focus.window = nil
        #expect(dictation.inProcessTarget?() == nil)
    }

    @Test(arguments: [false, true])
    func dockedMicDictatesWithoutSendingAndEscapeCancels(quickAsk: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let defaults = LibraryTestStore.defaults()
        let library = LibraryWindowModel(store: fixture.store, registry: .shipping, defaults: defaults)
        await library.storeOpened()
        library.state.select(.section(.ask))
        let runner = AskRunner(store: fixture.store, service: AskFirstSendTests.RecordingService(), tier: .essentials)
        let session = AskSession(
            store: fixture.store, runner: runner,
            checkSpeechStatus: { .init(engines: [.ultra: .notInstalled], appleLanguages: [.en]) },
            openSpeechModels: { Issue.record("Available Apple speech is a valid fallback") })
        let main = quickAsk ? nil : MainWindowController(model: library, ask: session)
        let panel =
            quickAsk
            ? QuickAskController(
                session: session, visibleFrame: { CGRect(x: 0, y: 0, width: 1512, height: 940) },
                dictationKey: { "Fn" }, openInHalo: { _, _ in false }) : nil
        panel?.summon()
        let window = try #require(main?.window ?? panel?.panel)
        window.setFrameAutosaveName("")
        window.makeKeyAndOrderFront(nil)
        defer {
            panel?.hide()
            main?.window.close()
        }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let changeCount = board.changeCount
        let dictation = makeDictation(defaults: defaults, board: board)
        defer { dictation.stopListening() }
        AskComposerDictation.install(on: dictation, main: { main }, quickAsk: { panel }, isKey: { $0 === window })
        session.dictation = dictation

        let field = try await composer(in: window)
        field.insertText("First question", replacementRange: NSRange(location: 0, length: 0))
        field.keyDown(with: Key.returnKey.event(in: window))
        try await AskFirstSendTests.waitForAsk {
            session.transcript?.thread.selectedPath().first?.reply?.state == .searchOnly
        }
        let threadID = try #require(session.transcript?.thread.id)
        let docked = try await composer(in: window)
        try #require(window.makeFirstResponder(docked))
        docked.insertText("the  today", replacementRange: NSRange(location: 0, length: 0))
        docked.setSelectedRange(NSRange(location: 4, length: 0))

        try pressDockedMic(in: window, field: docked)
        try await AskFirstSendTests.waitForAsk {
            if case .listening = dictation.state { return dictation.presenter == .composer }
            return false
        }
        #expect(window.firstResponder === docked)
        docked.keyDown(with: Key.returnKey.event(in: window))
        try await AskFirstSendTests.waitForAsk { dictation.lastOutcome == .inserted(.verified) }
        #expect(dictation.lastTranscript?.text == "blue deck")
        #expect(docked.string == "the blue deck today")
        #expect(session.draft == "the blue deck today")
        #expect(try await fixture.store.conversation(id: threadID)?.turns.count == 1)

        try pressDockedMic(in: window, field: docked)
        try await AskFirstSendTests.waitForAsk {
            if case .listening = dictation.state { return true }
            return false
        }
        docked.keyDown(with: Key.escape.event(in: window))
        #expect(dictation.state == .idle)
        #expect(panel?.isPresented != false)
        #expect(session.draft == "the blue deck today")
        #expect(try await fixture.store.conversation(id: threadID)?.turns.count == 1)
        #expect(board.changeCount == changeCount)
    }

    @Test func outsideClickKeepsQuickAskDraftAndRunningReply() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let file = fixture.support.appending(path: "plan.txt")
        try Data("Synthetic plan".utf8).write(to: file)
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        let service = QuickAskPanelTests.NewChatHeldReply(release: release.stream)
        let runner = AskRunner(store: fixture.store, service: service, tier: .essentials)
        let session = AskSession(
            store: fixture.store, runner: runner, chooseFiles: { _ in [file] },
            resolveModel: { .init(id: HardwareModelTiers.qwen4B, contextTokens: 4096) })
        let controller = QuickAskController(
            session: session, visibleFrame: { CGRect(x: 0, y: 0, width: 1512, height: 940) },
            dictationKey: { "Fn" }, openInHalo: { _, _ in false })
        controller.summon()
        defer { controller.hide() }
        let panel = controller.panel
        let field = try await composer(in: panel)
        try #require(panel.makeFirstResponder(field))
        field.insertText("First question", replacementRange: NSRange(location: 0, length: 0))
        field.keyDown(with: Key.returnKey.event(in: panel))
        try await AskFirstSendTests.waitForAsk {
            session.preview?.text == "Working" && field.string.isEmpty && !session.isSending
        }
        let chat = try #require(controller.chatID)
        field.insertText("Keep this draft", replacementRange: NSRange(location: 0, length: 0))
        await session.attachFiles(in: panel)
        session.updateScope("chats")
        // Meetings ships too (add-ask D26): leave it out so the scope is the two-kind one this test reads.
        session.updateScope("meetings")
        try await AskFirstSendTests.waitForAsk { session.draftFiles.first != nil }
        let card = try #require(session.draftFiles.first?.id)

        let outside = MouseDestination(
            contentRect: CGRect(x: 12, y: 12, width: 40, height: 40), styleMask: .borderless,
            backing: .buffered, defer: false)
        defer { outside.orderOut(nil) }
        func send(_ type: NSEvent.EventType, to window: NSWindow) throws {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: type, location: CGPoint(x: 10, y: 10), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
            NSApp.sendEvent(event)
        }
        func clickOutside() throws {
            try send(.leftMouseDown, to: outside)
            try send(.leftMouseUp, to: outside)
        }
        panel.addChildWindow(outside, ordered: .above)
        try clickOutside()
        #expect(controller.isPresented)
        panel.removeChildWindow(outside)

        try send(.leftMouseDown, to: outside)
        try send(.leftMouseDragged, to: outside)
        #expect(controller.isPresented)
        try send(.leftMouseUp, to: panel)
        #expect(controller.isPresented)

        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let dictation = makeDictation(defaults: LibraryTestStore.defaults(), board: board)
        defer { dictation.stopListening() }
        session.dictation = dictation
        AskComposerDictation.install(on: dictation, main: { nil }, quickAsk: { controller }, isKey: { $0 === panel })
        try #require(panel.makeFirstResponder(field))
        let fieldID = try #require(controller.field.dictationFieldID)
        dictation.startFromComposer(fieldID: fieldID)
        try #require(dictation.composerFieldID == fieldID)
        try clickOutside()
        #expect(controller.isPresented)
        dictation.cancelFromComposer(fieldID: fieldID)

        try clickOutside()
        try #require(!controller.isPresented, "An ordinary outside click must hide Quick Ask")
        try #require(!panel.isVisible)
        try #require(controller.openChat(chat))
        #expect(field.string == "Keep this draft")
        #expect(session.draftFiles.map(\.id) == [card])
        #expect(session.scope.kinds == [.dictations, .notes])
        #expect(session.preview?.text == "Working")
        release.continuation.finish()
        await runner.waitForReply(in: chat)
        #expect(try await fixture.store.conversation(id: chat)?.selectedPath().first?.reply?.state == .done)
    }

    /// A Quick Ask reply that finishes after the panel hid posts the fixed toast; its Open reopens the original
    /// Quick Ask chat and retires the toast (add-ask D25).
    @Test func toastOpenReopensTheQuickAskChatAfterAnUnseenReply() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        let service = QuickAskPanelTests.NewChatHeldReply(release: release.stream)
        let panelTarget = QuickAskNoticeTarget()
        var toasts: [NoticeCenter.FeatureToast] = []
        var retired: [String] = []
        let notices = AskNotices(
            visibility: { .init(mainIsActiveAndKey: false, mainChat: panelTarget.chatID) },
            openChat: { id, quick in quick && panelTarget.panel?.openChat(id) == true },
            post: {
                toasts.append($0)
                return true
            },
            retire: { retired.append($0) })
        let runner = AskRunner(
            store: fixture.store, service: service, tier: .essentials,
            replyCompleted: { chat, title in notices.completed(chatID: chat, title: title) })
        let session = AskSession(
            store: fixture.store, runner: runner,
            resolveModel: { .init(id: HardwareModelTiers.qwen4B, contextTokens: 4096) })
        session.notices = notices
        let quick = QuickAskController(
            session: session, visibleFrame: { CGRect(x: 0, y: 0, width: 1512, height: 940) },
            dictationKey: { "Fn" }, present: { _ in }, openInHalo: { _, _ in false })
        panelTarget.panel = quick
        defer { quick.hide() }
        quick.summon()
        let field = try await composer(in: quick.panel)
        field.insertText("What did we decide?", replacementRange: NSRange(location: 0, length: 0))
        field.keyDown(with: Key.returnKey.event(in: quick.panel))
        try await AskFirstSendTests.waitForAsk { session.preview?.text == "Working" }
        let chat = try #require(quick.chatID)
        panelTarget.chatID = chat
        quick.newChat()
        quick.hide()
        release.continuation.finish()
        await runner.waitForReply(in: chat)
        let saved = try #require(try await fixture.store.conversation(id: chat))
        #expect(saved.selectedPath().last?.reply?.state == .done)
        #expect(notices.unread == [chat])
        let toast = try #require(toasts.last)
        #expect(toast.key == AskNotices.toastKey(chat))
        #expect(toast.title == "Answer ready")
        #expect(!toast.title.contains(saved.title))
        #expect(toast.primary?.perform() == true)
        #expect(quick.isPresented)
        #expect(quick.chatID == chat)
        #expect(notices.unread.isEmpty)
        #expect(notices.notice == nil)
        #expect(retired == [AskNotices.toastKey(chat)])
    }

    private final class QuickAskNoticeTarget {
        weak var panel: QuickAskController?
        var chatID: String?
    }

    private final class MouseDestination: NSWindow {
        override func sendEvent(_ event: NSEvent) {}
    }

    @Test(arguments: [false, true])
    func micWithoutPermissionShowsOpenSettings(quickAsk: Bool) async throws {
        try await checkMicRecovery(quickAsk: quickAsk, permission: .denied)
    }

    @Test(arguments: [false, true])
    func micWithoutSpeechModelShowsOpenModels(quickAsk: Bool) async throws {
        try await checkMicRecovery(quickAsk: quickAsk, permission: .granted)
    }

    private func checkMicRecovery(quickAsk: Bool, permission: MicrophoneAccess) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let defaults = LibraryTestStore.defaults()
        let library = LibraryWindowModel(store: fixture.store, registry: .shipping, defaults: defaults)
        await library.storeOpened()
        library.state.select(.section(.ask))
        let runner = AskRunner(store: fixture.store, service: AskFirstSendTests.RecordingService(), tier: .essentials)
        var settingsOpens = 0
        var modelsOpens = 0
        var speechChecks = 0
        let session = AskSession(
            store: fixture.store, runner: runner, openMicrophoneSettings: { settingsOpens += 1 },
            checkSpeechStatus: {
                speechChecks += 1
                return .init(engines: [.ultra: .notInstalled, .parakeetV2: .notInstalled], appleLanguages: [.fr])
            },
            openSpeechModels: { modelsOpens += 1 })
        let main = quickAsk ? nil : MainWindowController(model: library, ask: session)
        let panel =
            quickAsk
            ? QuickAskController(
                session: session, visibleFrame: { CGRect(x: 0, y: 0, width: 1512, height: 940) },
                dictationKey: { "Fn" }, openInHalo: { _, _ in false }) : nil
        panel?.summon()
        let window = try #require(main?.window ?? panel?.panel)
        window.setFrameAutosaveName("")
        window.makeKeyAndOrderFront(nil)
        defer {
            panel?.hide()
            main?.window.close()
        }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var history = DictationHistorySink.none
        history.willCapture = { Issue.record("Mic recovery must not begin a capture session") }
        let dictation = makeDictation(
            defaults: defaults, board: board, microphoneAccess: { permission }, history: history)
        defer { dictation.stopListening() }
        AskComposerDictation.install(on: dictation, main: { main }, quickAsk: { panel }, isKey: { $0 === window })
        session.dictation = dictation
        let field = try await composer(in: window)
        try #require(window.makeFirstResponder(field))
        field.insertText("Unsent question", replacementRange: NSRange(location: 0, length: 0))

        let priorWindows = Set(NSApp.windows.map(\.windowNumber))
        try pressDockedMic(in: window, field: field)
        func popoverWindow() -> NSWindow? {
            NSApp.windows.first { child in
                child.isVisible && !priorWindows.contains(child.windowNumber)
                    && child.frame.intersects(window.frame)
            }
        }
        try await AskFirstSendTests.waitForAsk { popoverWindow() != nil }
        let child = try #require(popoverWindow())
        #expect(settingsOpens == 0)
        #expect(modelsOpens == 0)
        // The SwiftUI button is not an NSButton. Click the trailing action in the real popover.
        let content = try #require(child.contentView)
        let bounds = content.convert(content.bounds, to: nil)
        try click(in: child, at: NSPoint(x: bounds.maxX - 60, y: bounds.midY))
        try await AskFirstSendTests.waitForAsk { !child.isVisible }
        #expect(settingsOpens == (permission == .denied ? 1 : 0))
        #expect(modelsOpens == (permission == .granted ? 1 : 0))
        #expect(speechChecks == (permission == .granted ? 1 : 0))
        #expect(dictation.state == .idle)
        #expect(session.draft == "Unsent question")
    }

    private func pressDockedMic(in window: NSWindow, field: AskComposerTextView) throws {
        window.contentView?.layoutSubtreeIfNeeded()
        let scroll = try #require(field.enclosingScrollView)
        let bounds = scroll.convert(scroll.bounds, to: nil)
        let metrics = AskComposerMetrics.self
        let point = NSPoint(
            x: bounds.maxX + metrics.fieldInset - metrics.inset - 1.5 * metrics.control - metrics.micToSend,
            y: bounds.minY - metrics.fieldToRow - metrics.control / 2)
        try click(in: window, at: point)
    }

    @MainActor private final class KeyWindow {
        weak var window: NSWindow?
    }

    private func composer(in window: NSWindow) async throws -> AskComposerTextView {
        let content = try #require(window.contentView)
        func find() -> AskComposerTextView? {
            content.layoutSubtreeIfNeeded()
            return allViews(in: content).compactMap { $0 as? AskComposerTextView }.first
        }
        try await AskFirstSendTests.waitForAsk { find() != nil }
        return try #require(find())
    }

    private func makeDictation(
        defaults: UserDefaults, board: NSPasteboard,
        microphoneAccess: @escaping @MainActor () -> MicrophoneAccess = { .granted },
        history: DictationHistorySink = .none
    ) -> DictationController {
        let ax = UnexpectedAX()
        let clock = SystemInsertionClock()
        let inserter = TextInserter(
            accessibility: ax, pasteboard: PasteboardWriter(pasteboard: board, sourceBundleID: "halo.test"),
            snapshotter: UnexpectedSnapshot(),
            poster: KeyPoster(flags: { [] }, post: { _, _ in Issue.record("Posted a key") }),
            clock: clock, scope: { .full }, trusted: { _ in true }, pasteKey: { 9 }, inputMode: { false })
        let input = InputDevice(name: "Fixture", uid: "fixture", transport: .builtIn)
        let cleanup = CleanupSettings(defaults: defaults)
        cleanup.enabled = false
        return DictationController(
            .init(
                source: FixtureKeySource(), hotkeys: { _ in G0NoHotkeys() }, shortcuts: .fixed(),
                settings: DictationSettings(defaults: defaults, globe: { .doNothing }), capture: FixtureCapture(),
                microphoneAccess: microphoneAccess,
                inputs: { .init(defaultInput: input, devices: [input], lidClosed: false) },
                transcriber: DictationTranscriber(
                    prewarm: { _, _ in }, begin: { _ in .ultra }, append: { _, _ in },
                    finish: { _ in
                        Transcript(
                            text: "blue deck", engine: .ultra, language: .en, mode: .batch,
                            audioMilliseconds: 100, decodeMilliseconds: 1)
                    }, cancel: { _ in }),
                cleaner: .passThrough, cleanupSettings: cleanup, lowPower: { false }, inserter: inserter,
                accessibility: ax, scope: { .full }, trusted: { _ in true },
                frontmost: { .init(pid: 100, bundleID: "test.other-app", name: "Other App", bundleURL: nil) },
                isActive: { false }, voiceOverRunning: { false }, announcer: .silent(clock: clock), clock: clock,
                history: history, personalization: PersonalizationSettings(defaults: defaults),
                commonWords: SpellCheckerCommonWords()))
    }

    private struct UnexpectedSnapshot: ClipboardSnapshotting {
        func start() -> PendingSnapshot {
            Issue.record("Read the clipboard")
            let pending = PendingSnapshot()
            pending.cancel()
            return pending
        }
    }

    private struct UnexpectedAX: AccessibilityClient {
        func focusedTarget(pid: pid_t) async -> FocusRead {
            Issue.record("Read AX focus")
            return .unreadable
        }
        func write(_ text: String, to token: ElementToken, proceed: @escaping @Sendable () -> Bool) async -> Bool {
            Issue.record("Wrote through AX")
            return false
        }
        func readBack(token: ElementToken) async -> TextState? {
            Issue.record("Read back through AX")
            return nil
        }
        func readRole(pid: pid_t) async { Issue.record("Read an AX role") }
        func contextRead(token: ElementToken, window: ElementToken?, options: ContextReadOptions) async -> ContextRead {
            Issue.record("Read AX context")
            return .empty
        }
        func selectedText(token: ElementToken) async -> String? {
            Issue.record("Read an AX selection")
            return nil
        }
    }
}

@Suite @MainActor struct AskComposerHistoryTests {
    @Test(arguments: [false, true])
    func composerRecallsSentMessagesAndRestoresItsDraft(quickAsk: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let older = "Older question"
        let yesterday = Date.now.addingTimeInterval(-86_400)
        let oldVersion = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: older, sentAt: yesterday,
            lookIn: .init(shipped: [.dictations]))
        _ = try await store.createConversation(firstVersion: oldVersion, attachments: [], at: yesterday)
        let trashedVersion = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: "Removed question", sentAt: .now,
            lookIn: .init(shipped: [.dictations]))
        let trashedID = try await store.createConversation(firstVersion: trashedVersion, attachments: [], at: .now)
        _ = try await store.trashConversation(id: trashedID, at: .now)
        let library = LibraryWindowModel(store: store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        let service = AskFirstSendTests.RecordingService()
        let runner = AskRunner(store: store, service: service, tier: .essentials)
        let session = AskSession(store: store, runner: runner)
        let main = quickAsk ? nil : MainWindowController(model: library, ask: session)
        let quick =
            quickAsk
            ? QuickAskController(
                session: session, visibleFrame: { CGRect(x: 0, y: 0, width: 1512, height: 940) },
                dictationKey: { "Fn" }, present: { _ in }, openInHalo: { _, _ in false }) : nil
        quick?.monitorsOutsideClicks = false
        quick?.summon()
        let window = try #require(main?.window ?? quick?.panel)
        window.setFrameAutosaveName("")
        defer {
            quick?.hide()
            main?.window.close()
        }
        let content = try #require(window.contentView)
        func field() -> AskComposerTextView? {
            content.layoutSubtreeIfNeeded()
            return allViews(in: content).compactMap { $0 as? AskComposerTextView }.first
        }
        try await waitForAsk { field() != nil }
        let composer = try #require(field())
        try #require(window.makeFirstResponder(composer))
        let recent = "Recent question"
        let draft = "Unsent draft"
        let insertion = NSRange(location: NSNotFound, length: 0)
        composer.insertText(recent, replacementRange: insertion)
        composer.keyDown(with: Key.returnKey.event(in: window))
        try await waitForAsk { session.transcript?.thread.selectedPath().first?.reply?.state == .searchOnly }
        let chatID = try #require(session.transcript?.thread.id)
        await runner.waitForReply(in: chatID)
        composer.insertText(draft, replacementRange: insertion)
        // The store can deliver the history snapshot after the thread observer finishes.
        var recalled = false
        try await waitForAsk {
            if !recalled {
                composer.keyDown(with: Key.up.event(in: window))
                recalled = composer.string == recent
            }
            return recalled
        }
        #expect(composer.selectedRange().location == 0)
        composer.keyDown(with: Key.up.event(in: window))
        #expect(composer.string == older)
        #expect(session.historyHint == "2 of 2 · other chat · Esc for draft")
        composer.keyDown(with: Key.down.event(in: window))
        #expect(composer.string == recent)
        #expect(composer.selectedRange().location == recent.utf16.count)
        composer.keyDown(with: Key.down.event(in: window))
        #expect(composer.string == draft)
        composer.keyDown(with: Key.up.event(in: window))
        #expect(composer.string == recent)
        composer.keyDown(with: Key.escape.event(in: window))
        #expect(composer.string == draft)
        #expect(session.draft == draft)
        if let quick { #expect(quick.isPresented) }

        composer.keyDown(with: Key.up.event(in: window))
        try #require(composer.string == recent)
        composer.insertText("Revised ", replacementRange: insertion)
        composer.keyDown(with: Key.escape.event(in: window))
        #expect(composer.string == "Revised \(recent)")
        #expect(session.historyHint == nil)
        if let quick {
            #expect(!quick.isPresented)
            quick.summon()
            #expect(quick.isPresented)
        }

        composer.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: insertion)
        try #require(composer.hasMarkedText())
        let markedDraft = composer.string
        composer.keyDown(with: Key.up.event(in: window))
        composer.keyDown(with: Key.returnKey.event(in: window))
        #expect(composer.string == markedDraft)
        composer.unmarkText()
        #expect(try await store.conversation(id: chatID)?.turns.count == 1)
    }

    private func waitForAsk(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await AskFirstSendTests.waitForAsk(condition, sourceLocation: sourceLocation)
    }
}

@Suite(.serialized) @MainActor struct AskFirstSendTests {
    @Test func firstSendKeepsTheComposerAndShowsLocalEvidence() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let quote = "We promised Dev the deck."
        let item = try await fixture.store.insertDictation(
            rawText: quote, cleanedText: nil, bundleID: nil, createdAt: .now)
        let service = RecordingService()
        let library = LibraryWindowModel(
            store: fixture.store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        #expect(!LibraryOwnerViews.liveRegistry.shipped.contains(.ask))
        let runner = AskRunner(store: fixture.store, service: service, tier: .essentials)
        let session = AskSession(store: fixture.store, runner: runner)
        let controller = MainWindowController(model: library, ask: session)
        let window = controller.window
        window.setFrameAutosaveName("")
        defer { window.close() }
        // Keep the real hosted hierarchy detached from WindowServer focus. Exercise AppKit's responder and
        // the composer's Return handler directly; live key-window delivery is a separate acceptance check.
        let content = try #require(window.contentView)
        func field() -> AskComposerTextView? {
            content.layoutSubtreeIfNeeded()
            return allViews(in: content).compactMap { $0 as? AskComposerTextView }.first
        }
        try await waitForAsk { field() != nil }
        let composer = try #require(field())
        try #require(window.makeFirstResponder(composer))
        let question = "What did we promise Dev?"
        composer.insertText(question, replacementRange: NSRange(location: NSNotFound, length: 0))
        composer.keyDown(with: Key.returnKey.event(in: window))

        try await waitForAsk { library.state.path.last != nil }
        guard case .item(.chat, let chatID)? = library.state.path.last else {
            Issue.record("Send did not push a chat over Ask")
            return
        }
        try await waitForAsk {
            guard let content = window.contentView else { return false }
            return allViews(in: content).contains { $0.toolTip?.contains(quote) == true }
        }
        #expect(window.firstResponder === composer)
        #expect(composer.string.isEmpty)
        let thread = try await fixture.store.conversation(id: chatID)
        let path = try #require(thread?.selectedPath())
        #expect(path.count == 1)
        let version = try #require(path.first)
        #expect(version.text == question)
        #expect(version.reply?.state == .searchOnly)
        #expect(version.reply?.modelID == nil)
        let details = try await fixture.store.replyDetails(conversationID: chatID)[version.id]
        #expect(details?.sources.map(\.itemID) == [item])
        #expect(await service.requests == 0)

        controller.perform(.back)
        #expect(library.state.destination == .section(.ask))
        #expect(library.state.path.isEmpty)
        try await waitForAsk {
            guard let content = window.contentView else { return false }
            return !allViews(in: content).contains { $0.toolTip?.contains(quote) == true }
        }
        #expect(window.firstResponder === composer)
    }

    @Test func returnSendsOneIdleFollowUpAfterTheSelectedVersion() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let item = try await fixture.store.insertDictation(
            rawText: "We promised Dev the deck.", cleanedText: nil, bundleID: nil, createdAt: .now)
        let library = LibraryWindowModel(
            store: fixture.store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        let service = RecordingService()
        let runner = AskRunner(store: fixture.store, service: service, tier: .essentials)
        let session = AskSession(store: fixture.store, runner: runner)
        let controller = MainWindowController(model: library, ask: session)
        let window = controller.window
        window.setFrameAutosaveName("")
        defer { window.close() }
        let content = try #require(window.contentView)
        func field() -> AskComposerTextView? {
            content.layoutSubtreeIfNeeded()
            return allViews(in: content).compactMap { $0 as? AskComposerTextView }.first
        }
        try await waitForAsk { field() != nil }
        let composer = try #require(field())
        try #require(window.makeFirstResponder(composer))
        composer.insertText("What did we promise Dev?", replacementRange: NSRange(location: NSNotFound, length: 0))
        composer.keyDown(with: Key.returnKey.event(in: window))
        try await waitForAsk { session.transcript?.thread.selectedPath().first?.reply?.state == .searchOnly }
        let chatID = try #require(session.transcript?.thread.id)
        await runner.waitForReply(in: chatID)
        let firstID = try #require(session.transcript?.thread.selectedPath().first?.id)
        await session.retry(firstID)
        try await waitForAsk {
            guard let root = session.transcript?.thread.selectedPath().first else { return false }
            return root.id != firstID && root.reply?.state == .searchOnly
        }
        await runner.waitForReply(in: chatID)
        let parent = try #require(session.transcript?.thread.selectedPath().last)
        #expect(window.firstResponder === composer)

        let followUp = "Which deck did we promise Dev?"
        composer.insertText(followUp, replacementRange: NSRange(location: NSNotFound, length: 0))
        composer.keyDown(with: Key.returnKey.event(in: window))
        composer.keyDown(with: Key.returnKey.event(in: window))
        try await waitForAsk {
            let path = session.transcript?.thread.selectedPath()
            return path?.count == 2 && path?.last?.reply?.state == .searchOnly
        }
        await runner.waitForReply(in: chatID)
        #expect(library.state.path == [.item(.chat, chatID)])
        #expect(window.firstResponder === composer)
        #expect(composer.string.isEmpty)

        let reopened = try await fixture.reopened()
        let saved = try #require(try await reopened.conversation(id: chatID))
        let second = try #require(saved.selectedPath().last)
        #expect(saved.turns.count == 2)
        #expect(saved.selectedPath().map(\.id) == [parent.id, second.id])
        #expect(saved.turns.first { $0.id == second.turnID }?.parentVersionID == parent.id)
        #expect(saved.version(id: firstID)?.reply?.state == .searchOnly)
        #expect(second.text == followUp)
        #expect(second.reply?.state == .searchOnly)
        let details = try await reopened.replyDetails(conversationID: chatID)[second.id]
        #expect(details?.sources.map(\.itemID) == [item])
        #expect(try await reopened.recentConversations(limit: 5).map(\.id) == [chatID])
        #expect(await service.requests == 0)
        await reopened.close()
    }

    enum QueueSend: Sendable {
        case automatic, shortcut, button
    }

    enum QueueRecovery: String, CaseIterable {
        case retry = "Retry Send"
        case remove = "Remove"
        case restore = "Restore Draft"
    }

    @Test(arguments: QueueRecovery.allCases)
    func refusedQueuedSendStaysVisibleAndRequiresAnExplicitAction(recovery: QueueRecovery) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let file = fixture.support.appending(path: "follow-up.txt")
        let bytes = Data("Synthetic follow-up notes".utf8)
        try bytes.write(to: file)
        let library = LibraryWindowModel(store: store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        let service = HeldService()
        let attempts = RefusedAppend()
        let runner = AskRunner(store: store, service: service, tier: .essentials) { chat, parent, version, files in
            try await attempts.check()
            try await store.appendTurn(
                conversationID: chat, parentVersionID: parent, version: version, attachments: files,
                startsReply: true)
        }
        let session = AskSession(
            store: store, runner: runner, chooseFiles: { _ in [file] }, resolveModel: { HeldService.model })
        let controller = MainWindowController(model: library, ask: session)
        let window = controller.window
        window.setFrameAutosaveName("")
        defer { window.close() }
        let content = try #require(window.contentView)
        func field() -> AskComposerTextView? {
            content.layoutSubtreeIfNeeded()
            return allViews(in: content).compactMap { $0 as? AskComposerTextView }.first
        }
        func buttons(_ title: String) -> [NSButton] {
            content.layoutSubtreeIfNeeded()
            return allViews(in: content).compactMap { $0 as? NSButton }.filter { $0.title == title }
        }
        try await waitForAsk { field() != nil }
        let composer = try #require(field())
        func type(_ text: String) {
            composer.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        type("What did we promise Dev?")
        composer.keyDown(with: Key.returnKey.event(in: window))
        try await waitForStore { await service.isHeld }
        // The send holds the composer until it has enqueued the reply and refreshed the recent chats, which can be
        // after the preview shows; attaching before then does nothing, as the attach guard says (issue #209).
        try await waitForAsk { session.preview != nil && composer.string.isEmpty && !session.isSending }
        let chatID = try #require(session.transcript?.thread.id)
        let parent = try #require(session.preview?.versionID)
        await session.attachFiles(in: window)
        // The card has to be on the session before the queued send captures it (issue #213).
        try await waitForAsk { session.draftFiles.first != nil }
        let ref = try #require(session.draftFiles.first?.file.reference)
        let queuedText = "Which deck was it?"
        type(queuedText)
        composer.keyDown(with: Key.returnKey.event(in: window))
        try await waitForStore { await runner.queuedMessage(in: chatID)?.version.text == queuedText }
        let queued = try #require(await runner.queuedMessage(in: chatID))
        try await waitForAsk { composer.string.isEmpty && !session.isSending && buttons("Send Now").count == 1 }
        let independentDraft = "Keep this for later"
        if recovery != .restore { type(independentDraft) }

        await service.finish("A finished reply")
        await runner.waitForReply(in: chatID)
        #expect(await attempts.count == 1)
        #expect(try await store.conversation(id: chatID)?.selectedPath().map(\.id) == [parent])
        #expect(try await store.blob(hash: ref.blobHash) == nil)
        try #require(
            try await askIsReady { buttons("Retry Send").count == 1 },
            "The refused follow-up must still have a visible action after the parent run retires")
        #expect(session.refusedFollowUp?.message.version.text == queuedText)
        #expect(session.refusedFollowUp?.message.version.attachments == [ref])
        #expect(buttons("Restore Draft").isEmpty == (recovery != .restore))
        let action = try #require(buttons(recovery.rawValue).first)
        action.performClick(nil)
        try await waitForAsk { buttons("Retry Send").isEmpty && !session.isSending }
        if recovery != .restore { #expect(composer.string == independentDraft) }
        if recovery == .retry {
            try await waitForStore { await service.heldRequestNumber == 2 }
            await service.finish("The retried reply finished.")
            try await waitForAsk { session.transcript?.thread.version(id: queued.version.id)?.reply?.state == .done }
            let saved = try #require(try await store.conversation(id: chatID))
            #expect(saved.selectedPath().map(\.id) == [parent, queued.version.id])
            #expect(saved.selectedPath().last?.text == queuedText)
            #expect(saved.selectedPath().last?.attachments == [ref])
            #expect(try await store.blobData(hash: ref.blobHash) == bytes)
            #expect(await service.requestCount == 2)
        } else {
            #expect(session.refusedFollowUp == nil)
            if recovery == .restore {
                try await waitForAsk { composer.string == queuedText }
                #expect(session.draftFiles.map(\.file.reference) == [ref])
            }
            #expect(try await store.conversation(id: chatID)?.selectedPath().map(\.id) == [parent])
            #expect(try await store.blob(hash: ref.blobHash) == nil)
            #expect(await service.requestCount == 1)
        }
        #expect(await attempts.count == (recovery == .retry ? 2 : 1))
    }

    @Test(arguments: [false, true])
    func stopAllOffersRestoreDraftInBothHosts(quickAsk: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let file = fixture.support.appending(path: "follow-up.txt")
        try Data("Synthetic follow-up notes".utf8).write(to: file)
        let library = LibraryWindowModel(store: store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        let service = HeldService()
        let append = HeldAppend()
        let runner = AskRunner(store: store, service: service, tier: .essentials) { chat, parent, version, drafts in
            try await append.waitForCancellation()
            try await store.appendTurn(
                conversationID: chat, parentVersionID: parent, version: version, attachments: drafts,
                startsReply: true)
        }
        let session = AskSession(
            store: store, runner: runner, chooseFiles: { _ in [file] }, resolveModel: { HeldService.model })
        let main = quickAsk ? nil : MainWindowController(model: library, ask: session)
        let panel =
            quickAsk
            ? QuickAskController(
                session: session, visibleFrame: { CGRect(x: 0, y: 0, width: 1512, height: 940) },
                dictationKey: { "Fn" }, openInHalo: { _, _ in false }) : nil
        panel?.summon()
        let window = try #require(main?.window ?? panel?.panel)
        window.setFrameAutosaveName("")
        defer {
            panel?.hide()
            main?.window.close()
        }
        let content = try #require(window.contentView)
        func views() -> [NSView] {
            content.layoutSubtreeIfNeeded()
            return allViews(in: content)
        }
        func composer() -> AskComposerTextView? { views().compactMap { $0 as? AskComposerTextView }.first }
        func button(_ title: String) -> NSButton? { views().compactMap { $0 as? NSButton }.first { $0.title == title } }
        func send(_ text: String) throws {
            let field = try #require(composer())
            field.insertText(text, replacementRange: NSRange(location: 0, length: 0))
            field.keyDown(with: Key.returnKey.event(in: window))
        }

        try await waitForAsk { composer() != nil }
        try send("First question")
        try await waitForStore { await service.isHeld }
        try await waitForAsk { session.preview != nil && composer()?.string == "" && !session.isSending }
        let chatID = try #require(session.transcript?.thread.id)
        let parent = try #require(session.preview?.versionID)
        await session.attachFiles(in: window)
        try await waitForAsk { session.draftFiles.first != nil }
        let ref = try #require(session.draftFiles.first?.file.reference)
        try send("Unsent follow-up")
        try await waitForAsk { button("Send Now") != nil && composer()?.string == "" }
        await service.finish("Finished reply")
        try await waitForStore { await append.entered }
        await runner.stopAll()

        try #require(
            try await askIsReady { button("Restore Draft") != nil },
            "Stop All should surface the unsent follow-up in the chat")
        #expect(button("Remove") != nil)
        #expect(button("Send Now") == nil)
        try #require(button("Restore Draft")).performClick(nil)
        try await waitForAsk { composer()?.string == "Unsent follow-up" && button("Restore Draft") == nil }
        #expect(session.draftFiles.map(\.file.reference) == [ref])
        #expect(try await store.conversation(id: chatID)?.selectedPath().map(\.id) == [parent])
        #expect(try await store.blob(hash: ref.blobHash) == nil)
        #expect(await service.requestCount == 1)
    }

    private actor HeldAppend {
        private(set) var entered = false

        func waitForCancellation() async throws {
            entered = true
            try await Task.sleep(for: waitLimit(.seconds(30)))
        }
    }

    private actor RefusedAppend {
        private(set) var count = 0

        func check() throws {
            count += 1
            if count == 1 { throw StoreError.invalidAttachment }
        }
    }

    private actor FollowUpWriteFailure {
        private(set) var reason: String?

        func record(_ error: Error) {
            if let error = error as? StoreError {
                reason = error.description
            } else {
                let code = error as NSError
                reason = "\(code.domain) (\(code.code))"
            }
        }
    }

    @Test(arguments: [QueueSend.automatic, .shortcut, .button])
    func returnQueuesOneFollowUpWithAnAttachmentWhileTheReplyWrites(action: QueueSend) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let file = fixture.support.appending(path: "follow-up.txt")
        let bytes = Data("Synthetic follow-up notes".utf8)
        try bytes.write(to: file)
        let attachments = fixture.root.appending(path: "Attachments", directoryHint: .isDirectory)
        let library = LibraryWindowModel(
            store: fixture.store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        let service = HeldService()
        let appendFailure = FollowUpWriteFailure()
        let runner = AskRunner(
            store: store, service: service, tier: .essentials,
            appendTurn: { chat, parent, version, drafts in
                do {
                    try await store.appendTurn(
                        conversationID: chat, parentVersionID: parent, version: version, attachments: drafts,
                        startsReply: true)
                } catch {
                    await appendFailure.record(error)
                    throw error
                }
            })
        let session = AskSession(
            store: fixture.store, runner: runner, chooseFiles: { _ in [file] }, resolveModel: { HeldService.model })
        let controller = MainWindowController(model: library, ask: session)
        let window = controller.window
        window.setFrameAutosaveName("")
        defer { window.close() }
        let content = try #require(window.contentView)
        func field() -> AskComposerTextView? {
            content.layoutSubtreeIfNeeded()
            return allViews(in: content).compactMap { $0 as? AskComposerTextView }.first
        }
        try await waitForAsk { field() != nil }
        let composer = try #require(field())
        try #require(window.makeFirstResponder(composer))
        func send(_ text: String) {
            composer.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            composer.keyDown(with: Key.returnKey.event(in: window))
        }
        send("What did we promise Dev?")
        try await waitForStore { await service.isHeld }
        let originalRequestID = try #require(await service.request?.id)
        await service.emit("Accepted partial")
        try await waitForAsk {
            session.preview?.text == "Accepted partial" && composer.string.isEmpty && !session.isSending
        }
        let chatID = try #require(session.transcript?.thread.id)
        let parent = try #require(session.preview?.versionID)

        await session.attachFiles(in: window)
        try await waitForAsk { session.draftFiles.first != nil }
        let ref = try #require(session.draftFiles.first?.file.reference)
        send("Which deck was it?")
        try await waitForStore { await runner.queuedMessage(in: chatID)?.version.text == "Which deck was it?" }
        let first = try #require(await runner.queuedMessage(in: chatID))
        try await waitForAsk { composer.string.isEmpty && session.draftFiles.isEmpty && !session.isSending }
        send("When is it due?")
        let combined = "Which deck was it?\n\nWhen is it due?"
        try await waitForStore { await runner.queuedMessage(in: chatID)?.version.text == combined }
        let queued = try #require(await runner.queuedMessage(in: chatID))
        #expect(queued.version.id == first.version.id)
        #expect(queued.version.attachments == [ref])
        #expect(queued.attachments.map(\.hash) == [ref.blobHash])
        #expect(try await fixture.store.conversation(id: chatID)?.selectedPath().map(\.id) == [parent])
        #expect(try await fixture.store.blob(hash: ref.blobHash) == nil)
        #expect(!FileManager.default.fileExists(atPath: attachments.path))
        #expect(await service.isHeld)
        #expect(await service.requestCount == 1)
        #expect(await service.cancellations.isEmpty)

        if action != .automatic {
            let newDraft = "Keep this for later"
            composer.insertText(newDraft, replacementRange: NSRange(location: NSNotFound, length: 0))
            if action == .button {
                func buttons(_ title: String) -> [NSButton] {
                    content.layoutSubtreeIfNeeded()
                    return allViews(in: content).compactMap { $0 as? NSButton }.filter { $0.title == title }
                }
                try await waitForAsk { buttons("Send Now").count == 1 }
                #expect(session.queuedMessage?.version.text == combined)
                try #require(buttons("Remove").first).performClick(nil)
                try await waitForAsk { buttons("Send Now").isEmpty && buttons("Undo").count == 1 }
                #expect(await runner.queuedMessage(in: chatID) == nil)
                #expect(composer.string == newDraft)
                try #require(buttons("Undo").first).performClick(nil)
                try await waitForAsk { buttons("Send Now").count == 1 && buttons("Undo").isEmpty }
                let restored = try #require(await runner.queuedMessage(in: chatID))
                #expect(restored.version == queued.version)
                #expect(restored.attachments.map(\.hash) == [ref.blobHash])
                #expect(try await fixture.store.blob(hash: ref.blobHash) == nil)
                #expect(!FileManager.default.fileExists(atPath: attachments.path))
                try #require(buttons("Send Now").first).performClick(nil)
            } else {
                composer.keyDown(with: Key.commandReturn.event(in: window))
            }
            #expect(composer.string == newDraft)
        } else {
            await service.finish("The first reply finished.")
        }
        try await waitForStore {
            let failed = await appendFailure.reason != nil
            return failed || session.transcript?.thread.selectedPath().last?.id == queued.version.id
        }
        let failure = await appendFailure.reason
        try #require(failure == nil, "Queued follow-up append failed: \(failure ?? "unknown")")
        try #require(session.transcript?.thread.selectedPath().last?.id == queued.version.id)
        try await waitForStore { await service.heldRequestNumber == 2 }
        let answer = "The follow-up reply finished."
        await service.finish(answer)
        try await waitForAsk {
            session.transcript?.thread.selectedPath().last?.id == queued.version.id
                && session.transcript?.thread.selectedPath().last?.reply?.state == .done
        }
        await runner.waitForReply(in: chatID)
        #expect(await runner.queuedMessage(in: chatID) == nil)
        #expect(await service.requestCount == 2)
        if action != .button { #expect(window.firstResponder === composer) }
        #expect(composer.string == (action == .automatic ? "" : "Keep this for later"))
        let reopened = try await fixture.reopened()
        let saved = try #require(try await reopened.conversation(id: chatID))
        #expect(saved.turns.count == 2)
        #expect(saved.selectedPath().map(\.id) == [parent, queued.version.id])
        #expect(saved.turns.first { $0.id == queued.version.turnID }?.parentVersionID == parent)
        #expect(saved.selectedPath().last?.text == combined)
        #expect(saved.selectedPath().last?.attachments == [ref])
        #expect(saved.selectedPath().last?.reply?.text == answer)
        if action != .automatic {
            #expect(saved.selectedPath().first?.reply?.state == .stopped)
            #expect(saved.selectedPath().first?.reply?.text == "Accepted partial")
            try await waitForStore { await service.cancellations == [originalRequestID] }
        }
        #expect(try await reopened.blobData(hash: ref.blobHash) == bytes)
        await reopened.close()
    }

    @Test(arguments: [false, true])
    func heldReplyShowsEvidenceThenStreamsAndReopensWithItsCitation(purge: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let quote = "We promised Dev the deck."
        let item = try await fixture.store.insertDictation(
            rawText: quote, cleanedText: nil, bundleID: nil, createdAt: .now)
        let survivingQuote = "We promised Dev the slides."
        let survivor =
            purge
            ? try await fixture.store.insertDictation(
                rawText: survivingQuote, cleanedText: nil, bundleID: nil, createdAt: .now)
            : nil
        let service = HeldService()
        let library = LibraryWindowModel(
            store: fixture.store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        let runner = AskRunner(store: fixture.store, service: service, tier: .essentials)
        let session = AskSession(store: fixture.store, runner: runner, resolveModel: { HeldService.model })
        let controller = MainWindowController(model: library, ask: session)
        let window = controller.window
        window.setFrameAutosaveName("")
        defer { window.close() }
        let content = try #require(window.contentView)
        func field() -> AskComposerTextView? {
            content.layoutSubtreeIfNeeded()
            return allViews(in: content).compactMap { $0 as? AskComposerTextView }.first
        }
        try await waitForAsk { field() != nil }
        let composer = try #require(field())
        try #require(window.makeFirstResponder(composer))
        composer.insertText("What did we promise Dev?", replacementRange: NSRange(location: NSNotFound, length: 0))
        composer.keyDown(with: Key.returnKey.event(in: window))
        try await waitForAsk { library.state.path.last != nil }
        guard case .item(.chat, let id)? = library.state.path.last else {
            Issue.record("Send did not push a chat over Ask")
            return
        }
        // The fake cannot send text until the test observes a real native source card.
        try await waitForAsk {
            content.layoutSubtreeIfNeeded()
            return allViews(in: content).contains { $0.toolTip?.contains(quote) == true }
        }
        #expect(try await fixture.store.conversation(id: id)?.selectedPath().first?.reply?.text == "")
        try await waitForStore { await service.isHeld }
        #expect(await service.role == .agent)
        #expect(await service.request?.expectedModelID == HeldService.model.id)
        await service.emit("The deck")
        try await waitForAsk { session.preview?.text == "The deck" }
        try await waitForStore {
            (try? await fixture.store.conversation(id: id)?.selectedPath().first?.reply?.text) == "The deck"
        }
        #expect(try await fixture.store.conversation(id: id)?.selectedPath().first?.reply?.state == .writing)
        let sources = try #require(session.preview?.sources)
        let original = try #require(sources.first { $0.itemID == item })
        var final = "There was a promise [\(original.number)]."
        let surviving = sources.first { $0.itemID == survivor }
        if purge {
            let surviving = try #require(surviving)
            final += " There was another [\(surviving.number)]."
            try await fixture.store.deleteDictation(id: item)
            // Record a failure without throwing so the terminal write is also exercised in the red test.
            let redactedWhileHeld = try await askIsReady {
                content.layoutSubtreeIfNeeded()
                let tips = allViews(in: content).compactMap(\.toolTip)
                return !tips.contains { $0.contains(quote) }
                    && tips.contains { $0.contains("This source was deleted.") }
                    && tips.contains { $0.contains(survivingQuote) }
            }
            #expect(redactedWhileHeld)
            #expect(await service.isHeld)
        }
        await service.finish(final)
        try await waitForAsk { session.transcript?.thread.selectedPath().first?.reply?.state == .done }
        controller.perform(.back)
        try await waitForAsk {
            content.layoutSubtreeIfNeeded()
            return !allViews(in: content).contains { $0.toolTip?.contains(quote) == true }
        }
        library.state.open(.item(.chat, id))
        if !purge {
            try await waitForAsk {
                content.layoutSubtreeIfNeeded()
                // One control is the source card; the other is the inline citation anchor.
                return allViews(in: content).filter { $0.toolTip?.contains(quote) == true }.count == 2
            }
        }
        let version = try #require(try await fixture.store.conversation(id: id)?.selectedPath().first)
        let reply = version.reply
        #expect(reply?.text == final)
        #expect(reply?.modelID == HeldService.model.id)
        let details = try await fixture.store.replyDetails(conversationID: id)[version.id]
        if purge {
            let persisted = try #require(details?.sources.first { $0.itemID == item })
            #expect(persisted.excerptRemoved)
            #expect(persisted.excerpt == nil)
            #expect(persisted.title == nil)
            #expect(details?.sources.first { $0.itemID == survivor } == surviving)
            try await waitForAsk {
                content.layoutSubtreeIfNeeded()
                let tips = allViews(in: content).compactMap(\.toolTip)
                return !tips.contains { $0.contains(quote) }
                    && tips.filter { $0.contains("This source was deleted.") }.count == 2
                    && tips.filter { $0.contains(survivingQuote) }.count == 2
            }
        } else {
            #expect(details?.sources.map(\.itemID) == [item])
            #expect(details?.sources.map(\.number) == [1])
        }
    }

    @Test func historicalBranchCannotStopTheLiveReply() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let service = HeldService()
        let runner = AskRunner(store: fixture.store, service: service, tier: .essentials)
        let session = AskSession(store: fixture.store, runner: runner)
        let epoch = try await runner.prepareAdmission()
        let now = Date.now
        var thread = AskThread.start(text: "Original question", lookIn: AskScope(shipped: [.dictations]), at: now)
        let old = try #require(thread.selectedPath().first)
        _ = try await fixture.store.createConversation(id: thread.id, firstVersion: old, attachments: [], at: now)
        let revised = thread.edit(versionID: old.id, text: "Revised question", at: now)
        let live = try #require(revised)
        try await fixture.store.addVersion(turnID: old.turnID, version: live, attachments: [], select: true)
        let chatID = thread.id
        try await runner.enqueue(chatID: chatID, versionID: live.id, model: HeldService.model, epoch: epoch)
        try await waitForStore { await service.isHeld }
        let historical = Task { await session.watchChat(chatID, revealing: old.id) }
        defer { historical.cancel() }
        try await waitForAsk {
            session.transcript?.thread.selectedPath().first?.id == old.id && session.preview?.versionID == live.id
        }
        #expect(session.stoppableVersion(in: chatID) == nil)
        await session.stopReply(in: chatID, versionID: live.id)
        await runner.stop(chatID: chatID, versionID: old.id)
        #expect(await runner.isWriting())
        #expect(await service.cancellations.isEmpty)
        historical.cancel()
        let current = Task { await session.watchChat(chatID) }
        defer { current.cancel() }
        try await waitForAsk { session.stoppableVersion(in: chatID) == live.id }
        await session.stopReply(in: chatID, versionID: live.id)
        #expect(try await fixture.store.conversation(id: chatID)?.selectedPath().first?.reply?.state == .stopped)
    }

    @Test func composerStopKeepsAcceptedTextWhileTheServiceIsStillHeld() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let service = HeldService(ignoresCancellation: true)
        let library = LibraryWindowModel(
            store: fixture.store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        let runner = AskRunner(store: fixture.store, service: service, tier: .essentials)
        let session = AskSession(store: fixture.store, runner: runner, resolveModel: { HeldService.model })
        let controller = MainWindowController(model: library, ask: session)
        let window = controller.window
        window.setFrameAutosaveName("")
        // Order the window offscreen so its SwiftUI controls receive mouse events.
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
        defer { window.close() }
        let content = try #require(window.contentView)
        func field() -> AskComposerTextView? {
            content.layoutSubtreeIfNeeded()
            return allViews(in: content).compactMap { $0 as? AskComposerTextView }.first
        }
        try await waitForAsk { field() != nil }
        let composer = try #require(field())
        composer.insertText("What did we promise Dev?", replacementRange: NSRange(location: NSNotFound, length: 0))
        composer.keyDown(with: Key.returnKey.event(in: window))
        try await waitForStore { await service.isHeld }
        await service.emit("Accepted partial")
        try await waitForAsk { session.preview?.text == "Accepted partial" }
        content.layoutSubtreeIfNeeded()
        let scroll = try #require(field()?.enclosingScrollView)
        let bounds = scroll.convert(scroll.bounds, to: nil)
        let metrics = AskComposerMetrics.self
        try click(
            in: window,
            at: NSPoint(
                x: bounds.maxX + metrics.fieldInset - metrics.inset - metrics.control / 2,
                y: bounds.minY - metrics.fieldToRow - metrics.control / 2))
        let settled = try await askIsReady {
            session.transcript?.thread.selectedPath().first?.reply?.state == .stopped
        }
        #expect(settled)
        #expect(await service.isHeld)
        let id = try #require(session.transcript?.thread.id)
        let requestID = try #require(await service.request?.id)
        #expect(await service.cancellations == [requestID])
        await service.emit("Late text")
        await service.finish("Late terminal")
        await runner.waitForReply(in: id)
        let reply = try await fixture.store.conversation(id: id)?.selectedPath().first?.reply
        #expect(reply?.state == .stopped)
        #expect(reply?.text == "Accepted partial")
    }

    @Suite @MainActor struct Attachments {
        /// Attach while the first send is still finishing keeps the chosen files for the next message instead of
        /// dropping them (issue #209).
        @Test func filesChosenWhileTheFirstSendFinishesWaitForTheNextMessage() async throws {
            let fixture = try await TemporaryStore()
            defer { fixture.remove() }
            let file = fixture.support.appending(path: "later.txt")
            try Data("Later notes".utf8).write(to: file)
            let runner = AskRunner(store: fixture.store, service: RecordingService(), tier: .essentials)
            let session = AskSession(store: fixture.store, runner: runner, chooseFiles: { _ in [file] })
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            session.draft = "First question"
            let send = Task { await session.sendFirst { _ in } }
            for _ in 0..<100 where !session.isSending { await Task.yield() }
            try #require(session.isSending)
            await session.attachFiles(in: window)
            await send.value
            #expect(!session.isSending && !session.isAttaching)
            #expect(session.draftFiles.map(\.file.reference.name) == ["later.txt"])
            let chatID = try #require(session.transcript?.thread.id)
            let sent = try #require(try await fixture.store.conversation(id: chatID)?.selectedPath().first)
            #expect(sent.text == "First question")
            #expect(sent.attachments.isEmpty)
        }

        @Test func chooserDraftSurvivesFileGrowthAndReopensAfterRetry() async throws {
            let fixture = try await TemporaryStore()
            defer { fixture.remove() }
            let file = fixture.support.appending(path: "planning.txt")
            let marker = Data("Synthetic planning attachment.\n".utf8)
            try marker.write(to: file)
            let originalSize: UInt64 = 8_000_001
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.truncate(atOffset: originalSize)
            let attachments = fixture.root.appending(path: "Attachments", directoryHint: .isDirectory)
            func encryptedFiles() throws -> [URL] {
                guard FileManager.default.fileExists(atPath: attachments.path) else { return [] }
                return try FileManager.default.contentsOfDirectory(at: attachments, includingPropertiesForKeys: nil)
            }
            let library = LibraryWindowModel(
                store: fixture.store, registry: .shipping, defaults: LibraryTestStore.defaults())
            await library.storeOpened()
            library.state.select(.section(.ask))
            let service = RecordingService()
            let runner = AskRunner(store: fixture.store, service: service, tier: .essentials)
            var chooserCount = 0
            let session = AskSession(
                store: fixture.store, runner: runner,
                chooseFiles: { _ in
                    chooserCount += 1
                    return [file]
                })
            let controller = MainWindowController(model: library, ask: session)
            let window = controller.window
            window.setFrameAutosaveName("")
            defer { window.close() }
            let content = try #require(window.contentView)
            func hasDraftCard() -> Bool {
                content.layoutSubtreeIfNeeded()
                return allViews(in: content).contains { $0 is NSHostingView<AskPreviewCard> }
            }
            func field() -> AskComposerTextView? {
                content.layoutSubtreeIfNeeded()
                return allViews(in: content).compactMap { $0 as? AskComposerTextView }.first
            }
            try await AskFirstSendTests.waitForAsk { field() != nil }
            await session.attachFiles(in: window)
            try await AskFirstSendTests.waitForAsk { hasDraftCard() }
            #expect(chooserCount == 1)
            #expect(try encryptedFiles().isEmpty)
            #expect(try await fixture.store.recentConversations(limit: 5).isEmpty)

            let composer = try #require(field())
            let question = "Summarize the plan"
            composer.insertText(question, replacementRange: NSRange(location: NSNotFound, length: 0))
            try handle.truncate(atOffset: UInt64(AskAttachmentLimits.maxFileBytes) + 1)
            composer.keyDown(with: Key.returnKey.event(in: window))
            try await AskFirstSendTests.waitForAsk { session.notice?.contains("attachment changed") == true }
            #expect(library.state.path.isEmpty)
            #expect(composer.string == question)
            #expect(hasDraftCard())
            #expect(try encryptedFiles().isEmpty)
            #expect(try await fixture.store.recentConversations(limit: 5).isEmpty)

            try handle.truncate(atOffset: originalSize)
            let original = try Data(contentsOf: file)
            composer.keyDown(with: Key.returnKey.event(in: window))
            try await AskFirstSendTests.waitForAsk {
                session.transcript?.thread.selectedPath().first?.reply?.state == .searchOnly
            }
            let chatID = try #require(session.transcript?.thread.id)
            let sent = try #require(try await fixture.store.conversation(id: chatID)?.selectedPath().first)
            #expect(sent.text == question)
            #expect(sent.attachments.map(\.name) == [file.lastPathComponent])
            let ref = try #require(sent.attachments.first)
            let files = try encryptedFiles()
            try #require(files.count == 1)
            let encrypted = try #require(files.first)
            #expect(try Data(contentsOf: encrypted).range(of: marker) == nil)
            #expect(try await fixture.store.blobData(hash: ref.blobHash) == original)
            #expect(await service.requests == 0)
            controller.perform(.back)
            try await AskFirstSendTests.waitForAsk { !hasDraftCard() }
            try FileManager.default.removeItem(at: file)
            library.state.open(.item(.chat, chatID))
            try await AskFirstSendTests.waitForAsk {
                session.transcript?.blobs[ref.blobHash]?.kind == "text"
            }
            let thread = try #require(session.transcript)
            #expect(
                AskViewInputs.message(thread, version: sent, now: .now).cards.map(\.name) == [file.lastPathComponent])
            #expect(chooserCount == 1)
        }
    }

    private actor HeldService: AskStreamingService {
        static let model = AskRunner.Model(id: HardwareModelTiers.qwen4B, contextTokens: 8_192)
        var role: ModelRole?
        private(set) var request: LLMRequest?
        private var handler: (@Sendable (LLMStreamEvent) -> Void)?
        private var held: [UUID: CheckedContinuation<LLMResult, Error>] = [:]
        private let ignoresCancellation: Bool
        private(set) var requestCount = 0
        private(set) var cancellations: [UUID] = []
        var isHeld: Bool { heldRequestNumber != nil }
        var heldRequestNumber: Int? {
            guard let request, held[request.id] != nil else { return nil }
            return requestCount
        }

        init(ignoresCancellation: Bool = false) { self.ignoresCancellation = ignoresCancellation }

        func streamAsk(_ generation: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            requestCount += 1
            role = generation.role
            request = generation
            handler = onEvent
            let requestID = generation.id
            if !ignoresCancellation, cancellations.contains(requestID) { throw LLMServiceError.cancelled }
            let timeout = Task {
                try await Task.sleep(for: waitLimit(.seconds(10)))
                held.removeValue(forKey: requestID)?.resume(throwing: LLMServiceError.cancelled)
            }
            defer { timeout.cancel() }
            return try await withCheckedThrowingContinuation { held[requestID] = $0 }
        }

        func emit(_ text: String) {
            guard let request else { return }
            handler?(LLMStreamEvent(requestID: request.id, sequence: 1, kind: .text(text)))
        }

        func finish(_ text: String) {
            guard let request else { return }
            held.removeValue(forKey: request.id)?.resume(
                returning: LLMResult(text: text, finish: .length, stats: LLMStats(modelID: Self.model.id)))
        }

        func cancel(requestID: UUID) async {
            cancellations.append(requestID)
            if !ignoresCancellation {
                held.removeValue(forKey: requestID)?.resume(throwing: LLMServiceError.cancelled)
            }
        }
    }

    private func waitForStore(
        _ condition: () async -> Bool, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + waitLimit(.seconds(10))
        while !(await condition()), clock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        let ready = await condition()
        try #require(ready, sourceLocation: sourceLocation)
    }

    private func waitForAsk(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await Self.waitForAsk(condition, sourceLocation: sourceLocation)
    }

    fileprivate static func waitForAsk(
        _ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let ready = try await askIsReady(condition)
        try #require(ready, sourceLocation: sourceLocation)
    }

    private func askIsReady(_ condition: () -> Bool) async throws -> Bool {
        try await Self.askIsReady(condition)
    }

    /// Ten seconds: the hosted runner and a loaded Mac can take several seconds to settle a mounted host; a pass
    /// returns as soon as the condition holds.
    private static func askIsReady(_ condition: () -> Bool) async throws -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + waitLimit(.seconds(10))
        while !condition(), clock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        return condition()
    }

    fileprivate actor RecordingService: AskStreamingService {
        private(set) var requests = 0

        func streamAsk(_ generation: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            requests += 1
            throw LLMServiceError.cancelled
        }

        func cancel(requestID: UUID) async {}
    }
}

@MainActor private func click(in window: NSWindow, at point: NSPoint) throws {
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let event = try #require(
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: type == .leftMouseDown ? 1 : 0))
        window.sendEvent(event)
    }
}
