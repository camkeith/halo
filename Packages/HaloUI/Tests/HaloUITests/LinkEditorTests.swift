import AppKit
import HaloNotes
import Synchronization
import Testing

@testable import HaloUI

/// The link editor (add-notes-live-editing D5): Text and Target, note or URL, escaping that a typed value cannot
/// break, Remove Link, Open, and no fetch.
@Suite(.serialized) @MainActor struct LinkEditorTests {
    private func editor(_ text: String, runs: [EditorTaintRun] = []) -> EditorHarness {
        let harness = EditorHarness(text: text, runs: runs)
        harness.window.orderFront(nil)
        var source = CompletionSource(notes: {
            [
                NoteCandidate(title: "Roadmap", url: "halo://note/roadmap"),
                NoteCandidate(title: "A|B", url: "halo://note/ab"),
                NoteCandidate(title: "2026-12-10"),
            ]
        })
        source.dailyNoteDate = { title in
            title == "2026-12-10" ? Date(timeIntervalSince1970: 1_797_000_000) : nil
        }
        source.dailyNoteTitle = { _ in "2026-12-11" }
        harness.textView.completionSource = source
        return harness
    }

    private func source() -> CompletionSource {
        CompletionSource(notes: { [NoteCandidate(title: "Roadmap", url: "halo://note/roadmap")] })
    }

    /// The one link `markdown` parses to, which must span it whole.
    private func onlyLink(_ markdown: String) throws -> Link {
        let links = HaloMarkdown.parse(markdown).links
        try #require(links.count == 1)
        let link = try #require(links.first)
        #expect(link.range == NSRange(location: 0, length: (markdown as NSString).length))
        return link
    }

    @Test func noteLinkFromASelection() throws {
        let harness = editor(
            "See the plan today", runs: [EditorTaintRun(start: 4, end: 12, label: .thirdParty)])
        let view = harness.textView
        let undo = try #require(view.undoManager)
        view.setSelectedRange(NSRange(location: 4, length: 8))
        view.formatLink(nil)
        let controller = try #require(view.componentChoosers.linkController)
        #expect(controller.model.text == "the plan")
        #expect(controller.model.firstField == .target)
        controller.model.target = "Road"
        controller.model.choose(try #require(controller.model.matches.first))
        controller.done()
        harness.endEvent()
        #expect(view.string == "See [[Roadmap|the plan]] today")
        #expect(view.taintRuns == [EditorTaintRun(start: 14, end: 22, label: .thirdParty)])
        #expect(undo.undoActionName == "Insert Link")
        undo.undo()
        #expect(view.string == "See the plan today")
        #expect(harness.window.firstResponder === view)
    }

    @Test func textTakesKeyWhenEmpty() {
        #expect(LinkEditorModel(source: source()).firstField == .text)
        #expect(LinkEditorModel(text: "words", source: source()).firstField == .target)
        #expect(LinkEditorView.textLabel == "Link text")
        #expect(LinkEditorView.targetLabel == "Link target")
    }

    @Test func aURLChangeRewritesOnlyTheTarget() throws {
        let text = "See [the site](https://a.example/x) now"
        let harness = editor(text, runs: [EditorTaintRun(start: 5, end: 13, label: .thirdParty)])
        let view = harness.textView
        let undo = try #require(view.undoManager)
        view.setSelectedRange(NSRange(location: 8, length: 0))
        view.editLink(nil)
        let controller = try #require(view.componentChoosers.linkController)
        #expect(controller.model.text == "the site")
        #expect(controller.model.target == "https://a.example/x")
        #expect(controller.model.opensInBrowser)
        controller.model.target = "https://a.example/y"
        controller.done()
        harness.endEvent()
        #expect(view.string == "See [the site](https://a.example/y) now")
        #expect(view.taintRuns == [EditorTaintRun(start: 5, end: 13, label: .thirdParty)])
        #expect(undo.undoActionName == "Edit Link")
        undo.undo()
        #expect(view.string == text)
    }

    @Test func removeLinkKeepsTheText() throws {
        let harness = editor(
            "See [[Roadmap|the plan]] today", runs: [EditorTaintRun(start: 14, end: 22, label: .thirdParty)])
        let view = harness.textView
        let undo = try #require(view.undoManager)
        view.setSelectedRange(NSRange(location: 16, length: 0))
        view.editLink(nil)
        let controller = try #require(view.componentChoosers.linkController)
        #expect(controller.model.target == "Roadmap")
        #expect(controller.model.text == "the plan")
        controller.finish(.remove)
        harness.endEvent()
        #expect(view.string == "See the plan today")
        #expect(view.taintRuns == [EditorTaintRun(start: 4, end: 12, label: .thirdParty)])
        #expect(undo.undoActionName == "Remove Link")
        undo.undo()
        #expect(view.string == "See [[Roadmap|the plan]] today")
    }

    @Test func escapingKeepsOneLink() throws {
        let model = LinkEditorModel(text: "a [b] c\\d\nnext", target: "https://example.com", source: source())
        let markdown = try #require(model.markdown)
        #expect(markdown == "[a \\[b\\] c\\\\d next](https://example.com)")
        let link = try onlyLink(markdown)
        #expect(link.display == "a [b] c\\d next")
        #expect(link.target == "https://example.com")
        for url in ["https://example.com/a b", "https://example.com/a(b", "https://example.com/<x>"] {
            let written = try #require(LinkEditorModel(text: "site", target: url, source: source()).markdown)
            #expect(written.hasPrefix("[site](<"), "\(written)")
            #expect(try onlyLink(written).target == url, "\(written)")
        }
        let balanced = try #require(
            LinkEditorModel(text: "site", target: "https://e.com/a_(b)", source: source()).markdown)
        #expect(balanced == "[site](https://e.com/a_(b))")
        #expect(try onlyLink(balanced).target == "https://e.com/a_(b)")
    }

