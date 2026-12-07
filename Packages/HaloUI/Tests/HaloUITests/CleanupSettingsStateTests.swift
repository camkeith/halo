import Foundation
import HaloUI
import Testing

/// The Cleanup section's strings and enabled states, word for word from add-dictation-cleanup design.md D10.
@Suite struct CleanupSettingsStateTests {
    private typealias S = CleanupRowsState

    private static let terminal = S.App(
        id: "com.apple.Terminal", name: "Terminal", iconKey: "/System/Applications/Utilities/Terminal.app",
        isFixed: true)
    private static let xcode = S.App(
        id: "com.apple.dt.Xcode", name: "Xcode", iconKey: "/Applications/Xcode.app", isFixed: false)
    private static let notes = S.App(
        id: "com.apple.Notes", name: "Notes", iconKey: "/System/Applications/Notes.app", isFixed: false)

    private func state(_ change: (inout S) -> Void = { _ in }) -> S {
        var state = S(apps: [Self.terminal, Self.xcode, Self.notes])
        change(&state)
        return state
    }

    @Test func everyFixedString() {
        #expect(S.title == "Cleanup")
        #expect(S.enabledTitle == "Clean up dictation")
        #expect(
            S.enabledFootnote
                == "Removes filler words, applies spoken corrections like “scratch that”, and formats punctuation. "
                + "“New line” and “new paragraph” work either way. Your exact words stay available: hold Option in "
                + "the Halo menu to paste them as spoken, or choose Undo AI Edit in Dictations.")
        #expect(S.styleTitle == "Style")
        #expect(S.Style.allCases.map(\.title) == ["Standard", "Casual", "Very casual"])
        #expect(
            S.Style.allCases.map(\.description) == [
                "Full sentences and punctuation.", "Your phrasing, light punctuation.", "Lowercase, no final period.",
            ])
        #expect(S.Style.allCases.map(\.rawValue) == ["standard", "casual", "veryCasual"])
        #expect(S.listsTitle == "Format lists")
        #expect(S.listsFootnote == "Three or more items become a bulleted list.")
        #expect(S.matchContextTitle == "Match the text around the cursor")
        #expect(
            S.matchContextFootnote
                == "Halo reads a few characters on each side of the cursor when you start dictating, to fit capitals "
                + "and spaces. They stay on this Mac and are not saved.")
        #expect(S.appsTitle == "Keep my wording in")
        #expect(S.fixedCaption == "Always")
        #expect(S.addAppTitle == "Add App…")
        #expect(S.restoreDefaultsTitle == "Restore Defaults")
        #expect(
            S.appsFootnote
                == "In these apps Halo removes filler words and applies spoken punctuation, but never rewrites what "
                + "you said. Terminals always work this way.")
        #expect(S.profileName == "S1-mini by Superwhisper")
        #expect(S.downloadTitle == "Download S1-mini")
    }

    @Test func defaultsAreOnAndStandard() {
        let state = S()
        #expect(state.enabled && state.lists && state.matchContext)
        #expect(state.style == .standard)
        #expect(state.controlsEnabled && state.listsEnabled)
        #expect(!state.isCustomized)
        #expect(state.languageLine == nil)
    }

    @Test func controlsDisabledWhileOff() {
        let off = state {
            $0.enabled = false
            $0.isCustomized = true
        }
        #expect(!off.controlsEnabled)
        #expect(!off.listsEnabled)
        // The rules-only list is never consulted while cleanup is off (review finding 5, second round).
        #expect(!off.appsEnabled)
        #expect(!off.restoreDefaultsEnabled)
        #expect(off.profileLine == "Off. Turn on Clean up dictation to use it.")
        #expect(off.statusRows.isEmpty)
    }

    @Test func appsAndRestoreDefaultsWhileOn() {
        #expect(state().appsEnabled)
        #expect(!state().restoreDefaultsEnabled)
        #expect(state { $0.isCustomized = true }.restoreDefaultsEnabled)
    }

    /// Style applies on the rules route in every language, so only Format lists is off for German (review
    /// finding 4).
    @Test func germanDisablesListsOnly() {
        let german = state {
            $0.language = "de"
            $0.languageName = "German"
        }
        #expect(!german.listsEnabled)
        #expect(german.controlsEnabled)
        #expect(german.languageLine != nil)
        #expect(german.profileLine == "Ready on this Mac for English dictation.")
    }

    @Test func missingModelKeepsStyleAndListsEnabled() {
        let missing = state { $0.model = .missing }
        #expect(missing.listsEnabled)
        #expect(missing.controlsEnabled)
    }

    @Test func lowPowerSaysSoInTheProfileLine() {
        #expect(state { $0.lowPower = true }.profileLine == "Ready on this Mac. Low Power Mode uses rules for now.")
    }

    @Test func profileLinePerState() {
        let cases: [(S.Model, S.Service, String, Bool)] = [
            (.missing, .starting, "Not downloaded. Cleanup uses rules until it is.", true),
            (.downloading(percent: 42), .starting, "Downloading, 42%. Cleanup uses rules until it is ready.", false),
            (.verifying, .starting, "Checking the download.", false),
            (.failed, .starting, "The download did not pass its check. Cleanup uses rules.", true),
            (.ready, .starting, "Starting on this Mac.", false),
            (.ready, .ready, "Runs on this Mac.", false),
            (.ready, .failed, "Could not start. Dictation uses rules.", false),
        ]
        for (model, service, line, offers) in cases {
            let profile = state {
                $0.model = model
                $0.service = service
            }
            #expect(profile.profileLine == line)
            #expect(profile.offersDownload == offers, "\(model)")
        }
    }

    @Test func languageLines() {
        func line(_ id: String, _ name: String) -> String? {
            state {
                $0.language = id
                $0.languageName = name
            }.languageLine
        }
        #expect(line("de", "German") == "Cleanup in German uses language rules. AI cleanup is English only.")
        #expect(
            line("pl", "Polish")
                == "Cleanup in Polish removes repeated words and fixes spacing. AI cleanup is English only.")
        #expect(line("ja", "Japanese") == "Cleanup in Japanese fixes spacing. AI cleanup is English only.")
        #expect(line("zh", "Chinese") == "Cleanup in Chinese fixes spacing. AI cleanup is English only.")
        for id in ["fr", "es", "pt", "it", "nl"] {
            #expect(line(id, "X") == "Cleanup in X uses language rules. AI cleanup is English only.")
        }
        #expect(line("en", "English") == nil)
    }

    @Test func terminalRowsAreFixedAndOthersRemovable() {
        let apps = state().apps
        #expect(apps.filter(\.isFixed).map(\.id) == ["com.apple.Terminal"])
        #expect(apps.filter { !$0.isFixed }.map(\.removeLabel) == ["Remove Xcode", "Remove Notes"])
    }

    @Test func statusRowsOnlyForLowPowerAndAFailedService() {
        #expect(state().statusRows.isEmpty)
        let lowPower = state { $0.lowPower = true }.statusRows
        #expect(lowPower.map(\.text) == ["Low Power Mode is on, so cleanup uses rules only."])
        #expect(lowPower.first?.action == nil)
        #expect(
            state {
                $0.lowPower = true
                $0.enabled = false
            }.statusRows.isEmpty)
        let failed = state { $0.service = .failed }.statusRows
        #expect(failed.map(\.text) == ["AI cleanup could not start. Dictation uses rules."])
        #expect(failed.first?.action == .showDiagnostics)
        #expect(failed.first?.action?.title == "Diagnostics…")
        #expect(
            state {
                $0.service = .failed
                $0.enabled = false
            }.statusRows.isEmpty)
        // The pane's Status section carries them after its own rows.
        let pane = DictationSettingsViewState(microphone: .denied, cleanup: state { $0.lowPower = true })
        #expect(pane.statusRows.map(\.id) == ["microphone", "cleanupLowPower"])
    }

    /// No shipped string is a TODO, promises something later, or has an em dash.
    @Test func noPlaceholderCopy() {
        var texts = [
            S.title, S.enabledTitle, S.enabledFootnote, S.styleTitle, S.listsTitle, S.listsFootnote,
            S.matchContextTitle, S.matchContextFootnote, S.appsTitle, S.fixedCaption, S.addAppTitle,
            S.restoreDefaultsTitle, S.appsFootnote, S.profileName, S.downloadTitle,
        ]
        texts += S.Style.allCases.flatMap { [$0.title, $0.description] }
        let models: [S.Model] = [.missing, .downloading(percent: 7), .verifying, .failed, .ready]
        for model in models {
            for service in S.Service.allCases {
                let each = state {
                    $0.model = model
                    $0.service = service
                    $0.lowPower = true
                }
                texts.append(each.profileLine)
                let off = state {
                    $0.model = model
                    $0.enabled = false
                }
                texts.append(off.profileLine)
                texts += each.statusRows.map(\.text)
            }
        }
        for id in ["de", "pl", "ja"] { texts.append(state { $0.language = id }.languageLine ?? "") }
        texts += state().apps.map(\.removeLabel)
        for text in texts {
            #expect(!text.contains("TODO"), "\(text)")
            #expect(!text.lowercased().contains("coming soon"), "\(text)")
            #expect(!text.contains("\u{2014}"), "\(text)")
        }
    }
}
