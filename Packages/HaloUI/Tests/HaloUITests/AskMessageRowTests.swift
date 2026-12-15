import SwiftUI
import Testing

@testable import HaloUI

@Suite @MainActor struct AskMessageRowTests {
    private func reply(version: String = "v1") -> AskReplyInput {
        AskReplyInput(
            versionID: version, completed: [.paragraph([.text("Friday.")])], open: nil, sources: [],
            result: .generated(model: "Qwen", mode: "Quick"), workLine: "Worked for 1.9 s",
            evidence: [], time: "3:06 PM", timeTooltip: "Finished Monday at 3:06 PM. Took 1.9 s.",
            spokenText: "Friday.", spokenValue: "Finished Monday, took 1.9 seconds, written on this Mac by Qwen",
            last: false, readAloudAvailable: true)
    }

    @Test func actionsAndProvenanceFollowTheSelectedReply() {
        var input = reply()
        #expect(input.actions.map(\.rawValue) == ["Copy", "Retry", "Read Aloud", "Show Work", "More"])
        #expect(
            input.moreItems.map(\.rawValue) == [
                "Show Work", "Copy as Markdown", "Move Chat to Trash",
            ])
        input.branchAvailable = true
        #expect(
            input.moreItems.map(\.rawValue) == [
                "Show Work", "Copy as Markdown", "Branch into New Chat", "Move Chat to Trash",
            ])
        #expect(input.visibleHallmark == nil)
        input.last = true
        #expect(input.visibleHallmark == "on this Mac · Qwen")
        input.readAloudAvailable = false
        #expect(!input.actions.contains(.readAloud))
        input.copyAvailable = false
        #expect(!input.actions.contains(.copy))
        #expect(!input.moreItems.contains(.markdown))
        input.result = .stopped
        #expect(input.visibleHallmark == nil)
        #expect(input.timeLabel == "Stopped 3:06 PM")
    }

    @Test func versionHasItsOwnEditorValues() {
        let first = AskMessageInput(
            text: "Summarize", cards: [AskComposerLayoutTests.pdf, AskComposerLayoutTests.image],
            lookIn: AskComposerLayoutTests.state(lookInLabel: "Dictations").lookIn,
            time: "2:02 PM", sentTooltip: "Sent Monday at 2:02 PM", count: 2)
        var draft = first
        draft.cards.removeFirst()
        draft.lookIn = AskComposerLayoutTests.state().lookIn
        #expect(first.cards.map(\.id) == ["pdf", "img"])
        #expect(first.lookIn.label == "Dictations")
        #expect(draft.cards.map(\.id) == ["img"])
        func edge(contrast: Bool) -> CGFloat {
            AskMessageRow(
                message: first, canSend: true, appearance: .init(increaseContrast: contrast),
                cards: .init(), toggleLookIn: { _ in nil }, perform: { _ in }
            ).edgeWidth
        }
        #expect(edge(contrast: true) == 1)
        #expect(edge(contrast: false) == 0)
        #expect(first.spokenLabel == "You, Summarize")
        #expect(AskBubbleLayout.width(360) == 306)
        #expect(AskBubbleLayout.width(900) == 560)
    }

    @Test func mountedActionsKeepKeyboardAndVoiceOverFocusAndFrames() throws {
        var called: [AskReplyAction] = []
        var recoveryActions: [AskReplyRecovery] = []
        func row(_ input: AskReplyInput) -> AskReplyView {
            AskReplyView(
                reply: input, appearance: .init(reduceMotion: true), recover: { recoveryActions.append($0) },
                copy: {
                    called.append(.copy)
                    return true
                },
                perform: { called.append($0) }, selectVersion: { _ in }, citation: { _, _ in })
        }
        var input = reply()
        input.sources = [.init(id: 1, sourceID: "source-1", title: "Pricing", symbol: "doc", time: "Friday")]
        let host = NSHostingView(rootView: row(input))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 200),
            styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let group = try #require(askDescendants(host, AskRowActionGroup.self).first)
        let buttons = askDescendants(group, AskRowActionGroup.ActionButton.self)
        let names = buttons.compactMap { $0.accessibilityLabel() }
        #expect(names == ["Copy", "Retry", "Read Aloud", "More"])
        let frames = buttons.map(\.frame)
        #expect(frames.allSatisfy { $0.size == CGSize(width: 32, height: 32) })
        #expect(group.iconsVisible == false)
        let retry = try #require(buttons.dropFirst().first)
        #expect(window.makeFirstResponder(retry))
        #expect(group.iconsVisible)
        #expect(buttons.map(\.frame) == frames)
        retry.performClick(nil)
        #expect(called == [.retry])
        #expect(window.makeFirstResponder(nil))
        retry.setAccessibilityFocused(true)
        #expect(group.iconsVisible)
        retry.setAccessibilityFocused(false)
        let outside = NSButton()
        host.addSubview(outside)
        #expect(window.makeFirstResponder(outside))
        host.layoutSubtreeIfNeeded()
        #expect(!group.iconsVisible)
        let card = try #require(askDescendants(host, AskSourceButton.self).first)
        #expect(window.makeFirstResponder(card))
        host.layoutSubtreeIfNeeded()
        #expect(group.iconsVisible)
        #expect(window.makeFirstResponder(outside))
        host.layoutSubtreeIfNeeded()
        card.setAccessibilityFocused(true)
        host.layoutSubtreeIfNeeded()
        #expect(group.iconsVisible)
        card.setAccessibilityFocused(false)
        #expect(window.makeFirstResponder(outside))
        host.layoutSubtreeIfNeeded()
        let labels = ["Copy", "Retry", "Read Aloud", "Show Work", "More"]
        #expect(group.menu?.items.map(\.title) == labels)
        let customs = try #require(group.accessibilityCustomActions())
        #expect(customs.map(\.name) == labels)
        #expect(customs[0].handler?() == true)
        group.menu?.performActionForItem(at: 2)
        #expect(called == [.retry, .copy, .readAloud])
        input.readAloudAvailable = false
        host.rootView = row(input)
        host.layoutSubtreeIfNeeded()
        #expect(group.menu?.items.contains { $0.title == "Read Aloud" } == false)
        #expect(group.accessibilityCustomActions()?.contains { $0.name == "Read Aloud" } == false)
        #expect(!askDescendants(group, NSButton.self).contains { $0.accessibilityLabel() == "Read Aloud" })
        for recovery in [AskReplyRecovery.openModels, .useSmaller(model: "Compact")] {
            input.result = .failed("The model is unavailable.", recovery: recovery)
            host.rootView = row(input)
            host.layoutSubtreeIfNeeded()
            let entries = try #require(group.accessibilityCustomActions())
            let last = try #require(entries.last)
            #expect(last.name == recovery.title)
            #expect(last.handler?() == true)
        }
        #expect(recoveryActions == [.openModels, .useSmaller(model: "Compact")])

    }
    @Test func switchingVersionClearsWorkDisclosureAndCopyConfirmation() throws {
        func row(_ version: String) -> AskReplyView {
            var input = reply(version: version)
            input.evidence = ["First passage", "Second passage", "Third passage"]
            return AskReplyView(
                reply: input, appearance: .init(reduceMotion: true), recover: { _ in },
                copy: { true }, perform: { _ in }, selectVersion: { _ in }, citation: { _, _ in })
        }
        let host = NSHostingView(rootView: row("v1"))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 300),
            styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        func group() throws -> AskRowActionGroup {
            host.layoutSubtreeIfNeeded()
            return try #require(askDescendants(host, AskRowActionGroup.self).first)
        }
        func copyImage() throws -> Data {
            let buttons = askDescendants(try group(), AskRowActionGroup.ActionButton.self)
            return try #require(buttons.first?.glyph.image?.tiffRepresentation)
        }
        let collapsed = host.fittingSize.height
        let originalImage = try copyImage()
        let actions = try #require(try group().accessibilityCustomActions())
        let showWork = actions.first { $0.name == "Show Work" }
        let copy = actions.first { $0.name == "Copy" }
        #expect(showWork?.handler?() == true)
        #expect(copy?.handler?() == true)
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.height > collapsed)
        #expect(try copyImage() != originalImage)
        host.rootView = row("v2")
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.height == collapsed)
        #expect(try copyImage() == originalImage)
    }

    @Test func olderReplyRetainsActionSpace() {
        let input = reply()
        func size(last: Bool) -> CGSize {
            var value = input
            value.last = last
            value.result = .stopped
            let view = AskReplyView(
                reply: value, appearance: .init(), recover: { _ in }, perform: { _ in },
                selectVersion: { _ in }, citation: { _, _ in })
            return NSHostingView(rootView: view.fixedSize()).fittingSize
        }
        let hidden = size(last: false)
        // Four 32-point action buttons reserve their space even when the icons are hidden.
        #expect(hidden.width >= 4 * 32)
        #expect(hidden == size(last: true))
    }
}

@MainActor func askDescendants<T: NSView>(_ view: NSView, _ type: T.Type) -> [T] {
    if let result = view as? T { return [result] }
    return view.subviews.flatMap { askDescendants($0, type) }
}
