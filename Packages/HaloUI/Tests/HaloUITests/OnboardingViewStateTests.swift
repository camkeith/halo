import Foundation
import HaloUI
import Testing

@Suite struct OnboardingViewStateTests {
    private static let steps26: [OnboardingStep] = [.microphone, .typing, .tryIt]
    private static let steps273: [OnboardingStep] = [.microphone, .hotkey, .typing, .tryIt]

    private func state(
        _ step: OnboardingStep,
        protectionOverride: Bool = false,
        listName: String = "Accessibility",
        _ build: (inout OnboardingViewState) -> Void = { _ in }
    ) -> OnboardingViewState {
        var state = OnboardingViewState(
            currentStep: step,
            numberedSteps: protectionOverride ? Self.steps273 : Self.steps26,
            typingListName: protectionOverride ? "System & App Protection Override" : listName,
            protectionOverride: protectionOverride,
            appName: "Halo"
        )
        build(&state)
        return state
    }

    @Test func offlineSpeechRecoveryKeepsSkipAvailable() {
        for reason in [WaitReason.notDownloaded, .downloadPaused, .downloadFailed] {
            let exercise = state(.tryIt) {
                $0.tryPhase = .waitingForModel(reason)
                $0.modelDownloadsOffline = true
            }
            #expect(!exercise.primaryEnabled)
            #expect(exercise.secondaryButtons == [.skip])
            #expect(exercise.paragraph?.contains("offline") == true)
            let anywhere = state(.anywhere) {
                $0.anywherePhase = .waitingForModel(reason)
                $0.modelDownloadsOffline = true
            }
            #expect(!anywhere.primaryEnabled)
            #expect(anywhere.secondaryButtons == [.skip])
            #expect(anywhere.paragraph?.contains("Settings › Models") == true)
        }
    }

    @Test func recoveryAfterACompletedExerciseNeverInstructsPeopleToSkip() {
        let reasons: [WaitReason] = [
            .notDownloaded, .downloadPaused, .serviceUnavailable, .queued, .verifying, .downloading,
            .languageUnavailable, .loading(engine: "Parakeet Ultra"), .downloadFailed,
            .engineFailed(engine: "Parakeet Ultra", failure: .couldNotStart),
        ]
        for reason in reasons {
            for offline in [false, true] {
                let retry = state(.anywhere) {
                    $0.anywherePhase = .waitingForModel(reason)
                    $0.anywhereDone = true
                    $0.modelDownloadsOffline = offline
                }
                #expect(retry.primaryButton == .continue || retry.secondaryButtons == [.continue])
                #expect(retry.paragraph?.localizedCaseInsensitiveContains("skip") == false, "\(reason)")
            }
        }
    }

    @Test func aPreviousDictationKeepsContinueAvailableDuringRecovery() {
        let blocked: [AnywherePhase] = [
            .waitingForModel(.serviceUnavailable), .waitingForModel(.downloadFailed),
            .waitingForModel(.notDownloaded), .waitingForModel(.downloadPaused),
            .waitingForModel(.engineFailed(engine: "Parakeet Ultra", failure: .couldNotStart)),
            .microphoneNeeded(denied: true), .hotkeyOff, .notNoticed,
        ]
        for phase in blocked {
            let retry = state(.anywhere) {
                $0.anywherePhase = phase
                $0.anywhereDone = true
                $0.modelDownloadsOffline = true
            }
            #expect(retry.secondaryButtons == [.continue], "\(phase)")
            #expect(state(.anywhere) { $0.anywherePhase = phase }.secondaryButtons == [.skip], "\(phase)")
        }
    }

    /// Every D13 headline and primary title, word for word.
    @Test func headlinesAndPrimaryTitles() {
        let cases: [(OnboardingViewState, String, String?)] = [
            (state(.welcome), "Your voice, written on this Mac.", "Get Started"),
            (state(.microphone), "Let Halo hear you.", "Allow Microphone"),
            (state(.microphone) { $0.permission = .waiting }, "Let Halo hear you.", "Waiting for macOS"),
            (state(.microphone) { $0.permission = .granted }, "Halo can hear you.", "Continue"),
            (
                state(.microphone) {
                    $0.permission = .granted
                    $0.microphonePhase = .noDevice
                }, "Connect a microphone.", "Open Sound Settings"
            ),
            (
                state(.microphone) {
                    $0.permission = .granted
                    $0.microphonePhase = .noSound
                }, "Halo can't hear anything yet.", "Continue"
            ),
            (state(.microphone) { $0.permission = .denied }, "Halo can't hear you yet.", "Open System Settings"),
            (state(.typing), "Let Halo type for you.", "Open System Settings"),
            (state(.typing, protectionOverride: true), "Let Halo type for you.", "Choose an App…"),
            (state(.typing) { $0.permission = .granted }, "Halo can type into every app.", "Continue"),
            (
                state(.typing, protectionOverride: true) { $0.permission = .chosenAppsOnly },
                "Halo can type into the apps you chose.", "Continue"
            ),
            (state(.typing) { $0.permission = .stale }, "Let Halo type for you.", "Quit and Reopen"),
            (state(.hotkey, protectionOverride: true), "Let Halo notice the Fn key.", "Open System Settings"),
            (state(.hotkey) { $0.permission = .stale }, "Let Halo notice the Fn key.", "Quit and Reopen"),
            (
                state(.tryIt) { $0.tryPhase = .microphoneNeeded(denied: false) }, "Halo can't hear you yet.",
                "Allow Microphone"
            ),
            (
                state(.tryIt) { $0.tryPhase = .microphoneNeeded(denied: true) }, "Halo can't hear you yet.",
                "Open System Settings"
            ),
            (state(.tryIt), "Hold Fn and say hello.", "Hold to Talk"),
            (state(.tryIt) { $0.tryPhase = .noInputDevice }, "Connect a microphone.", "Open Sound Settings"),
            (
                state(.tryIt) { $0.tryPhase = .listening(level: -20, elapsed: 1, handsFree: true) },
                "Hold Fn and say hello.", "Stop"
            ),
            (
                state(.tryIt) { $0.tryPhase = .listening(level: -20, elapsed: 1, handsFree: false) },
                "Hold Fn and say hello.", "Hold to Talk"
            ),
            (
                state(.tryIt) {
                    $0.tryPhase = .waitingForModel(.engineFailed(engine: "Parakeet Ultra", failure: .couldNotStart))
                }, "The speech model needs another try.", "Check Again"
            ),
            (
                state(.tryIt) { $0.tryPhase = .waitingForModel(.downloadFailed) },
                "The speech model needs another try.",
                "Try Again"
            ),
            (
                state(.tryIt) {
                    $0.tryPhase = .waitingForModel(.notDownloaded)
                    $0.ledger = [
                        LedgerRow(id: "u", name: "Parakeet Ultra", phase: .notDownloaded(totalBytes: 632_200_000)),
                        LedgerRow(id: "s", name: "S1-mini", phase: .notDownloaded(totalBytes: 468_000_000)),
                    ]
                }, "Set up speech recognition.", "Download Speech Model"
            ),
            (
                state(.tryIt) { $0.tryPhase = .waitingForModel(.downloading) }, "Downloading the speech model.",
                "Hold to Talk"
            ),
            (
                state(.tryIt) { $0.tryPhase = .message(TryPhase.tooShortMessage) }, "Hold Fn and say hello.",
                "Try Again"
            ),
            (
                state(.tryIt) { $0.tryPhase = .result(text: "Hello from Halo.", hallmark: "h", caption: nil) },
                "Hold Fn and say hello.", "Continue"
            ),
            (state(.complete), "Setup is complete.", "Open Halo"),
        ]
        for (state, headline, primary) in cases {
            #expect(state.headline == headline)
            #expect(state.primaryTitle == primary)
        }
    }

