import AppKit
import HaloNotes
import Testing

@testable import HaloUI

/// Following links in source mode (design D5): ⌘-click and ⌘⏎ follow; a plain click only
/// places the caret.
@Suite(.serialized) @MainActor struct LinkFollowTests {
    private func editor(_ text: String) -> (EditorHarness, () -> [Link]) {
        let harness = EditorHarness(text: text)
        var followed: [Link] = []
        harness.textView.followLink = { followed.append($0) }
        harness.textView.layoutSubtreeIfNeeded()
        return (harness, { followed })
    }

    private func mouseDown(on offset: Int, in harness: EditorHarness, flags: NSEvent.ModifierFlags) throws -> NSEvent {
        let view = harness.textView
        let screen = view.firstRect(forCharacterRange: NSRange(location: offset, length: 1), actualRange: nil)
        let point = harness.window.convertPoint(fromScreen: NSPoint(x: screen.midX, y: screen.midY))
        return try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: point, modifierFlags: flags, timestamp: 0,
                windowNumber: harness.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    @Test func commandClickFollowsAHeadingLink() throws {
        let (harness, followed) = editor("See [[Q1 plan#Budget]] today")
        let event = try mouseDown(on: 9, in: harness, flags: .command)
        harness.textView.mouseDown(with: event)
        let link = try #require(followed().first)
        #expect(followed().count == 1)
        #expect(link.target == "Q1 plan")
        #expect(link.anchor == .heading("Budget"))
        #expect(link.kind == .link)
    }

    @Test func commandReturnFollowsABlockLink() throws {
        let (harness, followed) = editor("See [[Q1 plan#^ab12cd]] today")
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 10, length: 0))
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                windowNumber: harness.window.windowNumber, context: nil, characters: "\r",
                charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        #expect(view.performKeyEquivalent(with: event))
        #expect(followed().first?.target == "Q1 plan")
        #expect(followed().first?.anchor == .block("ab12cd"))
        // Outside a link ⌘⏎ is not the text view's.
        view.setSelectedRange(NSRange(location: 1, length: 0))
        #expect(!view.performKeyEquivalent(with: event))
        #expect(followed().count == 1)
    }

    @Test func plainClickDoesNotFollow() throws {
        let (harness, followed) = editor("See [[Q1 plan#Budget]] today")
        let event = try mouseDown(on: 9, in: harness, flags: [])
        #expect(harness.textView.linkToFollow(for: event) == nil)
        #expect(followed().isEmpty)
        let command = try mouseDown(on: 9, in: harness, flags: .command)
        #expect(harness.textView.linkToFollow(for: command)?.target == "Q1 plan")
    }

    @Test func markdownLinksAndEmbeds() throws {
        let (harness, _) = editor("Read [the site](https://example.com/a) and ![[photo.png]]")
        let view = harness.textView
        let link = try #require(view.link(at: 8))
        #expect(link.target == "https://example.com/a")
        #expect(link.scheme == "https")
        #expect(link.range == NSRange(location: 5, length: 33))
        #expect(view.link(at: 46)?.kind == .embed)
        #expect(view.link(at: 2) == nil)
    }

    @Test func noFollowingInTheReadingView() throws {
        let (harness, _) = editor("See [[Q1 plan]]")
        harness.textView.readingRenderer = ReadingRenderer(
            readingStyle: ReadingStyle(defaults: UserDefaults(suiteName: "LinkFollowTests") ?? .standard),
            actions: .inert)
        let command = try mouseDown(on: 8, in: harness, flags: .command)
        #expect(harness.textView.linkToFollow(for: command) == nil)
    }

    /// ⌘↩ and ⌘-click on `[[Roadmap\|the plan]]` in a Source table row follow "Roadmap" (task 1.14).
    @Test func escapedPipeLinkInATableRow() throws {
        let text = "| Name | Link |\n| --- | --- |\n| Plan | [[Roadmap\\|the plan]] |"
        let (harness, followed) = editor(text)
        let view = harness.textView
        let inside = (text as NSString).range(of: "the plan").location
        #expect(view.link(at: inside)?.target == "Roadmap")
        #expect(view.link(at: inside)?.display == "the plan")
        let event = try mouseDown(on: inside, in: harness, flags: .command)
        view.mouseDown(with: event)
        #expect(followed().map(\.target) == ["Roadmap"])
        #expect(view.link(at: (text as NSString).range(of: "Roadmap").location)?.target == "Roadmap")
        let outside = EditorHarness(text: "See [[Roadmap\\|the plan]].").textView
        #expect(outside.link(at: 7)?.target == "Roadmap\\")
    }
}
