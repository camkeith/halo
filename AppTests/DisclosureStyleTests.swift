import AppKit
import HaloUI
import SwiftUI
import Testing

@testable import Halo

/// Halo draws these disclosure arrows itself, in the label's ink; VoiceOver still gets a disclosure that opens.
@Suite(.serialized) @MainActor struct DisclosureStyleTests {
    @Test func askEvidenceOpensForVoiceOver() async throws {
        let input = AskReplyInput(
            versionID: "v1", completed: [], open: nil, sources: [], result: .stopped, workLine: "Looked in your notes",
            evidence: ["First passage"], time: "2:03 PM", timeTooltip: "", spokenText: "Halo", spokenValue: "",
            last: true, readAloudAvailable: false)
        try await expectDisclosure(
            input.workLine,
            in: AskReplyView(
                reply: input, appearance: .init(reduceMotion: true), recover: { _ in }, perform: { _ in },
                selectVersion: { _ in }, citation: { _, _ in }))
    }

    /// A section title like the panel's others, so VoiceOver reads it as a heading, with the same state and press.
    @Test func noteMentionsOpenForVoiceOver() async throws {
        let hit = MentionHit(id: "m", noteID: "d", noteTitle: "D", line: LinkLine(text: "Q1 plan said yes", marked: []))
        try await expectDisclosure(
            "\(NoteInspectorCopy.unlinkedMentions) (1)",
            role: .init(rawValue: "AXHeading"),
            in: LinksPanel(state: LinksPanelState(mentions: [hit]), actions: NoteInspectorActions()))
    }

    @Test func dictationChangesOpenForVoiceOver() async throws {
        let detail = try #require(DictationsFixtures.state(.replacements).detail)
        try await expectDisclosure(
            try #require(detail.changesTitle), in: DictationDetailView(state: detail, actions: DictationsActions()))
    }

    private func expectDisclosure(
        _ label: String, role: NSAccessibility.Role = .disclosureTriangle, in view: some View,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let content = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 600), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = content
        // SwiftUI publishes its elements only while an assistive client is on.
        let app = NSApplication.shared
        app.setValue(true, forKey: "accessibilityEnabled")
        app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: true))
        defer {
            app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: false))
            app.setValue(false, forKey: "accessibilityEnabled")
            window.close()
        }
        func attribute(_ name: String, of element: NSObject) -> Any? {
            let selector = NSSelectorFromString(name)
            return element.responds(to: selector) ? element.perform(selector)?.takeUnretainedValue() : nil
        }
        func disclosure(in element: NSObject) -> NSObject? {
            if attribute("accessibilityRole", of: element) as? String == role.rawValue { return element }
            let children = attribute("accessibilityChildren", of: element) as? [Any] ?? []
            return children.lazy.compactMap { ($0 as? NSObject).flatMap(disclosure) }.first
        }
        func isOpen() -> Bool? {
            content.layoutSubtreeIfNeeded()
            return disclosure(in: content).flatMap { attribute("accessibilityValue", of: $0) as? NSNumber }?.boolValue
        }

        #expect(await eventually { isOpen() == false }, sourceLocation: sourceLocation)
        let line = try #require(disclosure(in: content), sourceLocation: sourceLocation)
        #expect(attribute("accessibilityLabel", of: line) as? String == label, sourceLocation: sourceLocation)
        _ = line.perform(NSSelectorFromString("accessibilityPerformPress"))
        #expect(await eventually { isOpen() == true }, sourceLocation: sourceLocation)
    }
}