    @Test func autolinkWhenTheTextIsTheURL() throws {
        let same = LinkEditorModel(text: "https://example.com", target: "https://example.com", source: source())
        #expect(same.markdown == "<https://example.com>")
        #expect(
            LinkEditorModel(target: "mailto:jon@example.com", source: source()).markdown == "<mailto:jon@example.com>")
        #expect(try onlyLink("<https://example.com>").target == "https://example.com")
    }

    @Test func noteTitlesAWikilinkCannotHoldFallBack() throws {
        let pipe = try #require(LinkEditorModel(target: "A|B", source: editor("").textView.completionSource!).markdown)
        #expect(pipe == InsertItem.link(title: "A|B", url: "halo://note/ab"))
        #expect(try onlyLink(pipe).target == "halo://note/ab")
        let brackets = try #require(
            LinkEditorModel(text: "x ]] y", target: "Roadmap", source: source()).markdown)
        #expect(brackets == InsertItem.link(title: "x ]] y", url: "halo://note/roadmap"))
        #expect(try onlyLink(brackets).target == "halo://note/roadmap")
        let plain = try #require(LinkEditorModel(text: "the plan", target: "Roadmap", source: source()).markdown)
        #expect(plain == "[[Roadmap|the plan]]")
        #expect(LinkEditorModel(text: "Roadmap", target: "Roadmap", source: source()).markdown == "[[Roadmap]]")
        #expect(LinkEditorModel(target: "Roadmap#Budget", source: source()).markdown == "[[Roadmap#Budget]]")
        #expect(LinkEditorModel(text: "words", source: source()).markdown == nil)
    }

    /// The editor never loads a URL: a URL protocol that counts every request sees none.
    @Test func nothingIsFetched() throws {
        LoadSpy.count.store(0, ordering: .relaxed)
        URLProtocol.registerClass(LoadSpy.self)
        defer { URLProtocol.unregisterClass(LoadSpy.self) }
        let harness = editor("See [the site](https://a.example/x) now")
        let view = harness.textView
        var followed: [String] = []
        view.followLink = { followed.append($0.target) }
        view.setSelectedRange(NSRange(location: 8, length: 0))
        view.editLink(nil)
        let controller = try #require(view.componentChoosers.linkController)
        controller.model.target = "https://b.example/page"
        controller.open()
        controller.done()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        #expect(followed == ["https://b.example/page"])
        #expect(LoadSpy.count.load(ordering: .relaxed) == 0)
    }

    @Test func aDailyNoteLinkOffersTheDatePicker() throws {
        let harness = editor("Due [[2026-12-10]] for Jon")
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 8, length: 0))
        view.editLink(nil)
        let controller = try #require(view.componentChoosers.linkController)
        #expect(controller.model.dailyDate != nil)
        #expect(controller.model.showsDatePicker)
        controller.model.pick(Date())
        #expect(controller.model.target == "2026-12-11")
        controller.done()
        #expect(view.string == "Due [[2026-12-11]] for Jon")
        #expect(view.undoManager?.undoActionName == "Edit Link")
        #expect(LinkEditorModel(target: "Roadmap", source: source()).dailyDate == nil)
    }

    /// The spec's "Follow and edit a note link in a table row".
    @Test func aNoteLinkInATableRow() throws {
        let text = "| Name | Link |\n| --- | --- |\n| Plan | [[Roadmap\\|the plan]] |"
        let harness = editor(text)
        let view = harness.textView
        let inside = (text as NSString).range(of: "the plan").location
        view.setSelectedRange(NSRange(location: inside, length: 0))
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                windowNumber: harness.window.windowNumber, context: nil, characters: "k",
                charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40))
        #expect(view.performKeyEquivalent(with: event))
        let controller = try #require(view.componentChoosers.linkController)
        #expect(controller.model.target == "Roadmap")
        #expect(controller.model.text == "the plan")
        controller.model.text = "our plan"
        controller.done()
        let row = "| Plan | [[Roadmap\\|our plan]] |"
        #expect(view.string == "| Name | Link |\n| --- | --- |\n" + row)
        #expect(HaloMarkdown.parse(view.string).links.map(\.target) == ["Roadmap"])
        #expect(HaloMarkdown.parse(view.string).links.first?.display == "our plan")
    }

    @Test func commandKOutsideALinkIsThePalette() throws {
        let harness = editor("Plain words")
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 3, length: 0))
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                windowNumber: harness.window.windowNumber, context: nil, characters: "k",
                charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40))
        #expect(!view.performKeyEquivalent(with: event))
        #expect(view.componentChoosers.linkController == nil)
        let item = NSMenuItem(title: "", action: #selector(HaloTextView.editLink(_:)), keyEquivalent: "")
        #expect(!view.validateUserInterfaceItem(item))
        view.load("See [[Roadmap]]", runs: [])
        view.setSelectedRange(NSRange(location: 15, length: 0))
        #expect(view.validateUserInterfaceItem(item))
    }

    @Test func escapeAndCommandWChangeNothing() throws {
        let harness = editor("See [[Roadmap]] now")
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 7, length: 0))
        view.editLink(nil)
        var controller = try #require(view.componentChoosers.linkController)
        controller.model.target = "Other"
        controller.keyView.cancelOperation(nil)
        #expect(view.string == "See [[Roadmap]] now")
        #expect(view.undoManager?.canUndo == false)
        view.editLink(nil)
        controller = try #require(view.componentChoosers.linkController)
        let commandW = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil,
                characters: "w", charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13))
        #expect(controller.keyView.performKeyEquivalent(with: commandW))
        #expect(view.componentChoosers.linkController == nil)
        #expect(view.string == "See [[Roadmap]] now")
        #expect(harness.window.firstResponder === view)
    }

    /// Edits touch only what differs, so shared characters keep their provenance; a surrogate pair is never split.
    @Test func minimalEdits() {
        func edits(_ old: String, _ new: String) -> [String] {
            HaloTextView.minimalEdits(from: old, to: new, at: 10).map {
                "\($0.range.location),\($0.range.length):\($0.text)"
            }
        }
        #expect(edits("[s](https://a/x)", "[s](https://a/y)") == ["24,1:y"])
        #expect(edits("plan", "[[A|plan]]") == ["10,0:[[A|", "14,0:]]"])
        #expect(edits("[[A|plan]]", "plan") == ["10,4:", "18,2:"])
        #expect(edits("same", "same").isEmpty)
        #expect(edits("a\u{1F600}b", "a\u{1F601}b") == ["11,2:\u{1F601}"])
    }

    /// An embed is not a link the editor edits.
    @Test func embedsAreNotEdited() {
        let harness = editor("See ![[chart.png]] now")
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 8, length: 0))
        let item = NSMenuItem(title: "", action: #selector(HaloTextView.editLink(_:)), keyEquivalent: "")
        #expect(!view.validateUserInterfaceItem(item))
        view.editLink(nil)
        #expect(view.componentChoosers.linkController == nil)
    }

    @Test func insertLinkFromTheMenuAtTheCaret() throws {
        let harness = editor("Call ")
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 5, length: 0))
        view.insertComponent(.noteLink)
        let controller = try #require(view.componentChoosers.linkController)
        #expect(controller.model.notesOnly)
        #expect(controller.model.firstField == .text)
        controller.model.target = "Roadmap"
        controller.done()
        #expect(view.string == "Call [[Roadmap]]")
        #expect(view.undoManager?.undoActionName == "Insert Note Link")
    }
}

/// Counts every request any URL loading system in the process would start.
final class LoadSpy: URLProtocol {
    static let count = Atomic<Int>(0)

    override class func canInit(with request: URLRequest) -> Bool {
        count.add(1, ordering: .relaxed)
        return false
    }
}
