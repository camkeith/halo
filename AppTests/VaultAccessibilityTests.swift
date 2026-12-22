import AppKit
import Foundation
import HaloData
import SwiftUI
import Testing

@testable import Halo

/// Task 5.3's tree half: roles, names, progress text, reading order and Cancel read from the accessibility tree of
/// the real Sources view, never inferred from a PNG. The spoken VoiceOver pass stays an awake-Mac check.
@Suite(.serialized) @MainActor struct VaultAccessibilityTests {
    struct Element {
        let role: String
        let label: String
        let value: String
        let frame: NSRect
        let object: any NSAccessibilityProtocol
    }

    /// Every named element Sources exposes while a review waits for the owner, with the frames that give the
    /// reading order.
    @Test func reviewExposesNamedControlsInReadingOrder() async throws {
        let rig = try await Rig(phase: .review)
        defer { rig.close() }
        let tree = rig.tree()

        let primary = try #require(rig.button("Import Markdown Notes…", in: tree))
        let help = try #require(rig.button("Bring in Apple Notes…", in: tree))
        #expect(primary.role == NSAccessibility.Role.button.rawValue)
        #expect(help.role == NSAccessibility.Role.button.rawValue)
        // Reading order: the two actions share a row, the primary action first.
        #expect(primary.frame.minX < help.frame.minX)
        #expect(abs(primary.frame.midY - help.frame.midY) < 2)

        let heading = try #require(rig.named("Review import", in: tree))
        #expect(!primary.frame.isEmpty && !help.frame.isEmpty && !heading.frame.isEmpty)
        #expect(heading.frame.maxY <= primary.frame.minY)
        let trust = try #require(rig.named("This is my own writing", in: tree))
        #expect(trust.role == NSAccessibility.Role.checkBox.rawValue)
        // Trust starts off: O4 keeps imported text third-party until the owner says otherwise.
        #expect(trust.value != "1")
        let confirm = try #require(rig.button("Import", in: tree))
        let cancel = try #require(rig.button("Cancel", in: tree))
        // The decision sits below what it describes, with Cancel before Import.
        #expect(cancel.frame.minY <= trust.frame.minY)
        #expect(cancel.frame.minX < confirm.frame.minX)
        #expect(tree.allSatisfy { !$0.label.contains("halo-vault-surface") })
    }

    /// The owner hears what the job is doing: the running phases expose their status as the progress element's
    /// name, which is also what the view announces.
    @Test func runningPhasesExposeTheirProgressText() async throws {
        for (phase, expected) in [
            (VaultImportCoordinator.Phase.scanning, "Reviewing the selected folder"),
            (.importing, "Importing."),
            (.interrupted, "Import stopped."),
        ] {
            let rig = try await Rig(phase: phase)
            defer { rig.close() }
            let tree = rig.tree()
            #expect(tree.contains { $0.label.contains(expected) || $0.value.contains(expected) })
        }
    }

    /// Cancel is reachable and works from the accessibility tree alone, which is the same action Escape performs.
    @Test func cancelIsReachableFromTheTreeAndStopsTheJob() async throws {
        let rig = try await Rig(phase: .review)
        defer { rig.close() }
        let cancel = try #require(rig.button("Cancel", in: rig.tree()))
        #expect(cancel.object.isAccessibilityEnabled())
        #expect(cancel.object.accessibilityPerformPress())
        try await waitUntil { rig.coordinator.phase == .idle }
        #expect(rig.coordinator.preview == nil)
        #expect(rig.named("Review import", in: rig.tree()) == nil)
    }

    /// A hosted Sources view over a snapshot coordinator, in an offscreen window so the tree is live.
    @MainActor final class Rig {
        let coordinator: VaultImportCoordinator
        let window: NSWindow
        private let store: LocalStore
        private let base: URL

        init(phase: VaultImportCoordinator.Phase) async throws {
            let fixture = try VaultSurfaceTests.scratch()
            base = fixture.base
            store = LocalStore(root: fixture.library, keys: MemoryKeyStore())
            coordinator = VaultImportCoordinator.snapshot(phase, store: store)
            window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
                styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(
                rootView: VaultSourcesView(
                    coordinator: coordinator, pick: {}, appleNotesHelp: {}, verifyRecovery: { false },
                    forget: { _ in }))
            window.orderFrontRegardless()
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            window.contentView?.layoutSubtreeIfNeeded()
        }

        func close() {
            window.orderOut(nil)
            window.contentView = nil
            try? FileManager.default.removeItem(at: base)
        }

        func tree() -> [Element] {
            window.contentView?.layoutSubtreeIfNeeded()
            var found: [Element] = []
            var visited = Set<ObjectIdentifier>()
            var pending: [Any] = [window.contentView as Any]
            while let next = pending.popLast() {
                guard let element = next as? any NSAccessibilityProtocol,
                    visited.insert(ObjectIdentifier(element)).inserted
                else { continue }
                found.append(
                    Element(
                        role: element.accessibilityRole()?.rawValue ?? "",
                        label: element.accessibilityLabel() ?? "",
                        value: element.accessibilityValue().map { "\($0)" } ?? "",
                        frame: element.accessibilityFrame(), object: element))
                pending.append(contentsOf: element.accessibilityChildren() ?? [])
                if let view = element as? NSView { pending.append(contentsOf: view.subviews) }
            }
            return found
        }

        func button(_ label: String, in tree: [Element]) -> Element? {
            tree.first { $0.role == NSAccessibility.Role.button.rawValue && $0.label == label }
        }

        /// A label or a value: SwiftUI puts a `Text` string in one or the other depending on the role.
        func named(_ text: String, in tree: [Element]) -> Element? {
            tree.first { $0.label == text || $0.value == text }
        }
    }
}
