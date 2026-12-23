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

    /// Every kind previews in the message's order from memory: "2 of 4", the PDF, the image, the text and an
    /// unreadable kind's thumbnail; Edit on pasted text opens the message editor; no file is written.
    @Test func everyKindPreviewsInOrderAndPastedTextOffersEdit() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let pdf = AskDraftAttachment(data: Self.pdf(pages: 1), kind: "pdf", pageCount: 1)
        let image = AskDraftAttachment(data: Self.png(), kind: "image")
        let pasted = AskDraftAttachment(
            data: Data("Pasted notes about the orchard".utf8), kind: "pasted",
            extractedText: "Pasted notes about the orchard")
        let binary = AskDraftAttachment(data: Data([0, 1, 2, 3, 4]), kind: "file")
        let attachments = [
            AskAttachmentRef(blobHash: pdf.hash, name: "Plan.pdf"),
            AskAttachmentRef(blobHash: image.hash, name: "Photo.png"),
            AskAttachmentRef(blobHash: pasted.hash, name: "Pasted text"),
            AskAttachmentRef(blobHash: binary.hash, name: "Archive.bin"),
        ]
        let now = Date.now
        let thread = AskThread.start(
            text: "Preview these", attachments: attachments, lookIn: .init(shipped: [.dictations, .chats]), at: now)
        let version = try #require(thread.selectedPath().first)
        try await store.createConversation(
            id: thread.id, firstVersion: version, attachments: [pdf, image, pasted, binary], at: now)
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
                $0.accessibilityLabel() == "Attachment, Plan.pdf, PDF, 1 page"
            }
        }
        func panel() -> NSWindow? { window.childWindows?.first { $0.title != "" } }
        func position() -> String? {
            guard let view = panel()?.contentView else { return nil }
            return allViews(in: view).compactMap { $0 as? NSTextField }.map(\.stringValue).first {
                $0.hasSuffix("of 4")
            }
        }
        try await waitUntil("The sent cards did not mount") { card() != nil }
        let temp = FileManager.default.temporaryDirectory
        let before = try diskPaths(temp: temp, store: fixture.root)
        let anchor = try #require(card())
        anchor.performClick(nil)
        let preview = session.attachmentPreview
        try await waitUntil("The PDF did not open") { preview.showing == .pdf }
        #expect(position() == "1 of 4")
        let opened = try #require(panel())
        #expect(opened.parent === window)

        func key(_ character: String, code: UInt16) throws {
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: opened.windowNumber, context: nil, characters: character,
                    charactersIgnoringModifiers: character, isARepeat: false, keyCode: code))
            opened.sendEvent(event)
        }
        let right = String(UnicodeScalar(NSRightArrowFunctionKey)!)
        try key(right, code: 124)
        try await waitUntil("The image did not open second") { preview.showing == .image }
        #expect(opened.title == "Photo.png")
        #expect(position() == "2 of 4")
        try key(right, code: 124)
        try await waitUntil("The pasted text did not open third") { preview.showing == .text }
        #expect(opened.title == "Pasted text")
        let openedContent = try #require(opened.contentView)
        let shownText = allViews(in: openedContent).compactMap { $0 as? NSTextView }.first
        #expect(shownText?.string == "Pasted notes about the orchard")
        #expect(shownText?.isEditable == false)
        let edit = try #require(
            allViews(in: openedContent).compactMap { $0 as? NSButton }.first { $0.title == "Edit" && !$0.isHidden })
        try key(right, code: 124)
        try await waitUntil("The unreadable kind did not show its thumbnail") { preview.showing == .thumbnail }
        #expect(edit.isHidden)
        #expect(position() == "4 of 4")
        try key(String(UnicodeScalar(NSLeftArrowFunctionKey)!), code: 123)
        try await waitUntil("Left arrow did not return to the pasted text") { preview.showing == .text }
        #expect(!edit.isHidden)
        edit.performClick(nil)
        #expect(panel() == nil)
        #expect(session.edit?.versionID == version.id)

        let after = try diskPaths(temp: temp, store: fixture.root)
        for (old, new) in zip(before, after) {
            #expect(Set(new).subtracting(old).isEmpty)
            #expect(Set(old).subtracting(new).isEmpty)
        }
    }

    /// A draft card previews its own bytes before anything is sent; the library is untouched.
    @Test func draftImagePreviewsFromMemoryBeforeSend() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let session = AskSession(
            store: store, runner: AskRunner(store: store, service: NoGeneration(), tier: .essentials))
        let draft = AskDraftAttachment(data: Self.png(), kind: "image")
        let file = AskSession.DraftFile(
            file: .init(
                reference: AskAttachmentRef(blobHash: draft.hash, name: "Sketch.png"), draft: draft,
                unreadableMessage: nil, extractedTextWasTruncated: false))
        let item = AskViewInputs.draftPreview(file)
        guard case .memory(let bytes) = item.source else {
            Issue.record("A draft with bytes must preview from memory")
            return
        }
        #expect(bytes == Self.png())
        #expect(item.kind == "image")

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 600), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let anchor = NSButton(title: "Sketch", target: nil, action: nil)
        window.contentView = anchor
        defer { window.close() }
        let before = try diskPaths(temp: FileManager.default.temporaryDirectory, store: fixture.root)
        session.attachmentPreview.show([item], at: 0, from: anchor)
        try await waitUntil("The draft image did not open") { session.attachmentPreview.showing == .image }
        let child = try #require(window.childWindows?.first)
        #expect(child.title == "Sketch.png")
        session.attachmentPreview.close()
        #expect(window.childWindows?.isEmpty != false)
        #expect(try diskPaths(temp: FileManager.default.temporaryDirectory, store: fixture.root) == before)
    }

    /// The file fills the window under its row of buttons, and the window stays on the screen, however large a photo is.
    @Test(arguments: ["pdf", "text", "photo", "icon"]) func aFileFillsItsWindow(kind: String) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let window = NSWindow(
            contentRect: NSRect(x: 300, y: 250, width: 900, height: 600), styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let card = NSButton(title: "Card", target: nil, action: nil)
        window.contentView?.addSubview(card)
        window.makeKeyAndOrderFront(nil)
        let preview = AttachmentPreviewController(store: fixture.store)
        defer { preview.close() }
        let (data, code): (Data, String) =
            switch kind {
            case "pdf": (Self.pdf(pages: 1), "pdf")
            case "photo": (Self.png(width: 4032, height: 3024), "image")
            case "icon": (Self.png(width: 64, height: 48), "image")
            default: (Data("Jon asked for the pricing slide first.".utf8), "text")
            }
        preview.show([.init(source: .memory(data), name: "File", kind: code)], at: 0, from: card)
        try await waitUntil("the preview") { preview.showing != .none && window.childWindows?.isEmpty == false }
        let panel = try #require(window.childWindows?.first)
        let content = try #require(panel.contentView)
        content.layoutSubtreeIfNeeded()
        let file = try #require(
            content.subviews.first {
                !$0.isHidden && ($0 is PDFView || $0 is NSImageView || $0 is NSScrollView)
            })
        #expect(file.frame.width >= 500 && file.frame.height >= 500, "\(kind) \(file.frame)")
        #expect(content.frame.size.height < 700, "\(kind) \(content.frame)")
        let screen = try #require(panel.screen).frame
        #expect(screen.contains(panel.frame), "\(kind) \(panel.frame) on \(screen)")
    }

    private static func png(width: Int = 8, height: Int = 8) -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        return rep?.representation(using: .png, properties: [:]) ?? Data()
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
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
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
