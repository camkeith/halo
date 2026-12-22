import AppKit
import Foundation
import HaloData
import SwiftUI
import Testing

@testable import Halo

/// Task 5.3's tree half: roles, names, progress text, reading order and Cancel read from the accessibility tree of
/// the real Sources view, never inferred from a PNG. The spoken VoiceOver pass stays an awake-Mac check.
@Suite(.serialized) @MainActor struct VaultAccessibilityTests {
    /// The reading order VoiceOver follows, the frames that match it, and Trust starting off: O4 keeps imported text
    /// third-party until the owner says otherwise.
    @Test func reviewExposesNamedControlsInReadingOrder() async throws {
        let rig = try Rig(phase: .review)
        defer { rig.close() }
        try await waitUntil { rig.button("Import") != nil }

        let primary = try #require(rig.button("Import Markdown Notes…"))
        let help = try #require(rig.button("Bring in Apple Notes…"))
        let heading = try #require(rig.named("Review import"))
        let trust = try #require(rig.named("This is my own writing"))
        let cancel = try #require(rig.button("Cancel"))
        let confirm = try #require(rig.button("Import"))
        #expect(heading.role == "AXHeading")
        #expect(trust.role == NSAccessibility.Role.checkBox.rawValue)
        #expect(trust.value == "0")

        let order = [primary, help, heading, trust, cancel, confirm].map(\.position)
        #expect(order == order.sorted())
        // The two actions share a row, and the decision sits below what it describes, with Cancel before Import.
        #expect(primary.frame.maxX <= help.frame.minX)
        #expect(heading.frame.maxY <= primary.frame.minY)
        #expect(trust.frame.maxY <= heading.frame.minY)
        #expect(cancel.frame.maxY <= trust.frame.minY)
        #expect(cancel.frame.maxX <= confirm.frame.minX)
    }

    /// Every phase says where the job is in words, and a job that can stop offers Cancel by name.
    @Test(arguments: [
        (VaultImportCoordinator.Phase.scanning, "Reviewing the selected folder", "Cancel"),
        (.importing, "Importing.", "Cancel"),
        (.interrupted, "Import stopped.", "Retry"),
        (.completed, "Import complete.", "Done"),
    ])
    func eachPhaseExposesItsProgressAndNextAction(
        phase: VaultImportCoordinator.Phase, progress: String, action: String
    ) async throws {
        let rig = try Rig(phase: phase)
        defer { rig.close() }
        try await waitUntil { rig.button(action) != nil }
        #expect(rig.elements().contains { $0.label.contains(progress) || $0.value.contains(progress) })
    }

    /// Cancel works from the tree alone, and the review leaves it.
    @Test func cancelFromTheTreeClosesTheReview() async throws {
        let rig = try Rig(phase: .review)
        defer { rig.close() }
        try await waitUntil { rig.button("Cancel") != nil }
        try #require(rig.button("Cancel")).press()
        try await waitUntil { rig.coordinator.phase == .idle }
        #expect(rig.coordinator.preview == nil)
        try await waitUntil { rig.named("Review import") == nil && rig.button("Import") == nil }
        #expect(rig.button("Import Markdown Notes…") != nil)
    }

    /// Escape is Cancel, sent to the window as a key press rather than to the button.
    @Test(arguments: [VaultImportCoordinator.Phase.scanning, .review, .importing])
    func escapeCancels(phase: VaultImportCoordinator.Phase) async throws {
        let rig = try Rig(phase: phase)
        defer { rig.close() }
        try await waitUntil { rig.button("Cancel") != nil }
        let escape = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: rig.window.windowNumber, context: nil, characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        #expect(rig.window.performKeyEquivalent(with: escape))
        try await waitUntil { rig.coordinator.phase == .idle }
    }

    /// One named node of the tree, with its place in reading order.
    struct Element {
        let role: String
        let label: String
        let value: String
        let frame: NSRect
        let position: Int
        let object: NSObject

        @MainActor func press() { _ = object.perform(NSSelectorFromString("accessibilityPerformPress")) }
    }

    /// The Sources view over a fixed coordinator in its own window, with the state an assistive client puts the app in:
    /// SwiftUI publishes its nodes only then.
    @MainActor final class Rig {
        let coordinator: VaultImportCoordinator
        let window: NSWindow
        private let base: URL

        init(phase: VaultImportCoordinator.Phase) throws {
            let fixture = try VaultSurfaceTests.scratch()
            base = fixture.base
            let store = LocalStore(root: fixture.library, keys: MemoryKeyStore())
            coordinator = VaultImportCoordinator.snapshot(phase, store: store)
            window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
                styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            Self.setAssistiveClient(true)
            window.contentView = NSHostingView(
                rootView: VaultSourcesView(
                    coordinator: coordinator, pick: {}, appleNotesHelp: {}, verifyRecovery: { false },
                    forget: { _ in }))
            window.orderFrontRegardless()
        }

        func close() {
            window.close()
            window.contentView = nil
            Self.setAssistiveClient(false)
            try? FileManager.default.removeItem(at: base)
        }

        private static func setAssistiveClient(_ on: Bool) {
            let app = NSApplication.shared
            if on { app.setValue(true, forKey: "accessibilityEnabled") }
            app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: on))
            if !on { app.setValue(false, forKey: "accessibilityEnabled") }
        }

        /// The named nodes, depth first in the order the tree lists them. SwiftUI's nodes answer the selectors
        /// without conforming to `NSAccessibilityProtocol`.
        func elements() -> [Element] {
            guard let content = window.contentView else { return [] }
            content.layoutSubtreeIfNeeded()
            var found: [Element] = []
            var visited = Set<ObjectIdentifier>()
            func attribute(_ name: String, of element: NSObject) -> Any? {
                let selector = NSSelectorFromString(name)
                return element.responds(to: selector) ? element.perform(selector)?.takeUnretainedValue() : nil
            }
            func visit(_ element: NSObject) {
                guard visited.insert(ObjectIdentifier(element)).inserted else { return }
                let label =
                    attribute("accessibilityLabel", of: element) as? String
                    ?? attribute("accessibilityTitle", of: element) as? String ?? ""
                let value = attribute("accessibilityValue", of: element).map { "\($0)" } ?? ""
                if !label.isEmpty || !value.isEmpty {
                    found.append(
                        Element(
                            role: attribute("accessibilityRole", of: element) as? String ?? "", label: label,
                            value: value, frame: (element.value(forKey: "accessibilityFrame") as? NSRect) ?? .zero,
                            position: found.count, object: element))
                }
                for case let child as NSObject in attribute("accessibilityChildren", of: element) as? [Any] ?? [] {
                    visit(child)
                }
            }
            visit(content)
            return found
        }

        func button(_ label: String) -> Element? {
            elements().first { $0.role == NSAccessibility.Role.button.rawValue && $0.label == label }
        }

        /// A label or a value: SwiftUI puts a `Text` string in one or the other, depending on the role.
        func named(_ text: String) -> Element? {
            elements().first { $0.label == text || $0.value == text }
        }
    }
}
