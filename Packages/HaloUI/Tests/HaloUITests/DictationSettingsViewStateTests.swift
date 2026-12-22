import Foundation
import HaloCore
import HaloUI
import Testing

/// The Dictation pane's strings per state, word for word from add-dictation design.md D14.
@Suite struct DictationSettingsViewStateTests {
    private typealias S = DictationSettingsViewState

    private static let languages = [
        S.Language(id: "en", name: "English", beta: false), S.Language(id: "de", name: "German", beta: false),
        S.Language(id: "pl", name: "Polish", beta: true), S.Language(id: "ja", name: "Japanese", beta: true),
    ]

    private func state(_ change: (inout S) -> Void = { _ in }) -> S {
        var state = S(languages: Self.languages)
        change(&state)
        return state
    }

    /// No Notch controls where they can do nothing (QA F15); Hide While Presenting stays for the bar.
    @Test func notchRowsNeedAnIslandAndTheNotchChosen() {
        #expect(state().showsShowHaloIn)
        #expect(state().showsNotchToggles)
        #expect(state().notchSectionTitle == S.notchTitle)
        let noIsland = state { $0.notchAvailable = false }
        #expect(!noIsland.showsShowHaloIn)
        #expect(!noIsland.showsNotchToggles)
        #expect(noIsland.notchSectionTitle == S.presentingSectionTitle)
        #expect(noIsland.presentingFootnote.hasPrefix("Screen sharing can capture the floating bar."))
        #expect(state().presentingFootnote.hasPrefix("Screen sharing can capture the notch."))
        #expect(state { $0.showHaloIn = .floatingBar }.showsShowHaloIn)
        #expect(!state { $0.showHaloIn = .floatingBar }.showsNotchToggles)
        #expect(state { $0.showHaloIn = .notch }.showsNotchToggles)
    }

    @Test func islandAvailabilityNeedsANotchAndNoSystemIsland() {
        let notched = NotchMetrics.thisMac
        #expect(SurfaceSelector.islandAvailable(modelIdentifier: "Mac16,5", builtInMetrics: notched))
        #expect(!SurfaceSelector.islandAvailable(modelIdentifier: "Mac16,5", builtInMetrics: nil))
        #expect(!SurfaceSelector.islandAvailable(modelIdentifier: "Mac17,10", builtInMetrics: notched))
    }

