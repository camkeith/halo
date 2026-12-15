import AppKit
import HaloNotes
import Testing

@testable import HaloUI

/// The Reading view (design D5): a `Sendable` plan made off the main thread, materialized on
/// the main actor into a read-only `HaloTextView` that stays on TextKit 2.
@Suite @MainActor struct ReadingRendererTests {
    private func requireSendable<T: Sendable>(_: T.Type) {}

    private func rendered(_ source: ReadingSource) async throws -> (HaloTextView, ReadingPlan, ReadingRenderer) {
        let plan = await Task.detached { ReadingRenderer.plan(source) }.value
        let harness = EditorHarness()
        let renderer = ReadingRenderer(
            readingStyle: ReadingStyle(defaults: try #require(UserDefaults(suiteName: "ReadingRendererTests"))),
            actions: .inert)
        renderer.render(plan, into: harness.textView)
        await renderer.waitUntilIdle()
        return (harness.textView, plan, renderer)
    }

    private func draw(_ view: HaloTextView) throws {
        if let layoutManager = view.textLayoutManager { layoutManager.ensureLayout(for: layoutManager.documentRange) }
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
    }

    @Test func planIsSendableAndMadeOffTheMainThread() async {
        requireSendable(ReadingPlan.self)
        requireSendable(ReadingSource.self)
        let plan = await Task.detached { ReadingRenderer.plan(ReadingSource(text: "# Title\n\nBody text.")) }.value
        #expect(plan.text == "Title\nBody text.")
    }

    @Test func obsidianFeatureSampleShowsEveryWord() async throws {
        let text = try NoteFixtures.text("obsidian-features.md")
        let document = HaloMarkdown.parse(text)
        let (view, plan, _) = try await rendered(ReadingSource(text: text, document: document))

        // Everything the Reading view draws: its text plus the text inside table cells.
        var shown = view.string
        for attachment in plan.attachments {
            if case .table(let table) = attachment.kind {
                shown += " " + (table.header + table.rows.flatMap { $0 }).map(\.text).joined(separator: " ")
            }
        }
        let shownLower = shown.lowercased()
        // Markdown syntax that is not shown as words: block ids, footnote labels and `[x]`.
        var syntax = Set(document.blocks.compactMap(\.blockID).map { $0.lowercased() })
        syntax.formUnion(document.footnotes.map { $0.label.lowercased() })
        syntax.insert("x")
        let words = text.split { !$0.isLetter && !$0.isNumber }.map { $0.lowercased() }
        let missing = Set(words).filter { !syntax.contains($0) && !shownLower.contains($0) }
        #expect(missing.isEmpty, "missing: \(missing.sorted())")

        // Every kind of block is drawn.
        let kinds = plan.attachments.map(\.kind)
        #expect(kinds.filter { if case .table = $0 { true } else { false } }.count == 2)
        #expect(kinds.filter { if case .taskBox = $0 { true } else { false } }.count == 3)
        #expect(kinds.filter { if case .calloutIcon = $0 { true } else { false } }.count == 5)
        #expect(kinds.contains(.rule))
        #expect(plan.runs.contains { $0.role == .heading(level: 1) })
        #expect(plan.runs.contains { $0.role == .highlight })
        #expect(plan.runs.contains { $0.role == .footnoteReference })
        #expect(plan.runs.contains { $0.role == .html })
        #expect(!view.string.contains("[[Q1 planning"))
        #expect(view.string.contains("[[Hidden link]]"), "raw HTML stays text")
        #expect(!view.string.contains("^p1abcd"))
        #expect(view.string.contains("Last line with an emoji 🎉 and a tag #done."))
    }

    @Test func footnoteDefinitionSurvives() async throws {
        let (view, _, _) = try await rendered(ReadingSource(text: "The figure.[^1]\n\n[^1]: Source of the figure.\n"))
        #expect(view.string.contains("Source of the figure."))
        #expect(view.string.contains("The figure.1"))
        #expect(!view.string.contains("[^1]"))
    }

    @Test func unknownCalloutRendersAsNote() async throws {
        let (view, plan, _) = try await rendered(ReadingSource(text: "> [!faq] Questions\n> Why not?\n"))
        #expect(plan.attachments.map(\.kind).contains(.calloutIcon(type: "note")))
        #expect(plan.runs.contains { $0.role == .callout(type: "note") })
        #expect(view.string.contains("Questions\u{2028}Why not?"))
    }

    @Test func linksAreInkWithAnUnderlineAndFollowOnOneClick() async throws {
        var opened: [Link] = []
        var browsed: [URL] = []
        let source = ReadingSource(text: "See [[Q1 plan#Hiring|hiring]] and [site](https://example.com) and [[Gone]].")
        let plan = ReadingRenderer.plan(source)
        let harness = EditorHarness()
        let actions = ReadingActions(
            openNote: { opened.append($0) }, toggleTask: { _ in },
            links: LinkOpener(
                openInBrowser: { browsed.append($0) }, openInMail: { _ in }, openOutside: { _ in },
                confirm: { _, _ in false }, loadImage: { _ in nil }),
            resolver: { $0.target != "Gone" })
        let renderer = ReadingRenderer(
            readingStyle: ReadingStyle(defaults: try #require(UserDefaults(suiteName: "ReadingRendererTests"))),
            actions: actions)
        renderer.render(plan, into: harness.textView)
        let view = harness.textView
        #expect(view.string == "See hiring and site\u{2009}\u{2197} and Gone.")
        let storage = try #require(view.textStorage)
        let hiring = (view.string as NSString).range(of: "hiring").location
        let site = (view.string as NSString).range(of: "site").location
        let gone = (view.string as NSString).range(of: "Gone").location
        #expect(
            storage.attribute(.underlineStyle, at: hiring, effectiveRange: nil) as? Int
                == NSUnderlineStyle.single.rawValue)
        #expect(
            srgb(storage.attribute(.foregroundColor, at: hiring, effectiveRange: nil) as? NSColor)
                == HaloTokens.Color.ink.light)
        #expect(
            storage.attribute(.underlineStyle, at: gone, effectiveRange: nil) as? Int
                == NSUnderlineStyle([.single, .patternDot]).rawValue)
        #expect(storage.attribute(.toolTip, at: site, effectiveRange: nil) as? String == "Opens in your browser")
        #expect(view.isEditable == false)

