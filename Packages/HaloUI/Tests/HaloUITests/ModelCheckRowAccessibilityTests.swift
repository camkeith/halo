import AppKit
import SwiftUI
import Testing

@testable import HaloUI

/// QA MODELS-9: a checklist row is one VoiceOver checkbox that names the model, its role and its size, with its
/// checked state as the value. Hosted for real, the way `PlateAccessibilityTests` walks the tree; the walk sets
/// AppKit's private process-wide accessibility flags and restores them before returning.
@Suite(.serialized) @MainActor struct ModelCheckRowAccessibilityTests {
    private struct Element {
        var role: String?
        var label: String?
        var value: Any?
    }

    private func elements(checked: Bool) -> [Element] {
        let row = ModelCheckRow(
            name: "Word boosting (Parakeet CTC 110M)", detail: "Dictionary words · 102.8 MB", checked: checked
        ) {}
        let hosting = NSHostingView(rootView: row)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 120), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer { window.close() }
        let app = NSApplication.shared
        app.setValue(true, forKey: "accessibilityEnabled")
        app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: true))
        defer {
            app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: false))
            app.setValue(false, forKey: "accessibilityEnabled")
        }
        hosting.frame = NSRect(x: 0, y: 0, width: 360, height: 120)
        hosting.layoutSubtreeIfNeeded()
        var found: [Element] = []
        walk(hosting, depth: 0) { element in
            found.append(
                Element(
                    role: Self.attribute(element, "accessibilityRole") as? String,
                    label: Self.attribute(element, "accessibilityLabel") as? String,
                    value: Self.attribute(element, "accessibilityValue")))
        }
        return found
    }

    private func walk(_ element: NSObject, depth: Int, visit: (NSObject) -> Void) {
        visit(element)
        guard depth < 40 else { return }
        for case let child as NSObject in Self.attribute(element, "accessibilityChildren") as? [Any] ?? [] {
            walk(child, depth: depth + 1, visit: visit)
        }
    }

    private static func attribute(_ element: NSObject, _ name: String) -> Any? {
        let selector = NSSelectorFromString(name)
        guard element.responds(to: selector) else { return nil }
        return element.perform(selector)?.takeUnretainedValue()
    }

    @Test(arguments: [true, false])
    func theRowIsOneCheckboxWithItsDetail(checked: Bool) throws {
        let all = elements(checked: checked)
        let boxes = all.filter { $0.role == NSAccessibility.Role.checkBox.rawValue }
        try #require(boxes.count == 1, "\(all.map { ($0.role ?? "-", $0.label ?? "-") })")
        #expect(boxes[0].label == "Word boosting (Parakeet CTC 110M), Dictionary words, 102.8 MB")
        #expect((boxes[0].value as? NSNumber)?.boolValue == checked)
        #expect(!all.contains { $0.role == NSAccessibility.Role.button.rawValue })
    }

    @Test func aLabelWithoutDetailIsTheNameAlone() {
        #expect(ModelDownloadCopy.checkLabel(name: "Parakeet Ultra", detail: "Parakeet Ultra") == "Parakeet Ultra")
    }
}
