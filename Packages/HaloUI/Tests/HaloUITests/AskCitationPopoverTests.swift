import AppKit
import SwiftUI
import Testing

@testable import HaloUI

@Suite @MainActor struct AskCitationPopoverTests {
    let source = AskSourceInput(
        id: 1, sourceID: "pricing", title: "Pricing review", symbol: "waveform", time: "Fri 12:04 PM")

    @Test func labelsAndExactWords() {
        let words = AskCitationWords(before: "She said ", cited: "résumé 👩🏽‍💻", after: " by Friday.")
        let input = AskCitationInput.available(source: source, words: words, recordingDuration: "1:42")
        let view = AskCitationPopover(input: input, play: {}, openInHalo: {}, dismiss: {})
        #expect(input.label == "Source 1, Pricing review, Fri 12:04 PM")
        #expect(input.duration == "1:42")
        #expect(input.words == words)
        let passage = view.highlight(words)
        #expect(String(passage.characters) == words.before + words.cited + words.after)
        let highlighted = passage.runs.filter { $0.backgroundColor != nil }.map { String(passage[$0.range].characters) }
        #expect(highlighted == [words.cited])
    }

    @Test func inlineAnchorHasItsOwnKeyboardTarget() async throws {
        let reply = AskReplyInput(
            versionID: "v1", completed: [.paragraph([.text("Friday"), .anchor(1), .text(" and "), .anchor(99)])],
            open: nil, sources: [source], result: .searchOnly, workLine: "Worked for 1.0 s",
            evidence: [], time: "3:06 PM", timeTooltip: "", spokenText: "Friday", spokenValue: "",
            last: true, readAloudAvailable: false)
        var opened: [Int] = []
        let view = NSHostingView(
            rootView: AskReplyView(
                reply: reply, appearance: .init(), recover: { _ in }, perform: { _ in }, selectVersion: { _ in },
                citation: { n, _ in opened.append(n) }))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 240),
            styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        func targets(_ root: NSView) -> [AskSourceButton] {
            if let target = root as? AskSourceButton { return [target] }
            return root.subviews.flatMap { targets($0) }
        }
        let buttons = targets(view)
        let glyph = buttons.first(where: \.previewsOnHover)
        let inline = try #require(glyph)
        #expect(buttons.count == 2)
        #expect(inline.bounds.width > 0)
        #expect(inline.bounds.width < 24)
        #expect(inline.accessibilityLabel() == source.label)
        inline.scheduleHover()
        inline.performClick(nil)
        try await Task.sleep(for: .milliseconds(360))
        #expect(opened == [source.id])
        inline.restoreAfterPreview()
        #expect(window.firstResponder === inline)
        #expect(opened == [source.id])
    }

    // Exercises all presenter paths without ordering a popover on screen.
    private final class OffscreenPopover: NSPopover {
        var showing = false
        override var isShown: Bool { showing }
        override func show(relativeTo: NSRect, of: NSView, preferredEdge: NSRectEdge) { showing = true }
        override func close() {
            showing = false
            delegate?.popoverDidClose?(.init(name: NSPopover.didCloseNotification, object: self))
        }
    }

    @Test func switchingVersionsOrRemovingAnchorClosesItsPresentation() throws {
        let popup = OffscreenPopover()
        let presenter = AskCitationPresenter(popover: popup)
        var effects: [String] = []
        func row(version: String, source: AskSourceInput, includeAnchor: Bool, insertBefore: Bool = false)
            -> AskReplyView
        {
            let other = AskSourceInput(id: 2, sourceID: "other", title: "Other", symbol: "doc", time: "Friday")
            let prefix: [AskRunInput] = insertBefore ? [.anchor(2), .text(" next ")] : []
            let input = AskReplyInput(
                versionID: version,
                completed: [.paragraph(includeAnchor ? prefix + [.anchor(1)] : [.text("No citation")])],
                open: nil, sources: insertBefore ? [other, source] : [source], result: .searchOnly,
                workLine: "Worked for 1 s",
                evidence: [], time: "", timeTooltip: "", spokenText: "", spokenValue: "",
                last: false, readAloudAvailable: false)
            return AskReplyView(
                reply: input, appearance: .init(), recover: { _ in }, perform: { _ in },
                selectVersion: { _ in },
                citation: { _, button in
                    presenter.show(
                        .available(source: source, words: .init(cited: source.excerpt), recordingDuration: "0:02"),
                        at: button, play: { effects.append(source.sourceID) },
                        openInHalo: { effects.append(source.sourceID) })
                })
        }
        let host = NSHostingView(rootView: row(version: "v1", source: source, includeAnchor: true))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 220),
            styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        func anchor() throws -> AskSourceButton {
            host.layoutSubtreeIfNeeded()
            let button = askDescendants(host, AskSourceButton.self).first(where: \.previewsOnHover)
            return try #require(button)
        }
        let a = try anchor()
        a.performClick(nil)
        #expect(popup.isShown)
        let previous = try #require(popup.contentViewController as? NSHostingController<AskCitationPopover>)
        let replacement = AskSourceInput(
            id: 1, sourceID: "note-B", title: "Another note", symbol: "note", time: "Friday")
        host.rootView = row(version: "v2", source: replacement, includeAnchor: true)
        let b = try anchor()
        #expect(!popup.isShown)
        #expect(b !== a)
        #expect(window.firstResponder !== a)
        previous.rootView.play()
        previous.rootView.openInHalo()
        #expect(effects.isEmpty)
        b.performClick(nil)
        #expect(popup.isShown)
        let current = try #require(popup.contentViewController as? NSHostingController<AskCitationPopover>)
        current.rootView.play()
        #expect(effects == ["note-B"])
        host.rootView = row(version: "v2", source: replacement, includeAnchor: true, insertBefore: true)
        host.layoutSubtreeIfNeeded()
        let moved = askDescendants(host, AskSourceButton.self).first {
            $0.previewsOnHover && $0.accessibilityLabel() == replacement.label
        }
        #expect(moved === b)
        #expect(popup.isShown)
        var edited = replacement
        edited.excerpt = "A revised excerpt"
        host.rootView = row(version: "v2", source: edited, includeAnchor: true)
        let editedAnchor = try anchor()
        #expect(!popup.isShown)
        current.rootView.play()
        #expect(effects == ["note-B"])
        editedAnchor.performClick(nil)
        #expect(popup.isShown)
        host.rootView = row(version: "v2", source: replacement, includeAnchor: false)
        host.layoutSubtreeIfNeeded()
        #expect(!popup.isShown)
        #expect(window.firstResponder !== editedAnchor)
    }
    @Test func purgedAndSilentSources() {
        let available = AskCitationInput.available(
            source: source, words: .init(cited: "Exact words"), recordingDuration: nil)
        #expect(available.duration == nil)
        #expect(available.words?.cited == "Exact words")
        let deleted = AskCitationInput.deleted(number: source.id)
        #expect(deleted.label == "Source 1")
        #expect(deleted.words == nil)
        #expect(deleted.duration == nil)
    }
}