        view.clicked(onLink: try #require(storage.attribute(.link, at: hiring, effectiveRange: nil)), at: hiring)
        view.clicked(onLink: try #require(storage.attribute(.link, at: site, effectiveRange: nil)), at: site)
        #expect(opened.map(\.target) == ["Q1 plan"])
        #expect(browsed == [URL(string: "https://example.com")!])
    }

    @Test func renderingNeverChangesTheSource() async throws {
        let text = try NoteFixtures.text("obsidian-features.md")
        let copy = text
        let harness = EditorHarness(text: text)
        let plan = await Task.detached { ReadingRenderer.plan(ReadingSource(text: copy)) }.value
        let reading = EditorHarness()
        let renderer = ReadingRenderer(
            readingStyle: ReadingStyle(defaults: try #require(UserDefaults(suiteName: "ReadingRendererTests"))),
            actions: .inert)
        renderer.render(plan, into: reading.textView)
        #expect(Array(harness.textView.string.utf16) == Array(text.utf16))
        #expect(Array(copy.utf16) == Array(text.utf16))
    }

    @Test func staysOnTextKit2AfterRendering() async throws {
        let text = try NoteFixtures.text("obsidian-features.md")
        let (view, _, _) = try await rendered(ReadingSource(text: text))
        try draw(view)
        #expect(view.textLayoutManager != nil)
        #expect(view.didSwitchToTextKit1 == false)
        #expect(!view.subviews.isEmpty, "attachment views are placed")
    }

    @Test func largePlanIsStyledViewportFirstThenCompletely() async throws {
        let text = NoteFixture.large(words: 50_000, seed: 15)
        let (view, plan, renderer) = try await rendered(ReadingSource(text: text))
        await renderer.waitUntilIdle()
        #expect(view.string == plan.text)
        let lastLink = try #require(plan.runs.last { if case .link = $0.role { true } else { false } })
        #expect(view.textStorage?.attribute(.link, at: lastLink.range.location, effectiveRange: nil) != nil)
        #expect(view.didSwitchToTextKit1 == false)
    }
}
