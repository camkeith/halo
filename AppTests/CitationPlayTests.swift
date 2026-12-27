import AVFoundation
import AppKit
import HaloCore
import HaloData
import HaloUI
import Testing

@testable import Halo

@Suite(.serialized) @MainActor struct CitationPlayTests {
    enum AudioState: CaseIterable, Sendable {
        case kept, textOnly, purged
    }

    @Test(arguments: AudioState.allCases) func citationPlaysOnlyKeptAudio(state: AudioState) async throws {
        try await expectNoTemporaryFile { try await playCitation(state) }
    }

    private func playCitation(_ state: AudioState) async throws -> Set<String> {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let now = Date.now
        let quote = "The orchard plan was approved."
        let samples = historySamples(16_000)
        let sourceID: String
        if state == .textOnly {
            sourceID = try await store.insertDictation(
                rawText: quote, cleanedText: nil, bundleID: nil, createdAt: now)
        } else {
            let id = UUID()
            try await store.beginDictationJournal(
                id: id, createdAt: now, language: "en", mode: "pushToTalk",
                appName: nil, bundleID: nil, expiresAt: nil, audioExpiresAt: nil)
            try await store.appendJournal(id: id, samples: samples)
            try await store.finishDictationJournal(
                id: id,
                text: .init(
                    rawText: quote, cleanedText: nil, engine: nil, language: "en",
                    audioMilliseconds: 1_000, decodeMilliseconds: nil))
            sourceID = DictationHistory.key(id)
        }
        let chat = AskThread.start(
            text: "What did we approve?", attachments: [], lookIn: AskScope(shipped: [.dictations]), at: now)
        let version = try #require(chat.selectedPath().first)
        try await store.createConversation(id: chat.id, firstVersion: version, attachments: [], at: now)
        let reply = try await store.beginReply(versionID: version.id, at: now)
        try await store.finishReply(
            id: reply, state: .done, text: "The orchard plan [7].",
            modelID: HardwareModelTiers.qwen4B, durationMs: 1,
            sources: [.init(number: 7, kind: "dictation", itemID: sourceID, excerpt: quote, title: "Orchard")], at: now)
        if state == .purged { try await store.deleteDictation(id: sourceID) }

        let output = SampleOutput()
        let player = TranscriptPlayer(output: output, clock: TestClock(), defaults: temporaryDefaults())
        let dictations = await DictationsModelTests().makeModel(
            store, speech: ScriptedSpeech([]).transcriber, player: player)
        defer { dictations.stopPlayback() }
        let library = LibraryWindowModel(store: store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        library.state.open(.item(.chat, chat.id))
        let runner = AskRunner(store: store, service: NoGeneration(), tier: .essentials)
        let controller = MainWindowController(
            model: library, dictations: dictations, ask: AskSession(store: store, runner: runner))
        let window = controller.window
        window.setFrameAutosaveName("")
        window.orderFront(nil)
        defer { window.close() }
        let content = try #require(window.contentView)
        let anchor = try await waitFor {
            content.layoutSubtreeIfNeeded()
            return allViews(in: content).compactMap { $0 as? NSButton }.first {
                $0.bounds.width > 0 && $0.bounds.width < 24 && $0.accessibilityLabel()?.hasPrefix("Source 1,") == true
            }
        }
        let priorWindows = Set(NSApp.windows.map(\.windowNumber))
        anchor.performClick(nil)
        let child = try await waitFor {
            NSApp.windows.first { $0.isVisible && !priorWindows.contains($0.windowNumber) }
        }
        let popover = try #require(child.contentView)
        popover.layoutSubtreeIfNeeded()
        let play = allViews(in: popover).compactMap { $0 as? NSButton }.first { $0.title == "Play" }
        if state == .kept {
            let button = try #require(play)
            let temporary = try TemporaryFiles()
            let stored = try storedPaths(fixture.root)
            button.performClick(nil)
            let played = try await waitFor { output.samples }
            #expect(played == samples)
            #expect(player.loadedID == sourceID)
            #expect(library.state.path.last == .item(.chat, chat.id))
            #expect(try storedPaths(fixture.root) == stored)
            return try temporary.written(holding: storedForms(of: samples))
        } else {
            #expect(play == nil)
            if state == .purged {
                #expect(anchor.accessibilityLabel()?.hasPrefix("Source 1, This source was deleted.,") == true)
                #expect(allViews(in: popover).compactMap { $0 as? NSButton }.allSatisfy { $0.title != "Open in Halo" })
            }
            #expect(output.samples == nil)
            return []
        }
    }

    /// Quick Ask's anchors open the same popover after a 300 ms hover: Play replays the kept audio in memory, and
    /// Open in Halo hides the panel and asks the app to show the dictation.
    @Test func quickAskCitationOpensOnHoverPlaysAndOpensInHalo() async throws {
        try await expectNoTemporaryFile { try await playInQuickAsk() }
    }

    private func playInQuickAsk() async throws -> Set<String> {
        _ = NSApplication.shared
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let now = Date.now
        let quote = "The orchard plan was approved."
        let samples = historySamples(16_000)
        let id = UUID()
        try await store.beginDictationJournal(
            id: id, createdAt: now, language: "en", mode: "pushToTalk",
            appName: nil, bundleID: nil, expiresAt: nil, audioExpiresAt: nil)
        try await store.appendJournal(id: id, samples: samples)
        try await store.finishDictationJournal(
            id: id,
            text: .init(
                rawText: quote, cleanedText: nil, engine: nil, language: "en",
                audioMilliseconds: 1_000, decodeMilliseconds: nil))
        let sourceID = DictationHistory.key(id)
        let chat = AskThread.start(
            text: "What did we approve?", attachments: [], lookIn: AskScope(shipped: [.dictations]), at: now)
        let version = try #require(chat.selectedPath().first)
        try await store.createConversation(id: chat.id, firstVersion: version, attachments: [], at: now)
        let reply = try await store.beginReply(versionID: version.id, at: now)
        try await store.finishReply(
            id: reply, state: .done, text: "The orchard plan [7].",
            modelID: HardwareModelTiers.qwen4B, durationMs: 1,
            sources: [.init(number: 7, kind: "dictation", itemID: sourceID, excerpt: quote, title: "Orchard")], at: now)

        let output = SampleOutput()
        let player = TranscriptPlayer(output: output, clock: TestClock(), defaults: temporaryDefaults())
        let dictations = await DictationsModelTests().makeModel(
            store, speech: ScriptedSpeech([]).transcriber, player: player)
        defer { dictations.stopPlayback() }
        let session = AskSession(
            store: store, runner: AskRunner(store: store, service: NoGeneration(), tier: .essentials))
        var opened: [String] = []
        let controller = QuickAskController(
            session: session, visibleFrame: { CGRect(x: 100, y: 40, width: 1512, height: 940) },
            dictationKey: { "Fn" }, present: { $0.orderFront(nil) }, openInHalo: { _, _ in false })
        controller.dictations = dictations
        controller.openDictation = { opened.append($0) }
        defer { controller.hide() }
        #expect(controller.openChat(chat.id))
        let panel = controller.panel
        let content = try #require(panel.contentView)
        let anchor = try await waitFor {
            content.layoutSubtreeIfNeeded()
            return allViews(in: content).compactMap { $0 as? NSButton }.first {
                $0.bounds.width > 0 && $0.bounds.width < 24 && $0.accessibilityLabel()?.hasPrefix("Source 1,") == true
            }
        }
        let priorWindows = Set(NSApp.windows.map(\.windowNumber))
        func popoverWindow() -> NSWindow? {
            NSApp.windows.first { $0.isVisible && !priorWindows.contains($0.windowNumber) }
        }
        let entered = try #require(
            NSEvent.enterExitEvent(
                with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        anchor.mouseEntered(with: entered)
        #expect(popoverWindow() == nil)
        let child = try await waitFor { popoverWindow() }
        let popover = try #require(child.contentView)
        popover.layoutSubtreeIfNeeded()
        let play = try #require(allViews(in: popover).compactMap { $0 as? NSButton }.first { $0.title == "Play" })
        let temporary = try TemporaryFiles()
        let stored = try storedPaths(fixture.root)
        play.performClick(nil)
        let played = try await waitFor { output.samples }
        #expect(played == samples)
        #expect(try storedPaths(fixture.root) == stored)
        let written = try temporary.written(holding: storedForms(of: samples))
        let open = try #require(
            allViews(in: popover).compactMap { $0 as? NSButton }.first { $0.title == "Open in Halo" })
        open.performClick(nil)
        _ = try await waitFor { opened.isEmpty ? nil : opened }
        #expect(opened == [sourceID])
        #expect(!controller.isPresented)
        return written
    }

    private func storedPaths(_ store: URL) throws -> [String] {
        try FileManager.default.subpathsOfDirectory(atPath: store.path).sorted()
    }

    private func waitFor<T>(_ value: () -> T?, sourceLocation: SourceLocation = #_sourceLocation) async throws -> T {
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        while ContinuousClock.now < deadline {
            if let result = value() { return result }
            try await Task.sleep(for: .milliseconds(20))
        }
        return try #require(value(), sourceLocation: sourceLocation)
    }

    private final class SampleOutput: TranscriptAudioOutput {
        var samples: [Float]?
        var rate: Float = 1
        var onInterruption: (@MainActor () -> Void)?
        var playedFrames: Int? { nil }
        func play(_ buffer: AVAudioPCMBuffer, startFrame: Int, finished: @escaping @MainActor () -> Void) throws {
            let channel = try #require(buffer.floatChannelData?[0])
            let frames = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
            samples = Array(frames[min(startFrame, frames.count)...])
        }
        func pause() {}
        func stop() {}
    }

    private actor NoGeneration: AskStreamingService {
        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            Issue.record("Playing a citation must not start a model")
            throw LLMServiceError.cancelled
        }
        func cancel(requestID: UUID) async {}
    }
}
