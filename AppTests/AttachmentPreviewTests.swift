import AppKit
import HaloCore
import HaloData
import HaloUI
import PDFKit
import Testing

@testable import Halo

@Suite(.serialized) @MainActor struct AttachmentPreviewTests {
    @Test func sentPDFsPreviewInMessageOrderAndReturnFocusWithoutWritingFiles() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let first = AskDraftAttachment(data: Self.pdf(pages: 1), kind: "pdf", pageCount: 1)
        let second = AskDraftAttachment(data: Self.pdf(pages: 2), kind: "pdf", pageCount: 2)
        let attachments = [
            AskAttachmentRef(blobHash: first.hash, name: "First.pdf"),
            AskAttachmentRef(blobHash: second.hash, name: "Second.pdf"),
        ]
        let now = Date.now
        let thread = AskThread.start(
            text: "Preview these PDFs", attachments: attachments, lookIn: .init(shipped: [.dictations, .chats]), at: now
        )
        let version = try #require(thread.selectedPath().first)
        try await store.createConversation(id: thread.id, firstVersion: version, attachments: [first, second], at: now)
        let reply = try await store.beginReply(versionID: version.id, at: now)
        try await store.finishReply(
            id: reply, state: .searchOnly, text: "", modelID: nil, durationMs: nil, sources: [], at: now)

        let library = LibraryWindowModel(store: store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        library.state.open(.item(.chat, thread.id))
        let session = AskSession(
            store: store, runner: AskRunner(store: store, service: NoGeneration(), tier: .essentials))
        let controller = MainWindowController(model: library, ask: session)
        let window = controller.window
        window.setFrameAutosaveName("")
        defer { window.close() }
        let content = try #require(window.contentView)
        func card() -> NSButton? {
            content.layoutSubtreeIfNeeded()
            return allViews(in: content).compactMap { $0 as? NSButton }.first {
                $0.accessibilityLabel() == "Attachment, First.pdf, PDF, 1 page"
            }
        }
        func preview() -> (NSWindow, PDFView)? {
            for child in window.childWindows ?? [] {
                if let view = child.contentView,
                    let pdf = allViews(in: view).compactMap({ $0 as? PDFView }).first
                {
                    return (child, pdf)
                }
            }
            return nil
        }
        try await waitUntil("The sent message did not mount") {
            content.layoutSubtreeIfNeeded()
            return session.transcript?.thread.id == thread.id
                && allViews(in: content).contains {
                    ($0 as? NSButton)?.identifier?.rawValue == "Edit"
                }
        }
        let temp = FileManager.default.temporaryDirectory
        let pathsBefore = try diskPaths(temp: temp, store: fixture.root)
        try await waitUntil("The sent PDF card has no actionable preview") { card() != nil }
        let anchor = try #require(card())
        anchor.performClick(nil)
        try await waitUntil("The saved PDF did not open in a child panel") { preview()?.1.document?.pageCount == 1 }
        let (panel, pdf) = try #require(preview())
        defer { panel.close() }
        #expect(pdf.document?.documentURL == nil)
        #expect(panel.title == "First.pdf")
        #expect(panel.parent === window)
        #expect(panel.styleMask.contains(.nonactivatingPanel))

        func key(_ character: String, code: UInt16) throws {
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: panel.windowNumber, context: nil, characters: character,
                    charactersIgnoringModifiers: character, isARepeat: false, keyCode: code))
            panel.sendEvent(event)
        }
        try key(String(UnicodeScalar(NSRightArrowFunctionKey)!), code: 124)
        try await waitUntil("Right arrow did not open the second saved PDF") { pdf.document?.pageCount == 2 }
        #expect(pdf.document?.documentURL == nil)
        #expect(panel.title == "Second.pdf")
        try key(String(UnicodeScalar(NSLeftArrowFunctionKey)!), code: 123)
        try await waitUntil("Left arrow did not return to the first PDF") { pdf.document?.pageCount == 1 }
        try key("\u{1b}", code: 53)
        #expect(preview() == nil)
        #expect(window.firstResponder === anchor)
        let pathsAfter = try diskPaths(temp: temp, store: fixture.root)
        for (before, after) in zip(pathsBefore, pathsAfter) {
            let added = Set(after).subtracting(before)
            let removed = Set(before).subtracting(after)
            #expect(added.isEmpty)
            #expect(removed.isEmpty)
        }
    }

    private func diskPaths(temp: URL, store: URL) throws -> [[String]] {
        let files = FileManager.default
        // The shared system directory churns unrelated macOS working directories during hosted tests.
        let tempFiles = try files.contentsOfDirectory(at: temp, includingPropertiesForKeys: [.isRegularFileKey])
            .filter { url in
                guard !url.lastPathComponent.hasPrefix("halo-slot.") else { return false }
                return try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
            }
        return [
            tempFiles.map(\.lastPathComponent).sorted(),
            try files.subpathsOfDirectory(atPath: store.path).sorted(),
        ]
    }

    private static func pdf(pages: Int) -> Data {
        let bytes = NSMutableData()
        var bounds = CGRect(x: 0, y: 0, width: 200, height: 200)
        guard let consumer = CGDataConsumer(data: bytes as CFMutableData),
            let context = CGContext(consumer: consumer, mediaBox: &bounds, nil)
        else { return Data() }
        for _ in 0..<pages {
            context.beginPDFPage(nil)
            context.fill(CGRect(x: 20, y: 20, width: 60, height: 60))
            context.endPDFPage()
        }
        context.closePDF()
        return bytes as Data
    }

    private func waitUntil(_ message: Comment, at location: SourceLocation = #_sourceLocation, _ ready: () -> Bool)
        async throws
    {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        try #require(ready(), message, sourceLocation: location)
    }

    private actor NoGeneration: AskStreamingService {
        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            Issue.record("The PDF preview must not start a model")
            throw LLMServiceError.cancelled
        }
        func cancel(requestID: UUID) async {}
    }
}
