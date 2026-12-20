import AppKit
import HaloNotes
import PDFKit
import Testing

@testable import HaloUI

/// Embeds in the Reading view (design D12): images and PDFs from bytes the App supplies, note
/// and block embeds one level deep, and every link inside a PDF routed through `LinkPolicy`.
@Suite @MainActor struct EmbedRenderTests {
    private func render(_ source: ReadingSource) throws -> (HaloTextView, ReadingPlan) {
        let plan = ReadingRenderer.plan(source)
        let harness = EditorHarness()
        let renderer = ReadingRenderer(
            readingStyle: ReadingStyle(defaults: try #require(UserDefaults(suiteName: "EmbedRenderTests"))),
            actions: .inert)
        renderer.render(plan, into: harness.textView)
        return (harness.textView, plan)
    }

    private func note(_ title: String, _ text: String) -> EmbeddedNote {
        EmbeddedNote(title: title, text: text, document: HaloMarkdown.parse(text))
    }

    static func png() -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 20, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.representation(using: .png, properties: [:])!
    }

    @Test func cyclicEmbed() throws {
        let (view, _) = try render(ReadingSource(text: "Intro.\n\n![[A]]\n", titleKey: "a"))
        #expect(view.string.contains("Can't embed a note in itself."))
    }

    @Test func blockEmbedRendersOnlyThatBlock() throws {
        let target = note("Q1 plan", "First para.\n\nTarget para. ^abc\n\nOther para.\n")
        let (view, plan) = try render(ReadingSource(text: "![[Q1 plan#^abc]]\n", notes: ["q1 plan": target]))
        #expect(view.string.contains("Target para."))
        #expect(!view.string.contains("First para."))
        #expect(!view.string.contains("Other para."))
        #expect(!view.string.contains("Target para. ^abc"), "the block id is hidden")
        #expect(plan.runs.contains { $0.role == .embed })
        #expect(plan.runs.contains { $0.role == .embedTitle })
    }

    @Test func headingEmbedRendersItsSection() throws {
        let target = note("Plan", "# Plan\n\n## Budget\n\nMoney.\n\n## Hiring\n\nPeople.\n")
        let (view, _) = try render(ReadingSource(text: "![[Plan#Budget]]\n", notes: ["plan": target]))
        #expect(view.string.contains("Money."))
        #expect(!view.string.contains("People."))
    }

    @Test func nestedEmbedRendersAsALink() throws {
        let outer = note("Outer", "Outer text.\n\n![[Deep]]\n")
        let deep = note("Deep", "Deep content.\n")
        let (view, plan) = try render(ReadingSource(text: "![[Outer]]\n", notes: ["outer": outer, "deep": deep]))
        #expect(view.string.contains("Outer text."))
        #expect(!view.string.contains("Deep content."))
        let deepLink = plan.runs.first {
            if case .link(.note(let link)) = $0.role { link.target == "Deep" } else { false }
        }
        #expect(deepLink != nil)
    }

