import AppKit
import Foundation
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// The notes rows in Settings (add-notes-editor D16, D17, D19, D21): the daily title's live preview, the defaults,
/// the copy, the text services switch reaching a live text view, the Open Today chord and Reset Settings. Each test
/// uses its own defaults suite and its own `TextServicesPolicy`, never the app's.
@Suite @MainActor struct NotesSettingsTests {
    private let name = "halo.notes.settings.tests.\(UUID().uuidString)"
    private var defaults: UserDefaults { UserDefaults(suiteName: name)! }

    private func settings(
        keep: DictationKeep = .thirtyDays, policy: TextServicesPolicy = TextServicesPolicy()
    ) -> NotesSettings {
        let history = DictationHistorySettings(defaults: defaults)
        history.keep = keep
        return NotesSettings(defaults: defaults, history: history, policy: policy)
    }

    /// Monday 7 December 2026, noon, in a fixed Gregorian calendar.
    private static let calendar: DailyNoteCalendar = {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = TimeZone(identifier: "Europe/London")!
        return DailyNoteCalendar(calendar: gregorian, locale: Locale(identifier: "en_US"))
    }()
    private static let now = calendar.calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 12))!

    private func pane(_ settings: NotesSettings) -> NotesSettingsViewState {
        NotesPaneBuilder.state(
            settings, templates: [.init(id: "daily", title: "Daily")], calendar: Self.calendar, now: Self.now)
    }

    @Test func livePreviewOfTheTitleFormat() {
        defer { UserDefaults().removePersistentDomain(forName: name) }
        let notes = settings()
        #expect(pane(notes).previewLine == "Today's note: 2026-12-07")

        // The spec's scenario: `dddd D MMM` on 2026-12-07.
        notes.dailyTitleFormat = "dddd D MMM"
        #expect(pane(notes).dailyTitlePreview == "Monday 7 Dec")

        notes.dailyTitleFormat = "dddd, MMMM D"
        #expect(pane(notes).dailyTitleFormat == "dddd, MMMM D")
        #expect(pane(notes).previewLine == "Today's note: Monday, December 7")

        // A blank format reads as the default, and the field keeps what was typed.
        notes.dailyTitleFormat = "  "
        #expect(pane(notes).dailyTitleFormat == "  ")
        #expect(pane(notes).dailyTitlePreview == "2026-12-07")
        #expect(settings().dailyTitleFormat == "  ")
    }

    @Test func templateChoiceReadsAsNoneWhenTheTemplateIsGone() {
        defer { UserDefaults().removePersistentDomain(forName: name) }
        let notes = settings()
        #expect(pane(notes).shownTemplateID == nil)
        notes.dailyTemplateID = "daily"
        #expect(pane(notes).shownTemplateID == "daily")
        notes.dailyTemplateID = "trashed"
        #expect(pane(notes).shownTemplateID == nil)
        #expect(settings().dailyTemplateID == "trashed")
    }

    @Test func defaultValues() {
        defer { UserDefaults().removePersistentDomain(forName: name) }
        let notes = settings()
        #expect(notes.dictationToToday)
        #expect(notes.keepsFormatting)
        #expect(!notes.textServicesAllowed)
        #expect(notes.dailyTitleFormat == "YYYY-MM-DD")
        #expect(notes.dailyTemplateID == nil)
        #expect(DictationShortcuts.defaultChords[.openToday] == nil)
        #expect(ShortcutAction.openToday.title == "Open Today")

        // Keep dictations Don't keep turns the unset default off; a choice the owner made stays.
        let off = settings(keep: .off)
        #expect(!off.dictationToToday)
        off.dictationToToday = true
        #expect(settings(keep: .off).dictationToToday)
        off.dictationToToday = false
        #expect(!settings().dictationToToday)
    }

    @Test func copy() {
        #expect(
            DictationSettingsViewState.alsoAddToTodayLine
                == "Words also go into today's note, which keeps them until you delete them, whatever Keep dictations says."
        )
        #expect(DictationSettingsViewState.alsoAddToTodayTitle == "Also add to Today")
        #expect(
            PrivacySettingsViewState.textServicesTitle
                == "Allow Writing Tools, Look Up, Translate and Services in Halo's text")
        #expect(
            PrivacySettingsViewState.textServicesLine
                == "Apple's text services can send text to Apple. Halo turns them off in its own text unless you allow them."
        )
        let credits = AboutSettingsViewState.software.map { "\($0.name), \($0.detail)" }
        #expect(credits.contains("swift-markdown, Apache License 2.0."))
        #expect(credits.contains("cmark-gfm, BSD 2-Clause License."))
    }

    /// About shows the license texts from `App/Resources/Acknowledgements/` inside Halo.
    @Test func licenseTextsAreBundled() throws {
        let licenses = AboutSettingsViewState.software.compactMap(\.license)
        #expect(licenses == ["swift-markdown-license", "cmark-gfm-license"])
        for id in licenses {
            let document = try #require(LegalWindowController.Document(rawValue: id))
            let markdown = try #require(document.markdown)
            #expect(markdown.hasPrefix("# \(document.title)\n\n"))
        }
        #expect(LegalWindowController.Document.swiftMarkdownLicense.markdown?.contains("Apache License") == true)
        #expect(
            LegalWindowController.Document.cmarkGFMLicense.markdown?.contains("Copyright (c) 2014, John MacFarlane")
                == true)
    }

    @Test func textServicesSwitchReachesALiveTextView() {
        defer { UserDefaults().removePersistentDomain(forName: name) }
        let policy = TextServicesPolicy(allowed: true)
        let notes = settings(policy: policy)
        // The stored value (off) wins over whatever the policy held.
        #expect(!policy.allowed)
        let view = HaloTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        view.textServicesPolicy = policy
        #expect(view.writingToolsBehavior == .none)
        #expect(view.validRequestor(forSendType: .string, returnType: nil) == nil)

        notes.textServicesAllowed = true
        #expect(view.writingToolsBehavior == .default)

        // The next launch reads it back into the policy.
        let next = TextServicesPolicy()
        #expect(settings(policy: next).textServicesAllowed)
        #expect(next.allowed)
        notes.textServicesAllowed = false
        #expect(view.writingToolsBehavior == .none)
    }

    /// A recorded Open Today chord opens today's note; every other chord still reaches dictation.
    @Test func openTodayChordCallsOpenToday() {
        let center = FakeShortcutCenter()
        var opened = 0
        var dictation: [ShortcutAction] = []
        center.install(
            onPress: DictationWiring.shortcutHandler(
                dictation: { dictation.append($0) }, openToday: { opened += 1 }))

        center.press(.openToday)
        #expect(opened == 1)
        #expect(dictation.isEmpty)
        center.press(.copyLastTranscript)
        center.press(.toggleDictation)
        #expect(opened == 1)
        #expect(dictation == [.copyLastTranscript, .toggleDictation])
    }

    @Test func resetSettingsRestoresTheNotesDefaults() async {
        defer { UserDefaults().removePersistentDomain(forName: name) }
        let notes = settings()
        notes.dailyTitleFormat = "D MMM"
        notes.dailyTemplateID = "daily"
        notes.keepsFormatting = false
        notes.textServicesAllowed = true
        notes.dictationToToday = false
        notes.reset()
        let next = settings(keep: .off)
        #expect(next.dailyTitleFormat == "YYYY-MM-DD")
        #expect(next.dailyTemplateID == nil)
        #expect(next.keepsFormatting)
        #expect(!next.textServicesAllowed)
        // The choice is gone, so Don't keep reads off again.
        #expect(!next.dictationToToday)
    }
}

/// A shortcut center that holds the handler Halo installs and fires it, as KeyboardShortcuts does on a key down.
@MainActor final class FakeShortcutCenter {
    private var onPress: (@MainActor (ShortcutAction) -> Void)?

    func install(onPress: @escaping @MainActor (ShortcutAction) -> Void) {
        self.onPress = onPress
    }

    func press(_ action: ShortcutAction) {
        onPress?(action)
    }
}
