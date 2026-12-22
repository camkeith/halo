import AppKit
import SwiftUI
import Testing

@testable import HaloUI

/// The toast's fit check counts lines as SwiftUI draws them, and VoiceOver reads a toast's whole text even when the
/// card cuts it (add-voice-commands round 3: the Undo policy toast lost its instruction to the line limit).
@Suite(.serialized) @MainActor struct NotificationToastLayoutTests {
    private static let cut =
        "macOS doesn't let Halo read your clipboard, so it can't paste your original. To allow it, choose Allow for Halo in Privacy & Security, Paste from Other Apps."
    private static let samples = [
        "Your clipboard couldn't be put back.",
        "Press \u{2318}Z there, or copy your original text. Your clipboard couldn't be put back.",
        "Halo checked the words, not where they were. Press \u{2318}Z there to undo. Your clipboard couldn't be put back.",
        "macOS blocked Halo from reading your clipboard. Turn on Halo in Privacy & Security, Paste from Other Apps, or copy your original.",
        cut,
    ]

    /// Lines as SwiftUI lays out the detail in the text column, with no line limit.
    private func swiftUILines(_ text: String, style: TypeStyle) -> Int {
        let view = Text(verbatim: text)
            .haloTextStyle(style)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: NotificationToast.Layout.textWidth, alignment: .leading)
        let host = NSHostingView(rootView: view)
        host.layoutSubtreeIfNeeded()
        return Int((host.fittingSize.height / style.lineHeight).rounded())
    }

    @Test func theFitCheckCountsLinesAsSwiftUIDrawsThem() {
        for text in Self.samples {
            #expect(
                NotificationToast.Layout.lines(text, style: HaloTokens.Typography.body)
                    == swiftUILines(text, style: HaloTokens.Typography.body), "\(text)")
        }
        #expect(NotificationToast.Layout.lines(Self.cut, style: HaloTokens.Typography.body) == 4)
        #expect(!NotificationToast.Layout.fits(message: "Couldn't undo in Mail", detail: Self.cut))
        // The Undo policy toast's detail (`CommandController.undoPolicyDetail`) fits whole (round 7).
        let policy = Self.samples[3]
        #expect(NotificationToast.Layout.fits(message: "Couldn't undo in Microsoft PowerPoint", detail: policy))
    }

    @Test func theTextColumnIsTheCardLessItsPaddingGapAndDismissButton() {
        #expect(NotificationToast.Layout.textWidth == 296)
        #expect(NotificationToast.Layout.lineLimit == 3)
    }

    /// VoiceOver hears the whole detail, even past the line limit. The test sets AppKit's process-wide
    /// `accessibilityEnabled` and enhanced user interface flags and puts them back before it returns, with no await
    /// between, so no other main-actor test runs while they are on (as `PlateAccessibilityTests` does).
    @Test func voiceOverReadsTheWholeDetail() throws {
        let toast = NotificationToast(message: "Couldn't undo in Mail", detail: Self.cut, onDismiss: {})
            .frame(width: NotificationToast.Layout.width)
        let window = NSWindow(contentViewController: NSHostingController(rootView: toast))
        window.isReleasedWhenClosed = false
        defer { window.close() }
        // SwiftUI builds its accessibility tree only while an assistive app is on, as in DestructiveConfirmationTests.
        let app = NSApplication.shared
        app.setValue(true, forKey: "accessibilityEnabled")
        app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: true))
        defer {
            app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: false))
            app.setValue(false, forKey: "accessibilityEnabled")
        }
        window.contentView?.layoutSubtreeIfNeeded()
        let root = try #require(window.contentView)
        #expect(labels(in: root, depth: 0).contains(Self.cut))
        #expect(labels(in: root, depth: 0).contains("Couldn't undo in Mail"))
    }

    private func labels(in element: NSObject, depth: Int) -> [String] {
        func attribute(_ name: String) -> Any? {
            let selector = NSSelectorFromString(name)
            return element.responds(to: selector) ? element.perform(selector)?.takeUnretainedValue() : nil
        }
        var found = [attribute("accessibilityLabel"), attribute("accessibilityValue")].compactMap { $0 as? String }
        guard depth < 40 else { return found }
        for case let child as NSObject in attribute("accessibilityChildren") as? [Any] ?? [] {
            found += labels(in: child, depth: depth + 1)
        }
        return found
    }
}
