import AppKit
import HaloCore
import HaloData
import HaloUI
import QuartzCore
import Testing

@testable import Halo

@Suite(.serialized) @MainActor struct AskLayoutStabilityTests {
    @Test(arguments: [false, true]) func firstBubbleDoesNotSlide(quickAsk: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let session = AskSession(
            store: fixture.store,
            runner: AskRunner(store: fixture.store, service: SearchOnly(), tier: .essentials))
        let library = LibraryWindowModel(
            store: fixture.store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        let main = quickAsk ? nil : MainWindowController(model: library, ask: session)
        let quick =
            quickAsk
            ? QuickAskController(
                session: session, visibleFrame: { NSScreen.main?.visibleFrame }, dictationKey: { "Fn" },
                present: { $0.orderFrontRegardless() }, openInHalo: { _, _ in false }) : nil
        quick?.monitorsOutsideClicks = false
        quick?.summon()
        let window = try #require(quick?.panel as NSWindow? ?? main?.window)
        window.setFrameAutosaveName("")

        if !quickAsk { window.orderFrontRegardless() }
        defer {
            quick?.hide()
            main?.window.close()
        }
        let root = try #require(window.contentView)
        func composer() -> AskComposerTextView? {
            allViews(in: root).compactMap { $0 as? AskComposerTextView }.first
        }
        let deadline = ContinuousClock.now + waitLimit(.seconds(4))
        while composer() == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let field = try #require(composer())
        field.insertText("Check the plan", replacementRange: NSRange(location: NSNotFound, length: 0))

        // Arm before Return so sampling does not start after the landing-to-thread transition.
        let probe = BubbleFrames(root: root)
        let link = root.displayLink(target: probe, selector: #selector(BubbleFrames.sample(_:)))
        link.add(to: .main, forMode: .common)
        defer { link.invalidate() }
        field.keyDown(with: Key.returnKey.event(in: window))

        try await expectSettledBubble(probe)
    }

    @Test(arguments: [false, true]) func reopenedBubbleDoesNotSlide(quickAsk: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let now = Date.now
        let chat = AskThread.start(
            text: "Revisit the plan", attachments: [], lookIn: AskScope(shipped: [.dictations, .chats]), at: now)
        let saved = try #require(chat.selectedPath().first)
        try await fixture.store.createConversation(id: chat.id, firstVersion: saved, attachments: [], at: now)
        let reply = try await fixture.store.beginReply(versionID: saved.id, at: now)
        try await fixture.store.finishReply(
            id: reply, state: .searchOnly, text: "", modelID: nil, durationMs: nil, sources: [], at: now)
        let session = AskSession(
            store: fixture.store,
            runner: AskRunner(store: fixture.store, service: SearchOnly(), tier: .essentials))
        let library = LibraryWindowModel(
            store: fixture.store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        let main = quickAsk ? nil : MainWindowController(model: library, ask: session)
        let quick =
            quickAsk
            ? QuickAskController(
                session: session, visibleFrame: { NSScreen.main?.visibleFrame }, dictationKey: { "Fn" },
                present: { $0.orderFrontRegardless() }, openInHalo: { _, _ in false }) : nil
        quick?.monitorsOutsideClicks = false
        quick?.summon()
        let window = try #require(quick?.panel as NSWindow? ?? main?.window)
        window.setFrameAutosaveName("")
        if !quickAsk { window.orderFrontRegardless() }
        defer {
            quick?.hide()
            main?.window.close()
        }
        let root = try #require(window.contentView)
        let deadline = ContinuousClock.now + waitLimit(.seconds(4))
        while !allViews(in: root).contains(where: { $0 is AskComposerTextView }) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(allViews(in: root).contains { $0 is AskComposerTextView })
        try #require(!allViews(in: root).contains { $0.identifier?.rawValue == "AskBubbleGeometry" })

        let probe = BubbleFrames(root: root)
        let link = root.displayLink(target: probe, selector: #selector(BubbleFrames.sample(_:)))
        link.add(to: .main, forMode: .common)
        defer { link.invalidate() }
        if let quick {
            try #require(quick.openChat(chat.id))
        } else {
            library.state.open(.item(.chat, chat.id))
        }
        try await expectSettledBubble(probe)
        #expect(session.transcript?.thread.selectedPath().first?.id == saved.id)
    }

    /// Switching to another version of the first message redraws its bubble in place.
    @Test func switchedVersionBubbleDoesNotSlide() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let now = Date.now
        var chat = AskThread.start(
            text: "Revisit the plan", attachments: [], lookIn: AskScope(shipped: [.dictations, .chats]), at: now)
        let first = try #require(chat.selectedPath().first)
        try await fixture.store.createConversation(id: chat.id, firstVersion: first, attachments: [], at: now)
        let reply = try await fixture.store.beginReply(versionID: first.id, at: now)
        try await fixture.store.finishReply(
            id: reply, state: .searchOnly, text: "", modelID: nil, durationMs: nil, sources: [], at: now)
        let retried = chat.retry(versionID: first.id, at: now)
        let second = try #require(retried)
        try await fixture.store.addVersion(
            turnID: second.turnID, version: second, attachments: [], select: true, startsReply: false)
        let session = AskSession(
            store: fixture.store,
            runner: AskRunner(store: fixture.store, service: SearchOnly(), tier: .essentials))
        let library = LibraryWindowModel(
            store: fixture.store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        let main = MainWindowController(model: library, ask: session)
        let window = main.window
        window.setFrameAutosaveName("")
        window.orderFrontRegardless()
        defer { window.close() }
        let root = try #require(window.contentView)
        library.state.open(.item(.chat, chat.id))
        let deadline = ContinuousClock.now + waitLimit(.seconds(4))
        while session.transcript?.thread.selectedPath().first?.id != second.id && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(session.transcript?.thread.selectedPath().first?.id == second.id)

        let probe = BubbleFrames(root: root)
        let link = root.displayLink(target: probe, selector: #selector(BubbleFrames.sample(_:)))
        link.add(to: .main, forMode: .common)
        defer { link.invalidate() }
        await session.stepVersion(second.id, by: -1)
        try await expectSettledBubble(probe)
        #expect(session.transcript?.thread.selectedPath().first?.id == first.id)
    }

    /// The docked composer keeps its controls where they are through a card, send, a streaming reply and Stop: it
    /// grows upward and its bottom edge never moves.
    @Test func dockedComposerStaysPutThroughCardsSendStreamAndStop() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let file = fixture.support.appending(path: "plan.txt")
        try Data("Synthetic plan".utf8).write(to: file)
        let service = Streaming()
        let runner = AskRunner(store: fixture.store, service: service, tier: .essentials)
        let session = AskSession(
            store: fixture.store, runner: runner, chooseFiles: { _ in [file] },
            resolveModel: { .init(id: HardwareModelTiers.qwen4B, contextTokens: 4_096) })
        let library = LibraryWindowModel(
            store: fixture.store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        let main = MainWindowController(model: library, ask: session)
        let window = main.window
        window.setFrameAutosaveName("")
        window.orderFrontRegardless()
        defer { window.close() }
        let root = try #require(window.contentView)
        func field() -> AskComposerTextView? {
            root.layoutSubtreeIfNeeded()
            return allViews(in: root).compactMap { $0 as? AskComposerTextView }.first
        }
        func bottom() throws -> CGFloat {
            let view = try #require(field())
            return view.convert(view.bounds, to: nil).minY
        }
        try await waitFor { field() != nil }
        let composer = try #require(field())
        composer.insertText("Check the plan", replacementRange: NSRange(location: NSNotFound, length: 0))
        composer.keyDown(with: Key.returnKey.event(in: window))
        try await waitFor { session.preview?.text == "Partial" }
        let chatID = try #require(session.transcript?.thread.id)
        try await waitFor { try bottom() > 0 }
        let docked = try bottom()

        await session.attachFiles(in: window)
        try await waitFor { session.draftFiles.count == 1 }
        try await expectSettled(bottom, at: docked, "Adding a card moved the composer's bottom edge")
        await service.emit(" and more")
        try await waitFor(
            { session.preview?.text == "Partial and more" }, "preview: \(session.preview?.text ?? "none")")
        try await expectSettled(bottom, at: docked, "Streaming moved the composer's bottom edge")
        let version = try #require(session.stoppableVersion(in: chatID))
        await session.stopReply(in: chatID, versionID: version)
        await runner.waitForReply(in: chatID)
        try await waitFor { session.transcript?.thread.selectedPath().first?.reply?.state == .stopped }
        try await expectSettled(bottom, at: docked, "Stop moved the composer's bottom edge")
    }

    /// The docked composer's bottom inset is the same at every column width from 360 to 1600 points.
    @Test func dockedComposerInsetIsConstantAcrossWidths() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let now = Date.now
        let chat = AskThread.start(
            text: "Revisit the plan", attachments: [], lookIn: AskScope(shipped: [.dictations, .chats]), at: now)
        let saved = try #require(chat.selectedPath().first)
        try await fixture.store.createConversation(id: chat.id, firstVersion: saved, attachments: [], at: now)
        let reply = try await fixture.store.beginReply(versionID: saved.id, at: now)
        try await fixture.store.finishReply(
            id: reply, state: .searchOnly, text: "", modelID: nil, durationMs: nil, sources: [], at: now)
        let session = AskSession(
            store: fixture.store,
            runner: AskRunner(store: fixture.store, service: SearchOnly(), tier: .essentials))
        let library = LibraryWindowModel(
            store: fixture.store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        library.state.open(.item(.chat, chat.id))
        let main = MainWindowController(model: library, ask: session)
        let window = main.window
        window.setFrameAutosaveName("")
        window.orderFrontRegardless()
        defer { window.close() }
        let root = try #require(window.contentView)
        func insets() -> (bottom: CGFloat, column: CGFloat)? {
            root.layoutSubtreeIfNeeded()
            guard let field = allViews(in: root).compactMap({ $0 as? AskComposerTextView }).first,
                let thread = allViews(in: root).compactMap({ $0 as? AskThreadView }).first
            else { return nil }
            let box = field.convert(field.bounds, to: nil)
            let column = thread.convert(thread.bounds, to: nil)
            return (box.minY - column.minY, column.width)
        }
        try await waitFor { insets() != nil }
        var measured: [CGFloat] = []
        let sidebar = window.frame.width - (insets()?.column ?? window.frame.width)
        for width in stride(from: CGFloat(360), through: 1_600, by: 40) {
            var frame = window.frame
            frame.size.width = width + sidebar
            window.setFrame(frame, display: true)
            try await Task.sleep(for: .milliseconds(20))
            let inset = try #require(insets())
            measured.append(inset.bottom)
        }
        let first = try #require(measured.first)
        for (index, inset) in measured.enumerated() {
            #expect(abs(inset - first) <= 1, "Bottom inset changed at width \(360 + index * 40)")
        }
    }

    private func waitFor(
        _ condition: () throws -> Bool, _ comment: @autoclosure () -> String = "",
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        while ContinuousClock.now < deadline {
            if (try? condition()) == true { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(try condition(), "\(comment())", sourceLocation: sourceLocation)
    }

    /// The edge after the change has been laid out and its 0.16 s animation has ended: the last of the samples
    /// taken over half a second, so an animation frame is not read as the settled place.
    private func expectSettled(
        _ edge: () throws -> CGFloat, at expected: CGFloat, _ comment: String,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        try await Task.sleep(for: .milliseconds(500))
        let settled = try edge()
        #expect(abs(settled - expected) <= 1, "\(comment): \(expected) to \(settled)", sourceLocation: sourceLocation)
    }

    private actor Streaming: AskStreamingService {
        private var handler: (@Sendable (LLMStreamEvent) -> Void)?
        private var id: UUID?

        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            id = request.id
            handler = onEvent
            onEvent(.init(requestID: request.id, sequence: 0, kind: .text("Partial")))
            let deadline = ContinuousClock.now + waitLimit(.seconds(10))
            while ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            return .cancelled()
        }

        func emit(_ text: String) {
            guard let id else { return }
            handler?(.init(requestID: id, sequence: 1, kind: .text(text)))
        }

        func cancel(requestID: UUID) async {}
    }

    private func expectSettledBubble(_ probe: BubbleFrames) async throws {
        let sampleDeadline = ContinuousClock.now + waitLimit(.seconds(4))
        while !probe.finished && ContinuousClock.now < sampleDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(probe.finished, "Expected first bubble and steady state; \(probe.diagnostics)")
        #expect(probe.sampledEveryVisibleCycle, "Each observed visible cycle must have bubble geometry")
        let final = try #require(probe.samples.last)
        #expect(abs(final.edge - final.expectedEdge) <= 1, "The settled bubble must be right-aligned")
        for sample in probe.samples {
            #expect(abs(sample.edge - final.edge) <= 1, "The first bubble moved horizontally after it appeared")
        }
    }

    private actor SearchOnly: AskStreamingService {
        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            Issue.record("The layout fixture must not request a model")
            throw LLMServiceError.cancelled
        }
        func cancel(requestID: UUID) async {}
    }

    @MainActor private final class BubbleFrames: NSObject {
        struct Sample {
            let edge: CGFloat
            let expectedEdge: CGFloat
        }

        let root: NSView
        private(set) var samples: [Sample] = []
        private var first: CFTimeInterval?
        private(set) var finished = false
        private var ticks = 0
        private var rows = 0
        private var visible = 0
        var sampledEveryVisibleCycle: Bool { visible == samples.count }
        var diagnostics: String { "ticks=\(ticks) rows=\(rows) visible=\(visible) samples=\(samples.count)" }

        init(root: NSView) { self.root = root }

        @objc func sample(_ link: CADisplayLink) {
            ticks += 1
            guard !finished,
                let thread = allViews(in: root).compactMap({ $0 as? AskThreadView }).first,
                let row = thread.documentView?.subviews.first(where: { $0.accessibilityLabel() == "You" })
            else { return }
            rows += 1
            guard (row.layer?.presentation().map { CGFloat($0.opacity) } ?? row.alphaValue) > 0 else { return }
            visible += 1
            guard let bubble = allViews(in: row).first(where: { $0.identifier?.rawValue == "AskBubbleGeometry" }),
                !bubble.bounds.isEmpty
            else { return }

            let box = bubble.convert(bubble.bounds, to: nil)
            let clip = thread.contentView.convert(thread.contentView.bounds, to: nil)
            let width = min(HaloTokens.Layout.readingMeasure, clip.width - 2 * HaloTokens.Layout.contentInset)
            // Include any compositor translation of the AppKit row, not just the SwiftUI layout frame.
            let translation =
                row.layer.flatMap { layer in
                    layer.presentation().map { $0.frame.maxX - layer.frame.maxX }
                } ?? 0
            samples.append(.init(edge: box.maxX + translation, expectedEdge: clip.midX + width / 2))
            if first == nil { first = link.timestamp }
            if let first, link.timestamp - first >= 0.25, samples.count >= 4 { finished = true }
        }
    }
}
