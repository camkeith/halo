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
        let deadline = ContinuousClock.now + .seconds(4)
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
        quick?.summon()
        let window = try #require(quick?.panel as NSWindow? ?? main?.window)
        window.setFrameAutosaveName("")
        if !quickAsk { window.orderFrontRegardless() }
        defer {
            quick?.hide()
            main?.window.close()
        }
        let root = try #require(window.contentView)
        let deadline = ContinuousClock.now + .seconds(4)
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

    private func expectSettledBubble(_ probe: BubbleFrames) async throws {
        let sampleDeadline = ContinuousClock.now + .seconds(4)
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