    @Test func statusHiddenWhenNothingNeedsAttention() {
        #expect(state().statusRows.isEmpty)
        #expect(
            state {
                $0.inactiveSeconds = 3_600
                $0.backgroundSeen = true
            }.statusRows.isEmpty)
        // Something that needs the user puts Status first, with its row.
        #expect(state { $0.microphone = .denied }.statusRows.map(\.id) == ["microphone"])
    }

    @Test func listeningOff() {
        let rows = state {
            $0.hotkeyReady = false
            $0.listener = .off
        }.statusRows
        #expect(rows.map(\.text) == ["Holding Fn in other apps won't start dictation."])
        #expect(rows.first?.action == .openInputMonitoring)
        #expect(rows.first?.action?.title == "Open Input Monitoring Settings")
    }

    @Test func listenerFailedWhileThePermissionReadsGranted() {
        let rows = state { $0.listener = .failed }.statusRows
        #expect(
            rows.map(\.text) == [
                "Halo couldn't start its key listener, so holding Fn in other apps won't start dictation."
            ])
        #expect(rows.first?.action == .showDiagnostics)
        #expect(rows.first?.action?.title == "Diagnostics…")
        #expect(rows.first?.status == .problem)
    }

    @Test func notNoticedAfterTenMinutesInactiveWithNoDelivery() {
        let line = "Halo hasn't noticed any keys from other apps. Input Monitoring may be off."
        let at10 = state { $0.inactiveSeconds = 600 }.statusRows
        #expect(at10.map(\.text) == [line])
        #expect(at10.first?.action == .openInputMonitoring)
        #expect(state { $0.inactiveSeconds = 540 }.statusRows.isEmpty)
        #expect(
            state {
                $0.inactiveSeconds = 900
                $0.backgroundSeen = true
            }.statusRows.isEmpty)
        #expect(
            state {
                $0.inactiveSeconds = 900
                $0.listener = .off
            }.statusRows.isEmpty)
    }

    @Test func microphoneNotAllowed() {
        let denied = state { $0.microphone = .denied }.statusRows
        #expect(denied.map(\.text) == ["Halo can't use the microphone, so dictation can't start."])
        #expect(denied.first?.action == .openMicrophone)
        #expect(denied.first?.action?.title == "Open Microphone Settings")
        #expect(state { $0.microphone = .notDetermined }.statusRows.first?.action?.title == "Allow Microphone")
        #expect(!state { $0.microphone = .denied }.showsMeter)
    }

    @Test func typingScopes() {
        let chosen = state { $0.typing = .chosenApps }.statusRows
        #expect(chosen.map(\.text) == ["Halo types only into the apps you chose. In other apps it copies your words."])
        #expect(chosen.first?.action == .openTyping)
        let clipboard = state { $0.typing = .clipboardOnly }.statusRows
        #expect(clipboard.map(\.text) == ["Typing into apps is off, so Halo copies your words instead."])
        #expect(clipboard.first?.action?.title == "Open System Settings")
    }

    @Test func clipboardPolicySkip() {
        let rows = state { $0.clipboardPolicySkip = true }.statusRows
        #expect(
            rows.map(\.text) == [
                "macOS asks before apps read the clipboard, so Halo leaves your words on it after pasting."
            ])
        #expect(rows.first?.action == nil)
    }

    @Test func secureInputNamesTheHolderAndTheKey() {
        let fn = state {
            $0.secureInput = true
            $0.secureInputApp = "1Password"
        }.statusRows
        #expect(
            fn.map(\.text) == [
                "1Password has secure input on. Holding Fn still works; Halo won't type into password fields."
            ])
        let command = state {
            $0.secureInput = true
            $0.secureInputApp = "1Password"
            $0.key = .rightCommand
        }.statusRows
        #expect(
            command.map(\.text) == [
                "1Password has secure input on. Holding Right Command still works; Halo won't type into password fields."
            ])
        let unknown = state { $0.secureInput = true }.statusRows
        #expect(unknown.first?.text.hasPrefix("An app has secure input on.") == true)
    }

    /// VoiceOver reserves Control and Option, so Secure Input must not say that chord still works (issue #134).
    /// The chosen key stays selected. Fn, Right Option and Right Command still do.
    @Test func voiceOverDoesNotClaimAReservedChordStillWorksUnderSecureInput() {
        let reserved = state {
            $0.secureInput = true
            $0.secureInputApp = "1Password"
            $0.key = .controlOption
            $0.voiceOverRunning = true
        }
        #expect(reserved.key == .controlOption)
        #expect(
            reserved.statusRows.map(\.text) == [
                "1Password has secure input on. Halo won't type into password fields."
            ])
        let option = state {
            $0.secureInput = true
            $0.secureInputApp = "1Password"
            $0.key = .rightOption
            $0.voiceOverRunning = true
        }.statusRows
        #expect(
            option.map(\.text) == [
                "1Password has secure input on. Holding Right Option still works; Halo won't type into password fields."
            ])
    }

    @Test func statusOrder() {
        let rows = state {
            $0.hotkeyReady = false
            $0.listener = .off
            $0.microphone = .denied
            $0.typing = .chosenApps
            $0.clipboardPolicySkip = true
            $0.secureInput = true
        }.statusRows
        #expect(rows.map(\.id) == ["hotkey", "microphone", "typing", "clipboard", "secureInput"])
    }

    @Test func shortcutStrings() {
        let fn = state()
        #expect(S.keyTitle == "Hold to dictate")
        #expect(
            S.Key.allCases.map(\.pickerTitle) == ["Fn (Globe)", "Right Option", "Right Command", "Control and Option"])
        #expect(S.Key.controlOption.name == "Control and Option")
        #expect(S.Key(rawValue: "controlOption") == .controlOption)
        #expect(fn.keyBehaviorTitle == "Fn key")
        #expect(
            S.KeyBehavior.allCases.map(\.title) == [
                "Hold to talk, double-tap to lock", "Tap to start, tap again to stop",
            ])
        #expect(S.controlOptionTitle == "Control and Option also start dictation")
        #expect(
            S.controlOptionFootnote
                == "For keyboards without Fn. Off while VoiceOver runs, because VoiceOver uses these keys.")
        #expect(S.keySpaceTitle == "Fn + Space locks hands-free")
        // While drafts and questions are off, nothing promises them.
        let offers = CommandJob.offersDraftsAndQuestions
        let place =
            HaloEdition.isAppStore
            ? "In a note" : offers ? "In a note or any app" : "In a note or on text you select in any app"
        #expect(
            fn.commandsFootnote == "\(place), hold Fn and Control, say what to do, then let go. "
                + "For example: make a table from this note. Halo shows the result before it changes anything"
                + (offers ? ", and a question opens in Quick Ask." : ".")
                + " To type a command instead, choose Give a Command\u{2026} in the menu bar."
                + (HaloEdition.isAppStore ? " In this edition voice commands work in Halo's notes." : ""))
        let chord = S(key: .controlOption).commandsFootnote
        #expect(chord.hasPrefix("\(place), hold Control, Option and Command, say"))
        #expect(chord.hasSuffix("Off while VoiceOver runs, because VoiceOver uses these keys."))
        #expect(S(key: .rightCommand).commandsFootnote.hasPrefix("\(place), hold Right Command and Control, say"))
        #expect(
            S.Shortcut.allCases.map(\.title) == [
                "Toggle dictation", "Pause or resume", "Paste last transcript", "Copy last transcript",
                "Show Halo controls", "Hide while presenting", "Undo AI edit", "Open Dictations",
                "Switch language", "Teach Halo the selected word",
            ])
        // Each raw value names HaloPlatform's `ShortcutAction` case, which the App's recorder looks up.
        #expect(
            S.Shortcut.allCases.map(\.rawValue) == [
                "toggleDictation", "pauseDictation", "pasteLastTranscript", "copyLastTranscript", "showHaloControls",
                "hideWhilePresenting", "undoAIEdit", "openDictations", "switchLanguage", "teachHalo",
            ])
        #expect(S.Shortcut.pauseDictation.footnote == "Works while a hands-free dictation runs.")
        #expect(S.cancelTitle == "Cancel")
        #expect(S.cancelValue == "Esc, while dictating")
        #expect(S.showAllShortcutsTitle == "Show All Shortcuts…")
        #expect(state { $0.key = .rightCommand }.keyBehaviorTitle == "Right Command key")
        #expect(state { $0.key = .controlOption }.keyBehaviorTitle == "Control and Option keys")
    }

    @Test func controlOptionToggleHiddenForTheControlOptionKey() {
        #expect(state().showsControlOption)
        #expect(state { $0.key = .rightOption }.showsControlOption)
        #expect(state { $0.key = .rightCommand }.showsControlOption)
        #expect(!state { $0.key = .controlOption }.showsControlOption)
        #expect(!state { $0.key = .controlOption }.showsKeySpace)
        #expect(state { $0.key = .controlOption }.globeLine == nil)
    }

    @Test func fnSpaceRowOnlyForFn() {
        #expect(state().showsKeySpace)
        #expect(!state { $0.key = .rightOption }.showsKeySpace)
        #expect(!state { $0.key = .rightCommand }.showsKeySpace)
    }

    @Test func globeLine() {
        #expect(state().globeLine == nil)
        #expect(
            state { $0.globeKey = .notRead }.globeLine
                == "If Fn opens Emoji or switches input sources, set your Globe key to Do Nothing.")
        let emoji = state { $0.globeKey = .emojiAndSymbols }
        #expect(emoji.globeLine == "Your Globe key opens Emoji & Symbols. Set it to Do Nothing to use Fn with Halo.")
        #expect(S.openKeyboardSettingsTitle == "Open Keyboard Settings")
        #expect(
            state {
                $0.globeKey = .emojiAndSymbols
                $0.key = .rightOption
            }.globeLine == nil)
    }

    @Test func languageStrings() {
        #expect(S.languageTitle == "Language")
        #expect(S.betaTitle == "Beta")
        #expect(S.languageFooter == "Halo writes in the language you choose. It doesn't guess.")
        #expect(state().fullLanguages.map(\.id) == ["en", "de"])
        #expect(state().betaLanguages.map(\.id) == ["pl", "ja"])
        #expect(state().languageLine == nil)
    }

    @Test func betaLanguage() {
        #expect(state { $0.language = "pl" }.languageLine == "Beta: Halo hasn't measured its accuracy in Polish yet.")
    }

    @Test func japaneseWithItsAppleLocaleMissing() {
        let japanese = state {
            $0.language = "ja"
            $0.languageAvailability = .appleLocaleMissing
        }
        #expect(
            japanese.languageLine
                == "Japanese needs Apple's on-device speech model for Japanese, which isn't on this Mac yet.")
        #expect(!japanese.showsDownloadModels)
    }

    @Test func notDownloadedAndLoading() {
        let missing = state {
            $0.language = "de"
            $0.languageAvailability = .notDownloaded(downloading: false)
        }
        #expect(missing.languageLine == "German needs Parakeet Ultra, which isn't downloaded yet.")
        #expect(missing.showsDownloadModels)
        #expect(S.downloadModelsTitle == "Download Models")
        let downloading = state {
            $0.language = "de"
            $0.languageAvailability = .notDownloaded(downloading: true)
        }
        #expect(downloading.languageLine == missing.languageLine)
        #expect(!downloading.showsDownloadModels)
        let loading = state {
            $0.language = "pl"
            $0.languageAvailability = .loading
        }
        #expect(loading.languageLine == "Parakeet Ultra is starting on this Mac. Polish works when it's ready.")
    }

    @Test func microphoneStrings() {
        let devices = [
            S.Device(id: "usb", name: "Shure MV7"), S.Device(id: "built-in", name: "MacBook Pro Microphone"),
            S.Device(id: "krisp", name: "Krisp Microphone", other: true),
        ]
        let automatic = state {
            $0.devices = devices
            $0.automaticDevice = "MacBook Pro Microphone"
        }
        #expect(S.microphoneTitle == "Microphone")
        #expect(S.otherDevicesTitle == "Other Devices")
        #expect(automatic.automaticTitle == "Automatic (MacBook Pro Microphone)")
        #expect(automatic.selectedTitle == "Automatic (MacBook Pro Microphone)")
        #expect(automatic.mainDevices.map(\.id) == ["usb", "built-in"])
        #expect(automatic.otherDevices.map(\.id) == ["krisp"])
        #expect(automatic.microphoneLine == nil)
        #expect(automatic.showsMeter)
        #expect(!automatic.meterListens)
        #expect(LevelMeterView.litColor(listening: automatic.meterListens) == HaloTokens.Color.ink)
        #expect(LevelMeterView.litColor(listening: true) == HaloTokens.Color.goldInk)
        #expect(
            state {
                $0.devices = devices
                $0.selectedDevice = "usb"
            }.selectedTitle == "Shure MV7")
        #expect(state().automaticTitle == "Automatic")
        #expect(
            S.microphoneFooter
                == "Automatic uses your Mac's input, but switches to the built-in mic when a Bluetooth headset is the "
                + "input, so the headset keeps full audio quality.")
    }

    @Test func missingDevice() {
        let missing = state {
            $0.selectedDevice = "usb"
            $0.deviceNote = .missing(device: "Shure MV7")
        }
        #expect(missing.microphoneLine == "Shure MV7 isn't connected. Halo uses Automatic until it's back.")
        #expect(missing.selectedTitle == "Shure MV7")
    }

    @Test func bluetoothAvoided() {
        let line = state { $0.deviceNote = .avoidedBluetooth(device: "AirPods Pro") }.microphoneLine
        #expect(
            line == "Halo uses the built-in mic while AirPods Pro is connected, so your audio stays at full quality.")
    }

    @Test func lidClosed() {
        let line = state { $0.deviceNote = .lidClosed(device: "AirPods Pro") }.microphoneLine
        #expect(line == "Your Mac's lid is closed, so Halo uses AirPods Pro.")
    }

    @Test func virtualDefaultAvoided() {
        let line = state { $0.deviceNote = .avoidedVirtual(device: "BlackHole 2ch") }.microphoneLine
        #expect(line == "Halo doesn't pick virtual devices like BlackHole 2ch on its own.")
    }

    @Test func noPlaceholderOrEmDash() {
        let dash = "\u{2014}"
        var states: [S] = [state()]
        states.append(
            state {
                $0.hotkeyReady = false
                $0.microphone = .denied
                $0.typing = .clipboardOnly
                $0.clipboardPolicySkip = true
                $0.secureInput = true
                $0.globeKey = .startDictation
                $0.language = "pl"
                $0.deviceNote = .lidClosed(device: "Shure MV7")
            })
        for value in states {
            let strings =
                value.statusRows.map(\.text)
                + [value.globeLine, value.languageLine, value.microphoneLine].compactMap {
                    $0
                }
            for text in strings {
                #expect(!text.contains(dash))
                #expect(!text.localizedCaseInsensitiveContains("todo"))
                #expect(!text.localizedCaseInsensitiveContains("lorem"))
            }
        }
    }

    // MARK: Notch (improve-notch-island D20, task 13.2)

    /// add-notch-membrane M15: Reduce Motion removes the membrane, so the footnote drops its sentence and reads as
    /// before the membrane; On click is unchanged either way.
    @Test func openNotchFootnoteDescribesTheMembraneOnlyWithoutReduceMotion() {
        var reduced = state { $0.showControlsChord = "⌃⇧⌘N" }
        reduced.reduceMotion = true
        #expect(
            reduced.openNotchFootnote
                == "Point at the notch, or press ⌃⇧⌘N, for Paste, Copy and more. Full-screen apps and an auto-hiding "
                + "menu bar always open on click.")
        var motion = reduced
        motion.reduceMotion = false
        #expect(motion.openNotchFootnote.contains("As you approach, the notch leans toward the pointer."))
        reduced.openNotch = .click
        motion.openNotch = .click
        #expect(reduced.openNotchFootnote == "Click the notch, or press ⌃⇧⌘N, for Paste, Copy and more.")
        #expect(motion.openNotchFootnote == reduced.openNotchFootnote)
    }

    @Test func notchFootersNameTheBoundChords() {
        let bound = state {
            $0.showControlsChord = "⌃⇧⌘N"
            $0.presentingChord = "⌃⇧⌘H"
        }
        #expect(bound.presentingFootnote == "Screen sharing can capture the notch. Presenting? ⌃⇧⌘H hides Halo.")
        #expect(
            bound.openNotchFootnote
                == "Point at the notch, or press ⌃⇧⌘N, for Paste, Copy and more. As you approach, the notch leans "
                + "toward the pointer. Full-screen apps and an auto-hiding menu bar always open on click.")
        var click = bound
        click.openNotch = .click
        #expect(click.openNotchFootnote == "Click the notch, or press ⌃⇧⌘N, for Paste, Copy and more.")
        let unbound = state()
        #expect(unbound.openNotch == .hover)
        #expect(
            unbound.openNotchFootnote
                == "Point at the notch for Paste, Copy and more. As you approach, the notch leans toward the pointer. "
                + "Full-screen apps and an auto-hiding menu bar always open on click.")
        #expect(unbound.presentingFootnote.hasPrefix("Screen sharing can capture the notch."))
        #expect(S.OpenNotch.allCases.map(\.title) == ["On hover", "On click"])
        #expect(S.OpenNotch.allCases.map(\.rawValue) == ["hover", "click"])
        #expect(
            S.showHaloInFootnote
                == "Automatic uses the notch on a notched built-in display, otherwise the floating bar.")
    }

    @Test func notchDefaultsAndRecentNeedsHistory() {
        let fresh = state()
        #expect(fresh.trackpadFeedback)
        #expect(!fresh.showRecentDictations)
        #expect(fresh.showRecentEnabled)
        #expect(!state { $0.historyOn = false }.showRecentEnabled)
        #expect(S.showRecentOffLine == "Turn on Keep dictations in Privacy")
        #expect(S.trackpadFeedbackTitle == "Trackpad feedback when the notch opens")
        #expect(S.openNotchTitle == "Open the notch")
        #expect(S.showRecentTitle == "Show recent dictations in the notch")
    }
}