    @Test func paragraphsAndLines() {
        #expect(
            state(.welcome).paragraph
                == "Halo turns speech into text with models that run on your Mac. There's no account, and nothing "
                + "leaves without asking."
        )
        #expect(
            state(.welcome) { $0.ledger = Self.firstRunLedger }.doesLine
                == "Get Started downloads the checked models (1.1 GB, once) from Hugging Face. Setup continues "
                + "while they download."
        )
        #expect(state(.welcome) { $0.ledger = Self.firstRunLedger }.secondaryButtons.map(\.title) == ["Download Later"])
        #expect(
            state(.microphone).doesLine
                == "Halo listens only when you ask it to: while you hold its key or test it here. "
                + "The audio stays on this Mac."
        )
        #expect(
            state(.microphone) { $0.permission = .denied }.paragraph
                == "Turn on Halo under Microphone in System Settings."
        )
        #expect(
            state(.typing, listName: "Device Control and Data Access").paragraph
                == "Halo types your words into the app you're using. macOS calls this permission Device Control and "
                + "Data Access."
        )
        // Before the grant, explain the selected app and manual paste.
        let protection = state(.typing, protectionOverride: true)
        #expect(
            protection.paragraph
                == "Choose the app where you want Halo to type. macOS calls this permission System & App Protection Override."
        )
        #expect(
            protection.doesLine
                == "Halo uses it to type and to read the text next to your cursor. It never records your screen or "
                + "what you type."
        )
        #expect(
            protection.caption
                == "You can skip this step. In other apps, press ⌘V to paste your words."
        )
        #expect(state(.typing).caption == "Without it, Halo copies your words and you press ⌘V.")
        let blueIndicator = "While Halo types, macOS shows a blue indicator in the menu bar. That's expected."
        #expect(state(.typing, protectionOverride: true) { $0.permission = .chosenAppsOnly }.caption == blueIndicator)
        #expect(state(.typing, protectionOverride: true) { $0.permission = .granted }.caption == blueIndicator)
        #expect(state(.typing) { $0.permission = .granted }.caption == nil)
        #expect(
            state(.typing, protectionOverride: true) { $0.permission = .chosenAppsOnly }.secondaryButtons
                == []
        )
        #expect(
            state(.hotkey) { $0.permission = .stale }.caption
                == "Already turned it on? macOS applies it after Halo reopens."
        )
        #expect(state(.hotkey) { $0.permission = .stale }.inlineButton == .openSystemSettings)
        #expect(state(.typing).secondaryButtons == [.notNow])
        #expect(state(.typing) { $0.permission = .stale }.secondaryButtons == [.notNow])
        #expect(state(.tryIt).secondaryButtons == [.skip])
        #expect(
            state(.tryIt) { $0.tryPhase = .waitingForModel(.downloading) }.paragraph
                == "You can skip this step while the download continues."
        )
        #expect(
            state(.tryIt) { $0.tryPhase = .waitingForModel(.notDownloaded) }.paragraph
                == "Download the speech model from Hugging Face to dictate on this Mac, or skip this step."
        )
        #expect(
            state(.tryIt) { $0.tryPhase = .waitingForModel(.downloadFailed) }.paragraph
                == "The speech model didn't download. Try Again starts the download again."
        )
        #expect(
            state(.tryIt) { $0.tryPhase = .waitingForModel(.loading(engine: "Parakeet Ultra")) }.paragraph
                == "Parakeet Ultra is starting on this Mac. The first start takes up to a minute."
        )
        #expect(state(.tryIt) { $0.tryPhase = .result(text: "a", hallmark: "h", caption: nil) }.paragraph == nil)
    }

    @Test func globeAdviceDoesNotReplaceInstructedFn() {
        #expect(state(.tryIt) { $0.globeKey = .doNothing }.headline == "Hold Fn and say hello.")
        #expect(state(.tryIt) { $0.globeKey = .doNothing }.globeLine == nil)
        for key in GlobeKey.allCases where key != .doNothing {
            #expect(state(.tryIt) { $0.globeKey = key }.headline == "Hold Fn and say hello.")
            #expect(state(.tryIt) { $0.globeKey = key }.inlineButton == .openKeyboardSettings)
        }
        #expect(
            state(.tryIt) { $0.globeKey = .systemDefault }.globeLine
                == "Your Globe key may open Emoji or switch input sources. Set it to Do Nothing to use Fn with Halo."
        )
        #expect(
            state(.tryIt) { $0.globeKey = .emojiAndSymbols }.globeLine
                == "Your Globe key opens Emoji & Symbols. Set it to Do Nothing to use Fn with Halo."
        )
    }

    /// Try it uses the resolved key name. Globe advice applies only when the instructed key is Fn.
    @Test func tryItNamesTheKey() {
        func tryIt(_ key: String, globe: GlobeKey = .doNothing) -> OnboardingViewState {
            state(.tryIt) {
                $0.dictationKey = key
                $0.globeKey = globe
            }
        }
        #expect(tryIt("Fn").headline == "Hold Fn and say hello.")
        #expect(tryIt("Right Option").headline == "Hold Right Option and say hello.")
        #expect(tryIt("Right Command").headline == "Hold Right Command and say hello.")
        #expect(tryIt("Control and Option").headline == "Hold Control and Option and say hello.")
        #expect(
            tryIt("Control and Option", globe: .emojiAndSymbols).headline == "Hold Control and Option and say hello.")
        #expect(tryIt("Control and Option", globe: .emojiAndSymbols).globeLine == nil)
        #expect(tryIt("Right Option", globe: .emojiAndSymbols).headline == "Hold Right Option and say hello.")
        #expect(tryIt("Right Option", globe: .emojiAndSymbols).globeLine == nil)
        #expect(tryIt("Right Option", globe: .emojiAndSymbols).inlineButton == nil)
        #expect(tryIt("Fn").doesLine == "Or click the button to start and click again to stop.")
    }

    @Test func microphoneProof() {
        let heard = state(.microphone) {
            $0.permission = .granted
            $0.microphonePhase = .heard
            $0.deviceName = "Built-in Microphone"
        }
        #expect(heard.proofLine == "Heard you")
        #expect(heard.deviceLine == "Built-in Microphone")
        #expect(heard.bluetoothLine == nil)
        let silent = state(.microphone) {
            $0.permission = .granted
            $0.microphonePhase = .noSound
            $0.deviceName = "AirPods Pro"
            $0.bluetoothInput = true
        }
        #expect(silent.proofLine == "No sound from AirPods Pro. Check that it isn't muted.")
        #expect(silent.headline == "Halo can't hear anything yet.")
        #expect(
            silent.paragraph == "The mark hasn't moved. Check the input in Sound Settings, then say something.")
        #expect(
            silent.bluetoothLine
                == "AirPods and other Bluetooth mics switch to call quality while Halo listens. A wired or built-in "
                + "mic sounds better."
        )
        #expect(silent.secondaryButtons == [.openSoundSettings])
        let none = state(.microphone) {
            $0.permission = .granted
            $0.microphonePhase = .noDevice
        }
        #expect(none.showsMicrophoneMeter == false)
        #expect(none.secondaryButtons == [.continue])
    }

    @Test func stepIndexLabel() {
        #expect(state(.typing).stepIndexLabel == "Step 2 of 3, Accessibility")
        #expect(state(.hotkey, protectionOverride: true).stepIndexLabel == "Step 2 of 4, Input Monitoring")
        #expect(state(.microphone).isDone(.microphone) == false)
        #expect(state(.typing).isDone(.microphone))
        #expect(state(.complete).isDone(.tryIt))
        // Skipping typing before 27.3 adds the Input Monitoring step, so Complete counts four (D4, D14).
        var skipped = state(.complete)
        skipped.numberedSteps = [.microphone, .typing, .hotkey, .tryIt]
        skipped.skippedSteps = [.typing]
        #expect(skipped.isDone(.typing) == false)
        #expect(skipped.isSkipped(.typing))
        #expect(skipped.isDone(.microphone))
        #expect(skipped.stepIndexLabel == "3 of 4 steps done, Accessibility skipped")
        #expect(state(.complete).stepIndexLabel == "All 3 steps done: Microphone, Accessibility, Try it")
        let tryIt = state(.tryIt) { $0.skippedSteps = [.microphone] }
        #expect(tryIt.stepIndexLabel == "Step 3 of 3, Try it, Microphone skipped")
        #expect(tryIt.isSkipped(.tryIt) == false)
    }

    /// Hands-free recording titles the control "Stop"; any recording gives it the value "Recording".
    @Test func holdToTalkTitleAndValue() {
        let idle = state(.tryIt)
        #expect(idle.holdToTalkTitle == "Hold to Talk")
        #expect(idle.holdToTalkValue == nil)
        let handsFree = state(.tryIt) { $0.tryPhase = .listening(level: -20, elapsed: 1, handsFree: true) }
        #expect(handsFree.holdToTalkTitle == "Stop")
        #expect(handsFree.holdToTalkValue == "Recording")
        let held = state(.tryIt) { $0.tryPhase = .listening(level: -20, elapsed: 1, handsFree: false) }
        #expect(held.holdToTalkTitle == "Hold to Talk")
        #expect(held.holdToTalkValue == "Recording")
    }

    /// Get Started downloads the checklist on Welcome. Later steps have their own checklist button.
    @Test func ledgerDownloadTitle() {
        let rows = [
            LedgerRow(id: "u", name: "Parakeet Ultra", phase: .notDownloaded(totalBytes: 632_200_000)),
            LedgerRow(id: "s", name: "S1-mini", phase: .notDownloaded(totalBytes: 468_000_000)),
        ]
        #expect(state(.welcome) { $0.ledger = rows }.ledgerDownloadTitle == nil)
        #expect(!state(.welcome) { $0.ledger = rows }.ledgerDownloadEnabled)
        let offline = state(.welcome) {
            $0.ledger = rows
            $0.modelDownloadsOffline = true
        }
        #expect(offline.doesLine == nil)
        #expect(offline.modelDownloadNotice == ModelDownloadCopy.offlineLine)
        #expect(state(.microphone) { $0.ledger = rows }.ledgerDownloadTitle == "Download 2 models (1.1 GB)")
        #expect(state(.microphone) { $0.ledger = rows }.ledgerDownloadEnabled)
        #expect(
            state(.microphone) { $0.ledger = [rows[0]] }.ledgerDownloadTitle == "Download 1 model (632.2 MB)")
        let cleared = rows.map { row in
            LedgerRow(id: row.id, name: row.name, phase: row.phase, role: row.role, checked: false)
        }
        #expect(state(.microphone) { $0.ledger = cleared }.ledgerDownloadTitle == "Select a model")
        #expect(!state(.microphone) { $0.ledger = cleared }.ledgerDownloadEnabled)
        // The checklist and the speech-only exercise have different download actions.
        #expect(
            state(.tryIt) {
                $0.ledger = rows
                $0.tryPhase = .waitingForModel(.notDownloaded)
            }.ledgerDownloadTitle == "Download 2 models (1.1 GB)")
        let queued = rows.map { LedgerRow(id: $0.id, name: $0.name, phase: .queued(totalBytes: 1)) }
        #expect(state(.microphone) { $0.ledger = queued }.ledgerDownloadTitle == nil)
    }

    @Test func recommendationLineDisappearsWhenACheckChanges() {
        let recommended: Set<String> = ["parakeet-ultra-coreml", "s1-mini-q4km"]
        let rows = [
            LedgerRow(
                id: "parakeet-ultra-coreml", name: "Parakeet Ultra", phase: .notDownloaded(totalBytes: 632_200_000),
                role: "Dictation", checked: true),
            LedgerRow(
                id: "s1-mini-q4km", name: "S1-mini", phase: .notDownloaded(totalBytes: 484_200_000), role: "Cleanup",
                checked: true),
            LedgerRow(
                id: "parakeet-tdt-v2-coreml", name: "Parakeet TDT v2", phase: .notDownloaded(totalBytes: 100),
                role: "English fallback", checked: false),
        ]
        let matched = state(.microphone) {
            $0.ledger = rows
            $0.recommendedIDs = recommended
            $0.memoryKnown = true
        }
        #expect(matched.recommendationLine == "Recommended for this Mac.")
        #expect(!matched.recommendationLine!.contains("Qwen"))
        var changed = rows
        changed[1].checked = false
        let edited = state(.microphone) {
            $0.ledger = changed
            $0.recommendedIDs = recommended
        }
        #expect(edited.recommendationLine == nil)
        #expect(edited.ledgerDownloadTitle == "Download 1 model (632.2 MB)")
        let unknown = state(.microphone) {
            $0.ledger = rows
            $0.recommendedIDs = recommended
            $0.memoryKnown = false
        }
        #expect(unknown.recommendationLine == "A model recommendation is unavailable on this Mac.")
    }

    /// Parakeet Ultra and S1-mini checked, Parakeet TDT v2 not: the first-run checklist.
    private static let firstRunLedger = [
        LedgerRow(
            id: "parakeet-ultra-coreml", name: "Parakeet Ultra", phase: .notDownloaded(totalBytes: 632_200_000),
            role: "Dictation", checked: true),
        LedgerRow(
            id: "s1-mini-q4km", name: "S1-mini", phase: .notDownloaded(totalBytes: 484_200_000), role: "Cleanup",
            checked: true),
        LedgerRow(
            id: "parakeet-tdt-v2-coreml", name: "Parakeet TDT v2", phase: .notDownloaded(totalBytes: 100),
            role: "English fallback", checked: false),
    ]

    /// QA onb-4: Welcome states the checked download, and says nothing about one when every model is on this Mac.
    @Test func welcomeFollowsTheLedger() {
        let recommended: Set<String> = ["parakeet-ultra-coreml", "s1-mini-q4km"]
        var oneChecked = Self.firstRunLedger
        oneChecked[1].checked = false
        let one = state(.welcome) { $0.ledger = oneChecked }
        #expect(
            one.doesLine
                == "Get Started downloads the checked model (632.2 MB, once) from Hugging Face. Setup continues "
                + "while it downloads.")
        #expect(one.secondaryButtons == [.downloadLater])

        var noneChecked = Self.firstRunLedger
        noneChecked[0].checked = false
        noneChecked[1].checked = false
        let none = state(.welcome) { $0.ledger = noneChecked }
        #expect(none.doesLine == nil)
        #expect(none.secondaryButtons.isEmpty)
        #expect(none.primaryTitle == "Get Started")

        let installed = Self.firstRunLedger.map {
            LedgerRow(id: $0.id, name: $0.name, phase: .ready(hallmark: "on this Mac · SHA-256 315ba01f"))
        }
        let ready = state(.welcome) {
            $0.ledger = installed
            $0.recommendedIDs = recommended
        }
        #expect(ready.doesLine == nil)
        #expect(ready.secondaryButtons.isEmpty)
        #expect(ready.recommendationLine == nil)
        #expect(ready.primaryTitle == "Get Started")

        var loading = installed
        loading[0].phase = .checkQueued
        let loadingState = state(.tryIt) {
            $0.ledger = loading
            $0.recommendedIDs = recommended
        }
        #expect(loadingState.recommendationLine == nil)

        var downloading = installed
        downloading[1].phase = .queued(totalBytes: 484_200_000)
        let downloadingState = state(.microphone) {
            $0.ledger = downloading
            $0.recommendedIDs = recommended
        }
        #expect(downloadingState.recommendationLine == "Recommended for this Mac.")
    }

    /// QA onb-7: a model that is still checked does not show the ready check, and the icon-only remove control has a tooltip.
    @Test func removalControlShowsTheRowsStateAndNamesItsAction() {
        let ready = LedgerRow(id: "u", name: "Parakeet Ultra", phase: .ready(hallmark: "sha"))
        let queued = LedgerRow(id: "u", name: "Parakeet Ultra", phase: .checkQueued)
        #expect(ready.control == .remove(.ready))
        #expect(queued.control == .remove(.pending))
        #expect(LedgerRow(id: "s", name: "S1-mini", phase: .notDownloaded(totalBytes: 1)).control == .none)
        #expect(ready.removeHelp == "Remove Parakeet Ultra\u{2026}")
    }

    @Test func downloadedLedgerRowsOfferRemoval() {
        #expect(LedgerRow(id: "u", name: "Parakeet Ultra", phase: .ready(hallmark: "sha")).isDownloaded)
        #expect(LedgerRow(id: "u", name: "Parakeet Ultra", phase: .checking(since: .now)).isDownloaded)
        #expect(LedgerRow(id: "u", name: "Parakeet Ultra", phase: .checkQueued).isDownloaded)
        #expect(!LedgerRow(id: "s", name: "S1-mini", phase: .notDownloaded(totalBytes: 1)).isDownloaded)
        #expect(
            !LedgerRow(
                id: "s", name: "S1-mini",
                phase: .downloading(completed: 1, total: 2, bytesPerSecond: nil, secondsLeft: nil)
            ).isDownloaded)
    }

    @Test func permissionValues() {
        #expect(state(.typing) { $0.permission = .granted }.permissionValue == "Allowed")
        #expect(state(.microphone) { $0.permission = .waiting }.permissionValue == "Waiting for macOS")
        #expect(state(.typing).permissionName == "Accessibility")
        #expect(state(.welcome).permissionValue == nil)
        #expect(state(.tryIt) { $0.tryPhase = .microphoneNeeded(denied: true) }.permissionName == "Microphone")
        #expect(SettingsGuideView.stateText(.granted) == "Allowed")
        #expect(SettingsGuideView.stateText(.notRequested) == "Waiting for macOS")
    }

    /// The Microphone step's sentence names the plate's mark, not a meter (onboarding-live-mark D6).
    @Test func meterSentenceNamesTheMark() {
        for phase in [MicrophonePhase.listening, .heard] {
            let granted = state(.microphone) {
                $0.permission = .granted
                $0.microphonePhase = phase
            }
            #expect(granted.paragraph == "Say something. The mark fills when Halo hears you.")
        }
    }

    /// The level verdict's lines, word for word, with no em dash.
    @Test func verdictLinesAreVerbatim() {
        #expect(LevelVerdict.tooQuiet.line == "Too quiet. Move closer or speak up.")
        #expect(LevelVerdict.good.line == "Sounds good.")
        #expect(LevelVerdict.tooLoud.line == "Too loud. Move back a little.")
        #expect(LevelVerdict.tooQuiet.spoken == "too quiet")
        #expect(LevelVerdict.good.spoken == "sounds good")
        #expect(LevelVerdict.tooLoud.spoken == "too loud")
        for verdict in [LevelVerdict.tooQuiet, .good, .tooLoud] {
            #expect(!verdict.line.contains("\u{2014}"))
        }
    }

    /// The value `LevelMeterView` gives VoiceOver (it throttles updates to twice a second itself).
    @Test func meterAccessibilityValue() {
        #expect(LevelMeterView.accessibilityValue(for: -18.4) == "-20 dB")
        #expect(LevelMeterView.accessibilityValue(for: -42.6) == "-45 dB")
        #expect(LevelMeterView.accessibilityValue(for: -0.2) == "0 dB")
        #expect(LevelMeterView.accessibilityValue(for: -61) == "Below -60 dB")
    }

    @Test func tryItFormats() {
        #expect(TryPhase.hallmark(engine: "Parakeet Ultra", seconds: 0.05) == "on this Mac · Parakeet Ultra · 0.05 s")
        #expect(
            TryPhase.hallmark(engine: "Parakeet Ultra", cleanup: "S1-mini", seconds: 0.18)
                == "on this Mac · Parakeet Ultra · S1-mini · 0.18 s")
        #expect(TryPhase.spokenLine("um hello") == "You said: \u{201C}um hello\u{201D}")
        #expect(TryPhase.timerText(2.43) == "0:02.4")
        #expect(TryPhase.timerText(65) == "1:05.0")
        #expect(
            TryPhase.fallbackCaption(engine: "Apple Speech")
                == "Parakeet Ultra is still loading, so Apple Speech wrote this. Try again in a moment."
        )
        #expect(state(.tryIt) { $0.tryPhase = .listening(level: -20, elapsed: 1, handsFree: true) }.primaryEnabled)
        #expect(state(.tryIt) { $0.tryPhase = .writing }.primaryEnabled == false)
        #expect(state(.tryIt) { $0.tryPhase = .waitingForModel(.downloading) }.primaryEnabled == false)
        #expect(state(.microphone) { $0.permission = .waiting }.primaryEnabled == false)
    }

    @Test func ledgerFormats() {
        let downloading = LedgerRow(
            id: "u", name: "Parakeet Ultra",
            phase: .downloading(completed: 412_300_000, total: 632_100_000, bytesPerSecond: 38_200_000, secondsLeft: 5)
        )
        #expect(downloading.statusText == "412.3 / 632.1 MB")
        #expect(downloading.rateText == "38.2 MB/s · 0:05 left")
        #expect(LedgerRow(id: "u", name: "U", phase: .notDownloaded(totalBytes: 632_100_000)).statusText == "632.1 MB")
        #expect(LedgerRow(id: "u", name: "U", phase: .verifying).statusText == "verifying SHA-256")
        #expect(LedgerRow(id: "u", name: "U", phase: .checking(since: .now)).statusText == nil)
        #expect(LedgerRow.duration(3725) == "1:02:05")
        #expect(LedgerRow(id: "u", name: "S1-mini", phase: .ready(hallmark: "h")).announcement == "S1-mini is ready.")
    }

    @Test func announcements() {
        #expect(
            state(.tryIt) { $0.tryPhase = .listening(level: -20, elapsed: 0, handsFree: false) }.announcement
                == "Listening"
        )
        #expect(
            state(.tryIt) { $0.tryPhase = .result(text: "Hello from Halo.", hallmark: "h", caption: nil) }
                .announcement == "Hello from Halo."
        )
        #expect(state(.typing) { $0.permission = .granted }.announcement == "Allowed. Halo can type into every app.")
    }

    /// The hotkey step's privacy line now that the idle listener sees modifier changes only (add-dictation D12).
    @Test func hotkeyPrivacyLine() {
        let line = "When you're not dictating, Halo sees only modifier keys like Fn, never the letters you type."
        #expect(state(.hotkey).doesLine == line)
        #expect(state(.hotkey, protectionOverride: true).doesLine == line)
        #expect(state(.hotkey) { $0.permission = .stale }.doesLine == line)
        #expect(state(.hotkey, protectionOverride: true) { $0.permission = .stale }.doesLine == line)
        #expect(OnboardingViewState.modifiersOnlyLine == line)
    }

    /// The hotkey step names the key Halo tells the user to press (add-onboarding-shortcuts D19).
    @Test func hotkeyStepNamesTheKey() {
        func hotkey(_ key: String, granted: Bool = false, globe: GlobeKey = .doNothing) -> OnboardingViewState {
            state(.hotkey, protectionOverride: true) {
                $0.dictationKey = key
                $0.globeKey = globe
                if granted { $0.permission = .granted }
            }
        }
        #expect(hotkey("Fn").headline == "Let Halo notice the Fn key.")
        #expect(hotkey("Fn", granted: true).headline == "Halo can notice the Fn key.")
        #expect(hotkey("Right Option").headline == "Let Halo notice the Right Option key.")
        #expect(hotkey("Right Option", granted: true).headline == "Halo can notice the Right Option key.")
        #expect(hotkey("Control and Option").headline == "Let Halo notice Control and Option.")
        #expect(hotkey("Control and Option", granted: true).headline == "Halo can notice Control and Option.")
        #expect(hotkey("Fn", globe: .emojiAndSymbols).headline == "Let Halo notice the Fn key.")
        #expect(
            hotkey("Right Option").doesLine
                == "When you're not dictating, Halo sees only modifier keys like Right Option, never the letters you "
                + "type.")
        #expect(
            hotkey("Control and Option").doesLine
                == "When you're not dictating, Halo sees only modifier keys like Control and Option, never the "
                + "letters you type.")
        #expect(
            hotkey("Right Option").paragraph
                == "Input Monitoring lets Halo start dictation when you hold Right Option in any app.")
    }

    /// Every Any app phase's headline, primary and secondary titles and announcement (add-dictation D12, D14).
    @Test func anywhereCopy() {
        func any(_ phase: AnywherePhase, done: Bool = false, globe: GlobeKey = .doNothing, key: String = "Fn")
            -> OnboardingViewState
        {
            state(.anywhere) {
                $0.anywherePhase = phase
                $0.anywhereDone = done
                $0.globeKey = globe
                $0.dictationKey = key
            }
        }
        let hallmark = "on this Mac · Parakeet Ultra · 0.21 s"
        let cases: [(OnboardingViewState, String, String?, [OnboardingButton])] = [
            (any(.ready), "Now try it in any app.", "Skip", [.openPracticeNote]),
            (any(.ready, done: true), "Now try it in any app.", "Continue", [.openPracticeNote]),
            (any(.listening(app: "Notes", elapsed: 1)), "Now try it in any app.", "Skip", []),
            (any(.writing), "Now try it in any app.", "Skip", []),
            (
                any(.typed(app: "Notes", verified: true, hallmark: hallmark), done: true), "Typed into Notes.",
                "Continue",
                [.tryAgain]
            ),
            (any(.copied(app: "Mail"), done: true), "Copied for Mail.", "Continue", [.allowTyping]),
            (any(.message(.noTextField)), "Now try it in any app.", "Skip", [.tryAgain]),
            (any(.hotkeyOff), "Let Halo notice the Fn key.", "Open System Settings", [.skip]),
            (
                any(.hotkeyOff, key: "Right Option"), "Let Halo notice the Right Option key.", "Open System Settings",
                [.skip]
            ),
            (any(.notNoticed), "Halo didn't notice the Fn key.", "Open System Settings", [.skip]),
            (
                any(.notNoticed, globe: .emojiAndSymbols), "Halo didn't notice the Fn key.", "Open System Settings",
                [.skip]
            ),
            (
                any(.notNoticed, globe: .emojiAndSymbols, key: "Control and Option"),
                "Halo didn't notice the Control and Option keys.",
                "Open System Settings", [.skip]
            ),
            (any(.microphoneNeeded(denied: false)), "Halo can't hear you yet.", "Allow Microphone", [.skip]),
            (any(.microphoneNeeded(denied: true)), "Halo can't hear you yet.", "Open System Settings", [.skip]),
            (any(.waitingForModel(.loading(engine: "Parakeet Ultra"))), "Getting speech ready.", "Skip", []),
            (
                any(.waitingForModel(.engineFailed(engine: "Parakeet Ultra", failure: .couldNotStart))),
                "The speech model needs another try.", "Try Again", [.skip]
            ),
        ]
        for (state, headline, primary, secondary) in cases {
            #expect(state.headline == headline, "\(state.anywherePhase)")
            #expect(state.primaryTitle == primary, "\(state.anywherePhase)")
            #expect(state.secondaryButtons == secondary, "\(state.anywherePhase)")
        }
        #expect(
            any(.ready, globe: .emojiAndSymbols).paragraph
                == "Click into a text field in another app, like Notes or Mail. Hold Fn, speak, and let go. "
                + "Press ⌘V to paste your words.")
        #expect(OnboardingButton.openPracticeNote.title == "Open a Practice Note")
        #expect(OnboardingButton.allowTyping.title == "Allow Typing")
        #expect(any(.listening(app: "Notes", elapsed: 2.4)).paragraph == "Let go when you're done.")
        #expect(any(.writing).paragraph == nil)
        #expect(
            any(.ready, key: "Right Command").paragraph
                == "Click into a text field in another app, like Notes or Mail. Hold Right Command, speak, and let go. "
                + "Press ⌘V to paste your words.")
        #expect(any(.ready, globe: .emojiAndSymbols, key: "Right Command").globeLine == nil)
        #expect(
            any(.typed(app: "Slack", verified: false, hallmark: hallmark)).caption
                == "Slack doesn't let Halo read its text back, so check that your words are there.")
        #expect(any(.typed(app: "Notes", verified: true, hallmark: hallmark)).caption == nil)
    }

    /// The Any app step's accessibility strings: the plate names it "Any app", the controller announces listening,
    /// writing and the insertion, the step announces its messages and waiting states, and the permission row names
    /// Input Monitoring or the Microphone.
    @Test func anywhereAccessibility() {
        let ready = state(.anywhere) { $0.numberedSteps = [.microphone, .typing, .tryIt, .anywhere] }
        #expect(ready.name(of: .anywhere) == "Any app")
        #expect(ready.stepIndexLabel == "Step 4 of 4, Any app")
        #expect(ready.announcement == "Now try it in any app.")
        for phase: AnywherePhase in [
            .listening(app: "Notes", elapsed: 0), .writing,
            .typed(app: "Notes", verified: true, hallmark: nil), .copied(app: "Mail"),
        ] {
            #expect(state(.anywhere) { $0.anywherePhase = phase }.announcement == nil)
        }
        let message = state(.anywhere) { $0.anywherePhase = .message(.secureField) }
        #expect(message.announcement == "That's a password field, so Halo didn't type your words there or keep them.")
        let off = state(.anywhere) { $0.anywherePhase = .hotkeyOff }
        #expect(off.permissionName == "Input Monitoring")
        #expect(off.permissionValue == "Not allowed yet")
        let notNoticed = state(.anywhere) { $0.anywherePhase = .notNoticed }
        #expect(notNoticed.permissionValue == "Not detected yet")
        #expect(notNoticed.permissionStatus == .attention)
        let microphone = state(.anywhere) { $0.anywherePhase = .microphoneNeeded(denied: true) }
        #expect(microphone.permissionName == "Microphone")
        #expect(microphone.permissionValue == "Not allowed")
        // The Any app step names dictation in other apps, not Try it (acceptance 13.2).
        #expect(microphone.paragraph == "To type what you say in other apps, Halo needs the microphone.")
    }

    /// The guide panel's Any app mode mirrors the phase (add-dictation D12, D14).
    @Test func anywherePanel() {
        func panel(_ phase: AnywherePhase) -> AnywherePanelContent? {
            state(.anywhere) { $0.anywherePhase = phase }.anywherePanel
        }
        let hallmark = "on this Mac · Parakeet Ultra · 0.21 s"
        #expect(panel(.ready) == AnywherePanelContent(line: "Now try it in any app."))
        #expect(
            panel(.listening(app: "Notes", elapsed: 3))
                == AnywherePanelContent(line: "Listening in Notes", listening: true))
        #expect(panel(.listening(app: nil, elapsed: 3)) == AnywherePanelContent(line: "Listening", listening: true))
        #expect(panel(.writing) == AnywherePanelContent(line: "Writing"))
        #expect(
            panel(.typed(app: "Notes", verified: true, hallmark: hallmark))
                == AnywherePanelContent(line: "Typed into Notes.", hallmark: hallmark))
        #expect(
            panel(.message(.ownWindow))
                == AnywherePanelContent(
                    line: "That was Halo's own window. Switch to another app, click into a text field, then hold Fn."))
        #expect(panel(.hotkeyOff) == nil)
        #expect(panel(.waitingForModel(.loading(engine: "Parakeet Ultra"))) == nil)
        #expect(state(.tryIt).anywherePanel == nil)
        #expect(AnywherePanelContent.backToHaloTitle == "Back to Halo")
    }

    /// The Microphone step's picker and its lines (add-dictation D12, D14).
    @Test func microphonePickerLines() {
        func granted(_ note: MicrophoneChoice.Note, bluetooth: Bool = false) -> OnboardingViewState {
            state(.microphone) {
                $0.permission = .granted
                $0.bluetoothInput = bluetooth
                $0.microphoneChoice = MicrophoneChoice(
                    devices: [.init(id: "b", name: "MacBook Pro Microphone")],
                    automaticDevice: "MacBook Pro Microphone",
                    note: note)
            }
        }
        #expect(granted(.none).showsMicrophonePicker)
        #expect(granted(.none).bluetoothLine == nil)
        #expect(granted(.none, bluetooth: true).bluetoothLine?.hasPrefix("AirPods and other Bluetooth mics") == true)
        #expect(
            granted(.avoidedBluetooth(device: "AirPods Pro"), bluetooth: false).bluetoothLine
                == "Halo uses the built-in mic while AirPods Pro is connected, so your audio stays at full quality.")
        #expect(
            granted(.missing(device: "Shure MV7")).bluetoothLine
                == "Shure MV7 isn't connected. Halo uses Automatic until it's back.")
        #expect(granted(.none).microphoneChoice.automaticTitle == "Automatic (MacBook Pro Microphone)")
        #expect(state(.microphone) { $0.permission = .granted }.showsMicrophonePicker == false)
        let noDevice = state(.microphone) {
            $0.permission = .granted
            $0.microphonePhase = .noDevice
            $0.microphoneChoice = MicrophoneChoice(devices: [.init(id: "b", name: "MacBook Pro Microphone")])
        }
        #expect(noDevice.showsMicrophonePicker == false)
    }

    /// No shipped string is a TODO, and the trust copy never says "nothing you say leaves" (DESIGN.md).
    @Test func noPlaceholderOrOverPromise() {
        let reasons: [WaitReason] =
            [.notDownloaded, .downloading, .loading(engine: "Parakeet Ultra"), .downloadFailed]
            + WaitReason.Failure.allCases.map { .engineFailed(engine: "Parakeet Ultra", failure: $0) }
        var all: [String] = OnboardingButton.allCases.map(\.title) + reasons.map(\.line)
        all += [TryPhase.tooShortMessage, TryPhase.silenceMessage, TryPhase.failureMessage]
        let phases: [TryPhase] = [
            .microphoneNeeded(denied: false), .microphoneNeeded(denied: true), .noInputDevice, .ready, .writing,
            .listening(level: -20, elapsed: 1, handsFree: true), .waitingForModel(.notDownloaded),
        ]
        let anywhere: [AnywherePhase] = [
            .ready, .listening(app: "Notes", elapsed: 1), .writing,
            .typed(app: "Notes", verified: false, hallmark: "h"),
            .copied(app: "Mail"), .hotkeyOff, .notNoticed, .microphoneNeeded(denied: true),
            .waitingForModel(.downloadFailed),
        ]
        let messages: [AnywhereMessage] = [
            .noTextField, .ownWindow, .secureField, .couldNotType, .appNotAllowed(app: "Microsoft Outlook"), .tooShort,
            .nothingHeard, .transcriptionFailed, .focusChanged, .pausedTooLong, .interrupted, .quitting,
            .microphoneUnavailable, .noEngine,
        ]
        for phase in anywhere + messages.map(AnywherePhase.message) {
            for globe in [GlobeKey.doNothing, .startDictation] {
                let s = state(.anywhere) {
                    $0.anywherePhase = phase
                    $0.globeKey = globe
                }
                all += [s.headline, s.anywherePanel?.line].compactMap { $0 }
                all += [s.paragraph, s.doesLine, s.caption, s.globeLine, s.announcement].compactMap { $0 }
            }
        }
        for protectionOverride in [false, true] {
            for step in OnboardingStep.allCases {
                for permission in PermissionPhase.allCases {
                    for phase in phases {
                        for globe in GlobeKey.allCases {
                            let s = state(step, protectionOverride: protectionOverride) {
                                $0.permission = permission
                                $0.tryPhase = phase
                                $0.globeKey = globe
                            }
                            all += [s.headline, s.stepIndexLabel]
                            all += [s.paragraph, s.doesLine, s.caption, s.globeLine, s.announcement].compactMap { $0 }
                        }
                    }
                }
            }
        }
        for text in all {
            #expect(!text.contains("TODO"))
            #expect(!text.lowercased().contains("nothing you say leaves"))
            #expect(!text.contains("\u{2014}"))
        }
    }
}

