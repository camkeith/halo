import AppKit
import HaloCore
import HaloData
import HaloUI
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct ReadAloudTests {
    @Test func staleCallbacksCannotEndAnotherReadingOfTheSameReply() throws {
        var completions: [ReadAloud.Completion] = []
        var stops = 0
        let reader = ReadAloud(
            voiceForLanguage: { $0 == "en" ? "fixture.en" : nil },
            start: { _, voice, complete in
                #expect(voice == "fixture.en")
                completions.append(complete)
                return { stops += 1 }
            })
        let reply = try #require(
            reader.reply(versionID: "first", blocks: [.paragraph([.text("A clear English sentence.")])]))
        let next = try #require(
            reader.reply(versionID: "next", blocks: [.paragraph([.text("A different English sentence.")])]))
        #expect(reader.reply(versionID: "empty", blocks: [.paragraph([.anchor(2)])]) == nil)
        #expect(
            reader.reply(versionID: "fr", blocks: [.paragraph([.text("Nous lisons cette phrase en français.")])]) == nil
        )
        reader.read(reply)
        reader.read(next)
        reader.read(reply)
        reader.stop(versionID: "next")
        #expect(stops == 2)
        completions[0]()
        completions[1]()
        #expect(reader.readingVersionID == "first")
        completions[2]()
        #expect(reader.readingVersionID == nil)
        completions[2]()
        reader.stop(versionID: "first")
        #expect(stops == 2)
    }

    @Test func mainAndQuickMapOneReadAndStopAction() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let now = Date()
        let chat = AskThread.start(text: "How many trees?", lookIn: AskScope(shipped: [.dictations]), at: now)
        let version = try #require(chat.selectedPath().first)
        let store = fixture.store
        try await store.createConversation(id: chat.id, firstVersion: version, attachments: [], at: now)
        let id = try await store.beginReply(versionID: version.id, at: now)
        let body = "There are **24 trees[7]** and 12 birds.\n\n3. Keep `[7]` in code."
        final class Voices { var languages = ["en": "fixture.en"] }
        let voices = Voices()
        var spoken: [String] = []
        var stopped = 0
        let reader = ReadAloud(
            voiceForLanguage: { voices.languages[$0] },
            start: { text, _, _ in
                spoken.append(text)
                return { stopped += 1 }
            })
        let runner = AskRunner(store: store, service: NoGeneration(), tier: .essentials)
        let main = AskSession(store: store, runner: runner, readAloud: reader)
        let quick = AskSession(store: store, runner: runner, readAloud: reader)
        let view = AskThreadView(frame: NSRect(x: 0, y: 0, width: 780, height: 600))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }

        let watchers = [Task { await main.watchChat(chat.id) }, Task { await quick.watchChat(chat.id) }]
        defer {
            for watcher in watchers { watcher.cancel() }
        }

        func menu(_ session: AskSession, replyState: AskReplyState = .done) async throws -> NSMenu {
            let ready = await eventually {
                session.transcript(in: chat.id)?.thread.version(id: version.id)?.reply?.state == replyState
            }
            try #require(ready, Comment(rawValue: "The session did not observe reply state " + replyState.rawValue))
            let transcript = try #require(session.transcript(in: chat.id))
            let appearance = AskAppearance(reduceMotion: true)
            view.update(
                rows: AskViewInputs.rows(
                    transcript, session: session, appearance: appearance, canChangeVersion: session === main,
                    moveToTrash: nil, allowsFailedReplyRetry: session === quick), appearance: appearance)
            func replyMenu(_ view: NSView) -> NSMenu? {
                if let menu = view.menu, menu.item(withTitle: "Show Work") != nil { return menu }
                return view.subviews.lazy.compactMap(replyMenu).first
            }
            window.contentView?.layoutSubtreeIfNeeded()
            guard let menu = replyMenu(view) else {
                struct MissingReplyMenu: Error {}
                throw MissingReplyMenu()
            }
            return menu
        }

        #expect(try await menu(main, replyState: .waiting).item(withTitle: "Read Aloud") == nil)
        try await store.finishReply(
            id: id, state: .done, text: body, modelID: HardwareModelTiers.qwen4B, durationMs: 1,
            sources: [.init(number: 7, kind: "dictation", itemID: "old", excerpt: "Private source")], at: now)
        let mainMenu = try await menu(main)
        let action = try #require(mainMenu.item(withTitle: "Read Aloud"))
        mainMenu.performActionForItem(at: mainMenu.index(of: action))
        #expect(spoken == ["There are 24 trees and 12 birds.\n3. Keep [7] in code."])
        let quickMenu = try await menu(quick)
        let stop = try #require(quickMenu.item(withTitle: "Stop Reading"))
        quickMenu.performActionForItem(at: quickMenu.index(of: stop))
        #expect(stopped == 1)
        #expect(try await menu(main).item(withTitle: "Read Aloud") != nil)
        voices.languages.removeAll()
        #expect(try await menu(quick).item(withTitle: "Read Aloud") == nil)
        #expect(!window.isVisible)
        for watcher in watchers { watcher.cancel() }
        for watcher in watchers { await watcher.value }
    }

    /// Rows are rebuilt on every stream event, so the text and its language are computed once per version's blocks.
    @Test func readableTextAndLanguageAreComputedOncePerVersion() throws {
        var detections = 0
        var lookups = 0
        let reader = ReadAloud(
            voiceForLanguage: { _ in
                lookups += 1
                return "fixture.en"
            },
            dominantLanguage: { _ in
                detections += 1
                return "en"
            },
            start: { _, _, _ in nil })
        let blocks: [AskBlockInput] = [.paragraph([.text("A **clear** English sentence.")])]
        for _ in 0..<40 {
            let reply = try #require(reader.reply(versionID: "first", blocks: blocks))
            #expect(reply.text == "A clear English sentence.")
        }
        #expect(detections == 1)
        #expect(lookups == 40)
        let changed: [AskBlockInput] = blocks + [.bullet([.text("One more line.")])]
        #expect(reader.reply(versionID: "first", blocks: changed)?.text == "A clear English sentence.\nOne more line.")
        #expect(reader.reply(versionID: "second", blocks: blocks) != nil)
        #expect(detections == 3)
        #expect(reader.reply(versionID: "empty", blocks: [.paragraph([.anchor(1)])]) == nil)
        #expect(detections == 3)
    }

    /// The first voice inventory read takes about 0.1 s, so it runs off the main thread and is read once.
    @Test func voiceInventoryLoadsOffTheMainThreadOnce() async throws {
        final class Loads: @unchecked Sendable {
            let lock = NSLock()
            var count = 0
            var onMain: [Bool] = []
            var english = "first.en"
        }
        let loads = Loads()
        let inventory = VoiceInventory(load: {
            loads.lock.withLock {
                loads.count += 1
                loads.onMain.append(Thread.isMainThread)
                return ["en": loads.english]
            }
        })
        #expect(inventory.voice(for: "en") == nil)
        #expect(inventory.voice(for: "en") == nil)
        try #require(await eventually { inventory.voices != nil })
        #expect(inventory.voice(for: "en-GB") == "first.en")
        #expect(inventory.voice(for: "fr") == nil)
        loads.lock.withLock { loads.english = "second.en" }
        inventory.voicesChanged()
        #expect(inventory.voice(for: "en") == "first.en")
        try #require(await eventually { inventory.voice(for: "en") == "second.en" })
        loads.lock.withLock {
            #expect(loads.count == 2)
            #expect(loads.onMain == [false, false])
        }
    }

    /// Typing in the composer must not rebuild the thread's rows: each rebuild looks up every finished reply's voice.
    @Test func typingInTheComposerDoesNotRebuildTheThread() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let now = Date()
        let chat = AskThread.start(text: "How many trees?", lookIn: AskScope(shipped: [.dictations]), at: now)
        let version = try #require(chat.selectedPath().first)
        let store = fixture.store
        try await store.createConversation(id: chat.id, firstVersion: version, attachments: [], at: now)
        let id = try await store.beginReply(versionID: version.id, at: now)
        try await store.finishReply(
            id: id, state: .done, text: "There are 24 trees.", modelID: HardwareModelTiers.qwen4B, durationMs: 1,
            sources: [], at: now)
        var lookups = 0
        let reader = ReadAloud(
            voiceForLanguage: { _ in
                lookups += 1
                return "fixture.en"
            }, start: { _, _, _ in nil })
        let session = AskSession(
            store: store, runner: AskRunner(store: store, service: NoGeneration(), tier: .essentials),
            readAloud: reader)
        let library = LibraryWindowModel(store: store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        let main = MainWindowController(model: library, ask: session)
        main.window.setFrameAutosaveName("")
        main.window.orderFrontRegardless()
        defer { main.window.close() }
        library.state.open(.item(.chat, chat.id))
        let root = try #require(main.window.contentView)
        try #require(
            await eventually {
                lookups > 0 && allViews(in: root).contains { $0 is AskComposerTextView }
                    && session.transcript(in: chat.id) != nil
            })
        let field = try #require(allViews(in: root).compactMap { $0 as? AskComposerTextView }.first)
        // The thread can still be drawing on a slow Mac: settled means that no lookup came for half a second.
        var settled = -1
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        while settled != lookups, ContinuousClock.now < deadline {
            settled = lookups
            try await Task.sleep(for: .milliseconds(500))
        }
        for letter in ["S", "o", " ", "m", "a", "n", "y"] {
            field.insertText(letter, replacementRange: NSRange(location: NSNotFound, length: 0))
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(session.draft == "So many")
        #expect(lookups == settled)
    }

    private actor NoGeneration: AskStreamingService {
        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            Issue.record("Reading a saved reply should not request generation")
            throw LLMServiceError.cancelled
        }
        func cancel(requestID: UUID) async {}
    }
}
