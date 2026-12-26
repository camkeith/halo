import Foundation
import HaloCore
import Testing

@testable import HaloUI

/// The store edition's words name nothing it lacks (add-macos-testflight D3); `make test-store` runs it.
@Suite(.enabled(if: HaloEdition.isAppStore)) struct StoreEditionCopyTests {
    private static let lacking = [
        "type into", "types your", "type for you", "read the text", "read its text", "on screen", "window title",
        "around your cursor", "types the text", "Chosen apps", "Choose All apps", "control all apps",
    ]

    private func check(_ text: String?) {
        guard let text else { return }
        for phrase in Self.lacking { #expect(!text.contains(phrase), "\(text)") }
    }

    @Test func onboardingNamesOnlyPasting() {
        let anywhere: [AnywherePhase] = [
            .ready, .typed(app: "Notes", verified: false, hallmark: nil), .copied(app: "Notes"),
            .message(.couldNotType), .hotkeyOff,
        ]
        for step in OnboardingStep.allCases {
            for permission in [PermissionPhase.notRequested, .waiting, .granted, .denied, .stale] {
                for phase in anywhere {
                    let state = OnboardingViewState(
                        currentStep: step,
                        numberedSteps: [.microphone, .hotkey, .typing, .tryIt, .shortcuts, .anywhere],
                        typingListName: "System & App Protection Override", protectionOverride: true, appName: "Halo",
                        permission: permission, anywherePhase: phase)
                    for text in [state.headline, state.paragraph, state.doesLine, state.caption] { check(text) }
                }
            }
        }
        let typing = OnboardingViewState(
            currentStep: .typing, numberedSteps: [.typing], typingListName: "System & App Protection Override",
            protectionOverride: true, appName: "Halo", permission: .notRequested)
        #expect(typing.primaryButton == .continue && typing.secondaryButtons.isEmpty)
        #expect(typing.paragraph?.contains("Press ⌘V") == true)
        var dictation = DictationSettingsViewState(typing: .clipboardOnly)
        dictation.protectionOverride = true
        #expect(dictation.statusRows.first { $0.id == "typing" }?.action == nil)
        #expect(!WelcomeLegalCopy.linksOnly.contains("agree"))
    }

    @Test func settingsAndNoticesNameOnlyPasting() {
        for text in [
            DictationSettingsViewState.learnFootnote, PrivacySettingsViewState.personalizationLine,
            DictionarySettingsViewState.learnedEmptySentence, SnippetsSettingsViewState.headerLine,
        ] { check(text) }
        // Voice commands stay in notes: no Accessibility API reads another app's selection here.
        let footnote = DictationSettingsViewState(key: .fn).commandsFootnote
        #expect(footnote.hasPrefix("In a note, hold"))
        #expect(footnote.contains("In this edition voice commands work in Halo's notes."))
        #expect(!footnote.contains("any app"))
        check(footnote)
        let copied = NoticeCatalog.d4()
        #expect(copied.title == "Copied.")
        #expect(copied.detail == "Press \u{2318}V to paste.")
    }
}