/// The Dictation pane's Learning section and the Teach Halo shortcut row (add-personalization D13, D16).
@Suite struct DictationLearningTests {
    private typealias S = DictationSettingsViewState

    @Test func learningSwitchesAndTheirFootnotes() {
        let state = S()
        #expect(state.learn)
        #expect(state.screenNames)
        #expect(!S(learn: false, screenNames: false).learn)
        #expect(S.learningTitle == "Learning")
        #expect(S.learnTitle == "Learn from my corrections")
        #expect(
            S.learnFootnote
                == "Halo learns when you correct a dictation in Dictations, when you use Teach Halo, and when you "
                + "dictate into the same field again after fixing a word. It also learns whether you keep the final "
                + "period and capitals in email and chats. It never watches you type.")
        #expect(S.screenNamesTitle == "Use names on screen")
        #expect(
            S.screenNamesFootnote
                == "When you start dictating, Halo reads the window title, the text around your cursor and, in "
                + "Mail, Messages, Slack and Teams, the names in the conversation. It uses them to spell names in "
                + "that dictation. Nothing it reads is kept unless it ends up in your dictated text.")
    }

    @Test func teachHaloIsTheLastRecordableShortcut() {
        #expect(S.Shortcut.allCases.last == .teachHalo)
        #expect(S.Shortcut.teachHalo.title == "Teach Halo the selected word")
        #expect(S.Shortcut.teachHalo.rawValue == "teachHalo")
        #expect(S.Shortcut.teachHalo.footnote == "Adds the word you selected in any app to your dictionary.")
    }
}

