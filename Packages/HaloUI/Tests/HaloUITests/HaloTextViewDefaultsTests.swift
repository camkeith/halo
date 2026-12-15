import AppKit
import Testing

@testable import HaloUI

/// Every default of design D5 and D19 on a new `HaloTextView`.
@Suite @MainActor struct HaloTextViewDefaultsTests {
    /// The string type Services still use.
    static let legacyString = NSPasteboard.PasteboardType(rawValue: "NSStringPboardType")

    @Test func textKitTwoAndNoSwitch() {
        let harness = EditorHarness(text: "# Title\n\nBody")
        #expect(harness.textView.textLayoutManager != nil)
        #expect(harness.textView.didSwitchToTextKit1 == false)
        let plain = HaloTextView()
        #expect(plain.textLayoutManager != nil)
        let container = NSTextContainer()
        let fromContainer = HaloTextView(frame: .zero, textContainer: container)
        #expect(fromContainer.textLayoutManager != nil)
        #expect(fromContainer.didSwitchToTextKit1 == false)
    }

    @Test func automaticFeaturesAreOff() {
        let view = HaloTextView()
        #expect(view.isRichText == false)
        #expect(view.importsGraphics == false)
        #expect(view.allowsImageEditing == false)
        #expect(view.usesFontPanel == false)
        #expect(view.isAutomaticQuoteSubstitutionEnabled == false)
        #expect(view.isAutomaticDashSubstitutionEnabled == false)
        #expect(view.isAutomaticLinkDetectionEnabled == false)
        #expect(view.isAutomaticDataDetectionEnabled == false)
        #expect(view.isAutomaticTextReplacementEnabled == false)
        #expect(view.isAutomaticSpellingCorrectionEnabled == false)
        #expect(view.smartInsertDeleteEnabled == false)
        #expect(view.inlinePredictionType == .no)
        #expect(view.mathExpressionCompletionType == .no)
        #expect(view.isContinuousSpellCheckingEnabled == true)
        #expect(view.usesFindBar == true)
        #expect(view.isIncrementalSearchingEnabled == true)
        #expect(view.allowsUndo == true)
    }

    @Test func textServicesAreRefusedByDefault() {
        let harness = EditorHarness(text: "hello world")
        let view = harness.textView
        view.textServicesPolicy = TextServicesPolicy()
        view.setSelectedRange(NSRange(location: 0, length: 5))
        #expect(view.writingToolsBehavior == .none)
        for type in [NSPasteboard.PasteboardType.string, Self.legacyString] {
            #expect(view.validRequestor(forSendType: type, returnType: nil) == nil)
            #expect(view.validRequestor(forSendType: nil, returnType: type) == nil)
        }
    }

    @Test func defaultContextMenu() throws {
        let harness = EditorHarness(text: "hello world")
        let view = harness.textView
        view.textServicesPolicy = TextServicesPolicy()
        view.setSelectedRange(NSRange(location: 0, length: 5))
        let menu = try #require(view.menu(for: rightClick(in: harness.window)))
        let titles = menu.items.map(\.title)
        let actions = menu.items.compactMap { $0.action.map(NSStringFromSelector) }
        for refused in HaloTextView.refusedMenuActions { #expect(!actions.contains(refused)) }
        #expect(!titles.contains { $0.hasPrefix("Look Up") || $0.hasPrefix("Translate") })
        #expect(!titles.contains { $0.contains("Writing Tools") || $0 == "Proofread" || $0 == "Rewrite" })
        #expect(!titles.contains("Services"))
        #expect(actions.contains("cut:"))
        #expect(actions.contains("copy:"))
        #expect(actions.contains("paste:"))
        #expect(actions.contains("pasteAsPlainText:"))
        #expect(menu.items.first?.isSeparatorItem == false)
        #expect(menu.items.last?.isSeparatorItem == false)
        for (index, item) in menu.items.enumerated() where index > 0 && item.isSeparatorItem {
            #expect(!menu.items[index - 1].isSeparatorItem)
        }
    }

    @Test func policyOnRestoresServices() throws {
        let harness = EditorHarness(text: "hello world")
        let view = harness.textView
        view.textServicesPolicy = TextServicesPolicy(allowed: true)
        view.setSelectedRange(NSRange(location: 0, length: 5))
        #expect(view.writingToolsBehavior == .default)
        #expect(view.validRequestor(forSendType: Self.legacyString, returnType: nil) != nil)
        #expect(view.validRequestor(forSendType: nil, returnType: Self.legacyString) != nil)
        let menu = try #require(view.menu(for: rightClick(in: harness.window)))
        #expect(menu.items.contains { $0.title.hasPrefix("Look Up") })
    }

    @Test func quotesStayStraight() {
        let harness = EditorHarness()
        let view = harness.textView
        for character in "\"draft\" -- it's" {
            view.insertText(String(character), replacementRange: view.selectedRange())
        }
        #expect(view.string == "\"draft\" -- it's")
        #expect(view.string.unicodeScalars.allSatisfy { $0.isASCII })
    }

    @Test func readingStyleSteps() throws {
        let suite = "HaloTextViewDefaultsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let style = ReadingStyle(defaults: defaults)
        let harness = EditorHarness(text: "Body text")
        let view = harness.textView
        view.sourceStyler = SourceStyler(readingStyle: style)
        #expect(style.humanSize == 14)
        #expect(view.validateUserInterfaceItem(menuItem(#selector(HaloTextView.makeTextStandardSize(_:)))) == false)

        view.makeTextLarger(nil)
        view.makeTextLarger(nil)
        #expect(style.humanSize == 17)
        #expect(defaults.integer(forKey: ReadingStyle.defaultsKey) == 4)
        #expect((view.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize == 17)
        #expect(ReadingStyle(defaults: defaults).humanSize == 17)

        view.makeTextStandardSize(nil)
        #expect(style.humanSize == 14)
        #expect((view.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize == 14)

        for _ in 0..<5 { view.makeTextSmaller(nil) }
        #expect(style.humanSize == 12)
        #expect(view.validateUserInterfaceItem(menuItem(#selector(HaloTextView.makeTextSmaller(_:)))) == false)
        for _ in 0..<9 { view.makeTextLarger(nil) }
        #expect(style.humanSize == 20)
        #expect(style.machineSize == 21)
        #expect(view.validateUserInterfaceItem(menuItem(#selector(HaloTextView.makeTextLarger(_:)))) == false)
        view.makeTextStandardSize(nil)
        #expect(style.humanSize == 14)
        #expect(view.string == "Body text")
    }

    private func rightClick(in window: NSWindow) -> NSEvent {
        NSEvent.mouseEvent(
            with: .rightMouseDown, location: NSPoint(x: 20, y: 20), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    private func menuItem(_ action: Selector) -> NSMenuItem {
        NSMenuItem(title: "", action: action, keyEquivalent: "")
    }
}