    @Test func missingAttachmentShowsItsNameAsAnUnresolvedLink() throws {
        let (view, plan) = try render(ReadingSource(text: "![[gone.png]]\n"))
        #expect(view.string == "gone.png")
        #expect(plan.attachments.isEmpty)
        #expect(
            view.textStorage?.attribute(.underlineStyle, at: 0, effectiveRange: nil) as? Int
                == NSUnderlineStyle([.single, .patternDot]).rawValue)
    }

    @Test func missingNoteEmbedIsAnUnresolvedLink() throws {
        let (view, _) = try render(ReadingSource(text: "![[Nowhere]]\n"))
        #expect(view.string == "Nowhere")
        #expect(
            view.textStorage?.attribute(.underlineStyle, at: 0, effectiveRange: nil) as? Int
                == NSUnderlineStyle([.single, .patternDot]).rawValue)
    }

    @Test func embedsAreReadThroughTheAppsSource() async throws {
        let png = Self.png()
        let source = EmbedSource(
            attachmentData: { name in name == "pic.png" ? png : nil },
            note: { key in
                key == "weekly"
                    ? EmbeddedNote(title: "Weekly", text: "Week.", document: HaloMarkdown.parse("Week.")) : nil
            })
        let resolved = await ReadingSource(text: "![[pic.png]]\n\n![[Weekly]]\n\n![[Self]]\n", titleKey: "self")
            .resolvingEmbeds(using: source)
        #expect(resolved.attachments["pic.png"] == png)
        #expect(resolved.notes["weekly"]?.title == "Weekly")
        #expect(resolved.notes["self"] == nil)
        let plan = ReadingRenderer.plan(resolved)
        #expect(plan.attachments.map(\.kind).contains(.image(name: "pic.png")))
        #expect(plan.text.contains("Week."))
    }

    @Test func reviewedEmbedsUseTheirExactOccurrenceAndNeverFallBack() async throws {
        let text = "![[Repeated]]\n\n![[Repeated]]\n\n![[photo.png]]\n"
        let first = (text as NSString).range(of: "![[Repeated]]")
        let exact = EmbeddedNote(
            title: "Exact note", text: "Approved target.", document: HaloMarkdown.parse("Approved target."))
        let wrong = EmbeddedNote(
            title: "Incorrect fallback", text: "Fallback body.", document: HaloMarkdown.parse("Fallback body."))
        let png = Self.png()
        let embeds = EmbedSource(
            attachmentData: { _ in nil }, note: { _ in wrong },
            reviewed: { link in
                if link.range == first { return .note(exact) }
                if link.target == "photo.png" {
                    return .attachment(name: "Reviewed.png", contentType: "image/png", bytes: png)
                }
                return .unavailable
            })
        let input = await ReadingSource(text: text).resolvingEmbeds(using: embeds)
        let plan = ReadingRenderer.plan(input)
        #expect(plan.text.contains("Exact note"))
        #expect(plan.text.contains("Approved target."))
        #expect(plan.text.contains("Repeated"))
        #expect(!plan.text.contains("Fallback body."))
        #expect(plan.attachments.map(\.kind).contains(.image(name: "Reviewed.png")))
        #expect(plan.files["Reviewed.png"] == png)
    }

    @Test func pdfLink() async throws {
        // A one-page PDF with a file: link and an https link.
        let page = try #require(PDFPage(image: NSImage(data: Self.png())!))
        let fileLink = PDFAnnotation(
            bounds: NSRect(x: 0, y: 0, width: 10, height: 10), forType: .link, withProperties: nil)
        fileLink.url = URL(fileURLWithPath: "/Applications/Calculator.app")
        let webLink = PDFAnnotation(
            bounds: NSRect(x: 10, y: 0, width: 10, height: 10), forType: .link, withProperties: nil)
        webLink.url = URL(string: "https://example.com/paper")
        page.addAnnotation(fileLink)
        page.addAnnotation(webLink)
        let built = PDFDocument()
        built.insert(page, at: 0)
        let data = try #require(built.dataRepresentation())
        let document = try #require(PDFDocument(data: data))
        let urls = try #require(document.page(at: 0)).annotations.compactMap(\.url)
        #expect(urls.count == 2)

        var asked: [String] = []
        var browsed: [URL] = []
        var outside: [URL] = []
        let policy = LinkPolicy(
            opener: LinkOpener(
                openInBrowser: { browsed.append($0) }, openInMail: { _ in }, openOutside: { outside.append($0) },
                confirm: { message, _ in
                    asked.append(message)
                    return false
                }, loadImage: { _ in nil }))
        let sheet = PDFSheet(document: document, name: "Paper.pdf", policy: policy)
        #expect(sheet.pdfView.delegate === sheet)
        #expect(sheet.panel.isRestorable == false)

        for url in urls { sheet.pdfViewWillClick(onLink: sheet.pdfView, with: url) }
        for _ in 0..<20 where asked.isEmpty { await Task.yield() }
        #expect(asked == ["Open /Applications/Calculator.app? It opens outside Halo."])
        #expect(browsed == [URL(string: "https://example.com/paper")!])
        #expect(outside.isEmpty, "a no leaves the file closed")
    }

    @Test func pdfEmbedShowsACard() throws {
        let page = try #require(PDFPage(image: NSImage(data: Self.png())!))
        let built = PDFDocument()
        built.insert(page, at: 0)
        let data = try #require(built.dataRepresentation())
        let (view, plan) = try render(ReadingSource(text: "![[Paper.pdf]]\n", attachments: ["Paper.pdf": data]))
        #expect(plan.attachments.map(\.kind) == [.pdf(name: "Paper.pdf")])
        #expect(PDFCardView.pages(1) == "1 page")
        #expect(PDFCardView.pages(3) == "3 pages")
        let layoutManager = try #require(view.textLayoutManager)
        layoutManager.ensureLayout(for: layoutManager.documentRange)
        layoutManager.textViewportLayoutController.layoutViewport()
        #expect(view.didSwitchToTextKit1 == false)
    }

    @Test func hostViewStaysOnTextKit2() throws {
        let target = note("Q1 plan", "Target para. ^abc\n")
        let (view, _) = try render(
            ReadingSource(
                text: "![[pic.png]]\n\n![[Q1 plan#^abc]]\n\n![[Me]]\n", titleKey: "me", notes: ["q1 plan": target],
                attachments: ["pic.png": Self.png()]))
        let layoutManager = try #require(view.textLayoutManager)
        layoutManager.ensureLayout(for: layoutManager.documentRange)
        layoutManager.textViewportLayoutController.layoutViewport()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        #expect(view.textLayoutManager != nil)
        #expect(view.didSwitchToTextKit1 == false)
        #expect(ReadingTableTests.descendants(of: view).contains { $0 is ImageEmbedView })
    }
}
