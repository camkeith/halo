import AppKit
import HaloUI
import Testing

@testable import Halo

/// A query left in the toolbar stays readable when the appearance changes (add-small-requests D6). SwiftUI draws the
/// unfocused field from a string that holds the color of the appearance it was set in.
@MainActor @Suite(.serialized) struct SearchFieldAppearanceTests {
    enum Query: CaseIterable { case set, typed }

    @Test(arguments: [NSAppearance.Name.darkAqua, .aqua], Query.allCases)
    func theQueryFollowsTheAppearance(_ name: NSAppearance.Name, _ query: Query) async throws {
        let before = NSApp.appearance
        defer { NSApp.appearance = before }
        NSApp.appearance = NSAppearance(named: name == .aqua ? .darkAqua : .aqua)
        let window =
            query == .set
            ? LibraryFixtures.window(LibraryFixtures.searching("pricing"))
            : LibraryFixtures.window(LibraryFixtures.shipped())
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        defer { window.close() }
        window.makeKeyAndOrderFront(nil)
        func field() -> NSSearchField? {
            OnboardingWindowController.searchField(in: window.contentView?.superview)
        }
        try await waitUntil { field() != nil }
        let field = try #require(field())
        if query == .typed {
            window.makeFirstResponder(field)
            let editor = try #require(field.currentEditor() as? NSTextView)
            editor.insertText("pricing", replacementRange: NSRange(location: NSNotFound, length: 0))
            window.makeFirstResponder(nil)
        }
        try await waitUntil { field.stringValue == "pricing" && field.currentEditor() == nil }
        try await Task.sleep(for: .milliseconds(300))

        NSApp.appearance = NSAppearance(named: name)
        try await waitUntil { field.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == name }
        // What SwiftUI does after the change must not bring the old color back.
        try await Task.sleep(for: .milliseconds(500))
        let text = field.attributedStringValue
        let color = text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor ?? field.textColor
        var brightness: CGFloat?
        field.effectiveAppearance.performAsCurrentDrawingAppearance {
            brightness = color?.usingColorSpace(.sRGB)?.brightnessComponent
        }
        #expect(text.string == "pricing")
        #expect(try #require(brightness) == (name == .darkAqua ? 1 : 0))
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        #expect(condition())
    }
}