/// The General pane's login item row (D11, D14).
@Suite struct GeneralSettingsViewStateTests {
    private typealias S = GeneralSettingsViewState

    @Test func on() {
        let state = S(loginItem: .enabled)
        #expect(state.openAtLogin)
        #expect(state.loginItemLine == nil)
        #expect(S.openAtLoginTitle == "Open Halo at login")
        #expect(
            S.footer
                == "Halo starts without opening its window. It keeps running while your Mac sleeps, so your dictation "
                + "keys work after it wakes. If you quit Halo, they stop until you open it again.")
    }

    @Test func off() {
        #expect(!S(loginItem: .notRegistered).openAtLogin)
        #expect(!S(loginItem: .notFound).openAtLogin)
        #expect(S(loginItem: .notRegistered).loginItemLine == nil)
    }

    @Test func requiresApproval() {
        let state = S(loginItem: .requiresApproval)
        #expect(state.openAtLogin)
        #expect(state.loginItemLine == "macOS needs your approval in Login Items.")
        #expect(S.openLoginItemsTitle == "Open Login Items Settings")
    }

    @Test func aRefusedChangeSaysSo() {
        let state = S(loginItem: .notRegistered, loginItemFailed: true)
        #expect(!state.openAtLogin)
        #expect(state.loginItemLine == "macOS couldn't change this setting. Try it in Login Items.")
    }

    @Test func generalNoticesRowsAndDefaults() {
        typealias G = S
        let notices = G(loginItem: .enabled).notices
        #expect(notices.showAttention)
        #expect(notices.showBackground)
        #expect(notices.keep == .standard)
        #expect(notices.announceListening == .headphonesElseTone)
        #expect(G.KeepNotices.allCases.map(\.title) == ["Standard", "Longer", "Until I close them"])
        #expect(G.KeepNotices.allCases.map(\.rawValue) == ["standard", "longer", "untilClosed"])
        #expect(
            G.AnnounceListening.allCases.map(\.title) == [
                "Speak on headphones, tone on speakers", "Always speak", "Tone only", "Never",
            ])
        #expect(G.AnnounceListening.allCases.map(\.rawValue) == ["headphonesElseTone", "always", "tone", "never"])
        #expect(G.noticesFooter == "Notices about a dictation you just made always show.")
    }

    @Test func announcementFootnoteDescribesTheDefaultNotTheCurrentChoice() {
        #expect(
            S.announceFootnote
                == "By default, Halo plays a tone on speakers: the microphone may hear VoiceOver and type its words.")
    }
}
