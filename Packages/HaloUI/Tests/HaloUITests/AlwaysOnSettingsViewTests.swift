import AppKit
import SwiftUI
import Testing

@testable import HaloUI

/// Settings › Always-on (add-always-on D11, task 5.7). The pane is values only, so every row is checked here.
@MainActor
struct AlwaysOnSettingsViewTests {
    private typealias S = AlwaysOnSettingsViewState

    @Test func defaultsAreOffWithTheD9Windows() {
        let state = S()
        #expect(!state.isOn)
        #expect(state.stateLine == nil)
        #expect(state.offer == nil)
        #expect(state.textRetention == "ninetyDays")
        #expect(state.audioRetention == "oneDay")
        #expect(!state.canDeleteAll)
    }

    /// The pane no longer says that this build does not record (task 6.3's grep).
    @Test func noLineSaysHaloDoesNotRecordInTheBackground() {
        let lines = [
            S.switchFooter, S.keepingFooter, S.policyLine, S.deleteAllConfirm, S.switchTitle,
        ]
        for line in lines {
            #expect(!line.localizedStandardContains("does not record in the background"), "\(line)")
        }
    }

    @Test func windowsAreOrderedShortestToLongest() {
        #expect(S.textOptions.map(\.id) == ["thirtyDays", "ninetyDays", "oneYear", "forever"])
        #expect(S.textOptions.map(\.title) == ["30 days", "90 days", "1 year", "Forever"])
        #expect(S.audioOptions.map(\.id) == ["oneHour", "sixHours", "oneDay", "threeDays", "sevenDays"])
        #expect(S.audioOptions.map(\.title) == ["1 hour", "6 hours", "24 hours", "3 days", "7 days"])
    }

    @Test func shorteningQuestionsNameTheCountAndWindow() {
        #expect(
            S.shortenText(count: 3, window: "30 days")
                == "Delete the words of 3 conversations older than 30 days now? This can't be undone.")
        #expect(S.shortenText(count: 1, window: "30 days").contains("1 conversation older"))
        #expect(
            S.shortenAudio(count: 2, window: "1 hour")
                == "Delete the audio of 2 conversations older than 1 hour now? The words stay.")
        #expect(S.shortenAudio(count: 1, window: "1 hour").contains("1 conversation older"))
    }

    /// The words of the item are "conversation", never meeting or call (D10).
    @Test func everyLineSaysConversationNotMeeting() {
        let lines = [S.deleteAllTitle, S.deleteAllConfirmTitle, S.deleteAllFailedLine, S.keepingFooter]
        for line in lines {
            #expect(!line.localizedStandardContains("meeting"), "\(line)")
        }
        #expect(S.deleteAllTitle == "Delete All Conversations…")
        // The one sentence that names the other kinds says they are untouched.
        #expect(S.deleteAllConfirm.contains("Dictations, meetings and notes stay."))
    }

    @Test func noEmDashInAnyLine() {
        let lines =
            [
                S.recordingTitle, S.switchTitle, S.switchFooter, S.recordingLine, S.resumeTitle, S.shortcutsTitle,
                S.toggleShortcutTitle, S.pauseShortcutTitle, S.keepingTitle, S.keepTextTitle, S.keepAudioTitle,
                S.keepingFooter, S.spaceUsedTitle, S.deleteAllTitle, S.deleteAllConfirmTitle, S.deleteAllConfirm,
                S.deleteAllMoveToTrash, S.deleteAllErase, S.deleteAllFailedLine, S.shortenConfirmTitle,
                S.shortenFailedLine,
                S.privacyTitle, S.policyTitle, S.policyLine,
            ] + S.textOptions.map(\.title) + S.audioOptions.map(\.title)
        for line in lines { #expect(!line.contains("\u{2014}"), "\(line)") }
    }
}

/// The drawn pane, read the way VoiceOver reads it. The walk sets AppKit's private process-wide accessibility flags
/// and restores them before returning.
@Suite(.serialized) @MainActor struct AlwaysOnSettingsPaneTests {
    private typealias S = AlwaysOnSettingsViewState

    /// Every accessibility label of the pane, and what pressing the element labelled `press` did.
    private func read(_ state: S, actions: AlwaysOnSettingsActions = AlwaysOnSettingsActions(), press: String? = nil)
        -> [String]
    {
        let hosting = NSHostingView(rootView: AlwaysOnSettingsView(state: state, actions: actions))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 1_200), styleMask: [.titled], backing: .buffered,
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
        hosting.frame = NSRect(x: 0, y: 0, width: 920, height: 1_200)
        hosting.layoutSubtreeIfNeeded()
        var labels: [String] = []
        walk(hosting, depth: 0) { element in
            for name in ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"] {
                guard let text = Self.attribute(element, name) as? String, !text.isEmpty else { continue }
                labels.append(text)
                if text == press { _ = element.perform(NSSelectorFromString("accessibilityPerformPress")) }
            }
        }
        return labels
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

    /// Resume shows for the owner's own pause, and pressing the line resumes. An automatic pause has no button,
    /// because nothing the person does there would end it.
    @Test func resumeShowsOnlyForTheOwnersPause() {
        var resumed = 0
        var actions = AlwaysOnSettingsActions()
        actions.resume = { resumed += 1 }
        let owner = read(S(isOn: true, stateLine: "Paused", offer: .resume), actions: actions, press: "Paused Resume")
        #expect(owner.contains("Paused Resume"))
        #expect(resumed >= 1)
        let meeting = read(S(isOn: true, stateLine: "Paused during your meeting", offer: .waits))
        #expect(meeting.contains("Paused during your meeting"))
        #expect(!meeting.contains { $0.contains("Resume") && !$0.contains("Pause or resume") }, "\(meeting)")
    }

    @Test func theRowsFollowTheLibrary() {
        let closed = read(S())
        #expect(!closed.contains(S.deleteAllTitle))
        #expect(!closed.contains(S.spaceUsedTitle))
        let open = read(S(spaceUsed: "1.2 GB", shortenFailed: true, canDeleteAll: true, deleteAllFailed: true))
        for text in [S.deleteAllTitle, S.shortenFailedLine, S.deleteAllFailedLine] {
            #expect(open.contains { $0.contains(text) }, "\(text) is not drawn: \(open)")
        }
        #expect(open.contains { $0.contains("1.2 GB") })
    }
}