@Suite struct DiagnosticsViewStateTests {
    @Test func accessibilityStrings() {
        let typing = DiagnosticsViewState.Row(
            id: "typing", name: "Typing into apps", status: .attention, words: "Clipboard only",
            consequence: "Halo copies your words; you press ⌘V.",
            fix: .init(id: "typing", title: "Open System Settings")
        )
        #expect(typing.accessibilityLabel == "Typing into apps")
        #expect(typing.accessibilityValue == "Clipboard only. Halo copies your words; you press ⌘V.")
        let mic = DiagnosticsViewState.Row(id: "microphone", name: "Microphone", status: .ready, words: "Allowed")
        #expect(mic.accessibilityValue == "Allowed")
        let model = DiagnosticsViewState.Row(
            id: "model.u", name: "Parakeet Ultra", status: .ready, words: "Ready",
            hallmark: "on this Mac · SHA-256 315ba01f")
        #expect(model.accessibilityValue == "Ready, on this Mac · SHA-256 315ba01f")
    }

    @Test func footer() throws {
        var us = Calendar(identifier: .gregorian)
        us.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        us.locale = Locale(identifier: "en_US")
        var gb = us
        gb.locale = Locale(identifier: "en_GB")
        let date = try #require(
            us.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 14, minute: 2, second: 31)))
        let morning = try #require(
            us.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 6, minute: 2, second: 31)))
        let state = DiagnosticsViewState(sections: [], checkedAt: date)
        // The Mac's hour cycle and locale, never a hard-coded 24-hour pattern or a padded 12-hour hour.
        #expect(state.checkedAtText(calendar: us) == "Checked at 2:02:31 PM")
        #expect(state.checkedAtText(calendar: gb) == "Checked at 14:02:31")
        let early = DiagnosticsViewState(sections: [], checkedAt: morning)
        #expect(early.checkedAtText(calendar: us) == "Checked at 6:02:31 AM")
        #expect(early.checkedAtText(calendar: gb) == "Checked at 06:02:31")
        #expect(state.copyReportTitle == "Copy Report")
        // Copy Report confirms on its own button (QA DIAG-9).
        #expect(DiagnosticsViewState(sections: [], checkedAt: date, copied: true).copyReportTitle == "Copied")
        #expect(DiagnosticsViewState.sectionTitles == ["Permissions", "Keyboard", "Models and speech", "System"])
    }
}
