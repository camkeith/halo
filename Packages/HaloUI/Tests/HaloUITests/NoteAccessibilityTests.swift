import AppKit
import HaloNotes
import SwiftUI
import Testing

@testable import HaloUI

/// What VoiceOver gets from the note view (task 11.5): labels on the title, editor, Reading
/// view, inspector and popovers; the provenance rotor; diff, placeholder, task box and Dictate
/// values; text size it can hear; and Reduce Motion on the Dictate item.
@Suite(.serialized) @MainActor struct NoteAccessibilityTests {
    private func style() throws -> ReadingStyle {
        ReadingStyle(defaults: try #require(UserDefaults(suiteName: "NoteAccessibilityTests")))
    }

    @Test func titleEditorAndReadingViewLabels() throws {
        #expect(NoteTitleField.label == "Title")
        #expect(NoteTitleField.placeholder == "Untitled")
        let editor = NoteEditorScrollView(readingStyle: try style(), actions: .inert)
        #expect(editor.sourceView.accessibilityLabel() == "Note")
        #expect(editor.readingView.accessibilityLabel() == "Reading view")
    }

    @Test func inspectorTabsHaveLabels() {
        #expect(NoteInspectorView.tabPickerLabel == "Inspector")
        #expect(NoteInspectorTab.allCases.map(\.title) == ["Properties", "Links", "Outline", "History"])
        #expect(NoteInspectorTab.allCases.map(\.shortcutDigit) == ["1", "2", "3", "4"])
    }

    @Test func completionPopoverLabelAndAnnouncement() throws {
        let harness = EditorHarness(text: "")
        let view = harness.textView
        view.completionSource = CompletionSource(notes: {
            [NoteCandidate(title: "Q1 plan"), NoteCandidate(title: "Q2")]
        })
        for character in "[[Q" { view.insertText(String(character), replacementRange: view.selectedRange()) }
        let list = try #require(view.completionPanel.accessibilityElement)
        #expect(list.accessibilityLabel() == "Suggestions")
        #expect(list.accessibilityRole() == .list)
        #expect(list.accessibilityValue() as? String == "Q1 plan")
        view.doCommand(by: #selector(NSResponder.moveDown(_:)))
        #expect(list.accessibilityValue() as? String == "Q2")
    }

    @Test func rotorIsPresent() {
        let harness = EditorHarness(text: "abc", runs: [EditorTaintRun(start: 0, end: 3, label: .thirdParty)])
        #expect(harness.textView.accessibilityCustomRotors().contains { $0.label == "Text from outside Halo" })
    }

    @Test func diffLinesArePrefixed() {
        #expect(DiffLine(.removed, "alpha").accessibilityValue == "Removed: alpha")
        #expect(DiffLine(.added, "beta").accessibilityValue == "Added: beta")
    }

    @Test func remoteImagePlaceholder() {
        #expect(RemoteImageView.placeholderLabel(host: "example.com") == "Remote image from example.com, not loaded")
        #expect(RemoteImageView.loadTitle == "Load image")
    }

    @Test func taskBoxesAreCheckboxes() {
        let box = TaskBoxView(checked: true, label: "Buy milk") {}
        #expect(box.accessibilityRole() == .checkBox)
        #expect(box.accessibilityLabel() == "Buy milk")
        #expect((box.accessibilityValue() as? NSNumber)?.intValue == 1)
        let open = TaskBoxView(checked: false, label: "") {}
        #expect((open.accessibilityValue() as? NSNumber)?.intValue == 0)
        #expect(open.accessibilityLabel() == "Task")
    }

    @Test func dictateItem() {
        let item = DictateItemView()
        item.reduceMotion = false
        #expect(item.accessibilityRole() == .button)
        #expect(item.accessibilityLabel() == "Dictate")
        #expect(item.accessibilityValue() as? String == "Not listening")
        #expect(item.accessibilityHelp() == "Dictate into this note")
        #expect(!item.isShowingLiveFill)
        var presses = 0
        item.onPress = { presses += 1 }
        #expect(item.accessibilityPerformPress())
        item.state = .listening
        #expect(item.accessibilityValue() as? String == "Listening")
        #expect(item.isShowingLiveFill)
        #expect(!item.isShowingStill)
        item.state = .unavailable
        #expect(!item.isAccessibilityEnabled())
        #expect(item.accessibilityHelp() == "Dictation isn't ready")
        #expect(!item.accessibilityPerformPress())
        #expect(presses == 1)
    }

    @Test func reduceMotionStillsOnlyTheDictateFill() {
        let item = DictateItemView()
        item.reduceMotion = true
        item.state = .listening
        #expect(!item.isShowingLiveFill)
        #expect(item.isShowingStill)
        #expect(item.accessibilityValue() as? String == "Listening")
        item.state = .idle
        #expect(!item.isShowingStill)
    }

    @Test func textSizeReachesVoiceOver() throws {
        let harness = EditorHarness(text: "Hello world")
        let view = harness.textView
        let readingStyle = try style()
        readingStyle.actualSize()
        view.sourceStyler = SourceStyler(readingStyle: readingStyle)
        func size() -> CGFloat? {
            let attributed = view.accessibilityAttributedString(for: NSRange(location: 0, length: 5))
            if let font = attributed?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont { return font.pointSize }
            let info = attributed?.attribute(.accessibilityFont, at: 0, effectiveRange: nil) as? [String: Any]
            return (info?["AXFontSize"] as? NSNumber).map { CGFloat($0.doubleValue) }
        }
        let before = try #require(size())
        view.makeTextLarger(nil)
        let after = try #require(size())
        #expect(after > before)
        view.makeTextStandardSize(nil)
        #expect(size() == before)
    }
}
