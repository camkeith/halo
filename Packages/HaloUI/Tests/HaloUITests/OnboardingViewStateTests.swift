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
            (state(.typing, protectionOverride: true), "Let Halo type for you.", "Open System Settings"),
            (state(.typing) { $0.permission = .granted }, "Halo can type into every app.", "Continue"),
            (
                state(.typing, protectionOverride: true) { $0.permission = .chosenAppsOnly },
                "Halo can type into the apps you chose.", "Allow All Apps"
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
                state(.tryIt) { $0.tryPhase = .waitingForModel(.engineFailed) }, "Hold Fn and say hello.",
                "Try Again"
            ),
            (
                state(.tryIt) { $0.tryPhase = .waitingForModel(.downloadFailed) }, "Hold Fn and say hello.",
                "Try Again"
            ),
            (
                state(.tryIt) {
                    $0.tryPhase = .waitingForModel(.notDownloaded)
                    $0.ledger = [
                        LedgerRow(id: "u", name: "Parakeet Ultra", phase: .notDownloaded(totalBytes: 632_200_000)),
                        LedgerRow(id: "s", name: "S1-mini", phase: .notDownloaded(totalBytes: 468_000_000)),
                    ]
                }, "Hold Fn and say hello.", "Download Models (1.1 GB)"
            ),
            (
                state(.tryIt) { $0.tryPhase = .waitingForModel(.downloading) }, "Hold Fn and say hello.",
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
            state(.welcome).doesLine
                == "Get Started downloads Halo's speech and writing models (1.1 GB, once) from Hugging Face. Setup "
                + "continues while they download."
        )
        #expect(state(.welcome).secondaryButtons.map(\.title) == ["Download Later"])
        #expect(
            state(.microphone).doesLine
                == "Halo listens only when you ask it to: while you hold its key, test it here, or record a meeting. "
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
        // 27.3: one explanation, the trust line, and the All apps choice as the caption; the numbered path holds
        // the clicks, and the blue indicator note waits for the grant.
        let protection = state(.typing, protectionOverride: true)
        #expect(
            protection.paragraph
                == "Halo types your words into the app you're using. macOS calls this permission System & App "
                + "Protection Override."
        )
        #expect(
            protection.doesLine
                == "Halo uses it to type and to read the text next to your cursor. It never records your screen or "
                + "what you type."
        )
        #expect(
            protection.caption
                == "Choose All apps. With Choose Apps, Halo types only into the apps you pick and copies everywhere "
                + "else."
        )
        #expect(state(.typing).caption == "Without it, Halo copies your words and you press ⌘V.")
        let blueIndicator = "While Halo types, macOS shows a blue indicator in the menu bar. That's expected."
        #expect(state(.typing, protectionOverride: true) { $0.permission = .chosenAppsOnly }.caption == blueIndicator)
        #expect(state(.typing, protectionOverride: true) { $0.permission = .granted }.caption == blueIndicator)
        #expect(state(.typing) { $0.permission = .granted }.caption == nil)
        #expect(
            state(.typing, protectionOverride: true) { $0.permission = .chosenAppsOnly }.secondaryButtons
                == [.keepChosenApps]
        )
        #expect(
            state(.hotkey) { $0.permission = .stale }.doesLine
                == "Already turned it on? macOS applies it after Halo reopens."
        )
        #expect(state(.hotkey) { $0.permission = .stale }.inlineButton == .openSystemSettings)
        #expect(state(.typing).secondaryButtons == [.notNow])
        #expect(state(.typing) { $0.permission = .stale }.secondaryButtons == [.notNow])
        #expect(state(.tryIt).secondaryButtons == [.skip])
        #expect(
            state(.tryIt) { $0.tryPhase = .waitingForModel(.downloading) }.paragraph
                == "Waiting for the speech model to finish downloading."
        )
        #expect(
            state(.tryIt) { $0.tryPhase = .waitingForModel(.notDownloaded) }.paragraph
                == "The speech model isn't downloaded yet. Download Models gets it from Hugging Face."
        )
        #expect(
            state(.tryIt) { $0.tryPhase = .waitingForModel(.downloadFailed) }.paragraph
                == "The speech model didn't download. Try Again starts the download again."
        )
        #expect(
            state(.tryIt) { $0.tryPhase = .waitingForModel(.loading) }.paragraph
                == "Parakeet Ultra is starting on this Mac. The first start takes up to a minute."
        )
        #expect(state(.tryIt) { $0.tryPhase = .result(text: "a", hallmark: "h", caption: nil) }.paragraph == nil)
    }

    @Test func globeHeadlineSwitch() {
        #expect(state(.tryIt) { $0.globeKey = .doNothing }.headline == "Hold Fn and say hello.")
        #expect(state(.tryIt) { $0.globeKey = .doNothing }.globeLine == nil)
        for key in GlobeKey.allCases where key != .doNothing {
            #expect(state(.tryIt) { $0.globeKey = key }.headline == "Hold Control and Option and say hello.")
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
            silent.paragraph == "The meter hasn't moved. Check the input in Sound Settings, then say something.")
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

    /// One ledger download control after Download Later, none on Welcome.
    @Test func ledgerDownloadTitle() {
        let rows = [
            LedgerRow(id: "u", name: "Parakeet Ultra", phase: .notDownloaded(totalBytes: 632_200_000)),
            LedgerRow(id: "s", name: "S1-mini", phase: .notDownloaded(totalBytes: 468_000_000)),
        ]
        #expect(state(.welcome) { $0.ledger = rows }.ledgerDownloadTitle == nil)
        #expect(state(.microphone) { $0.ledger = rows }.ledgerDownloadTitle == "Download Models (1.1 GB)")
        #expect(
            state(.microphone) { $0.ledger = [rows[0]] }.ledgerDownloadTitle == "Download Model (632.2 MB)")
        // On Try it the download is the primary, so the ledger does not repeat it.
        #expect(
            state(.tryIt) {
                $0.ledger = rows
                $0.tryPhase = .waitingForModel(.notDownloaded)
            }.ledgerDownloadTitle == nil)
        let queued = rows.map { LedgerRow(id: $0.id, name: $0.name, phase: .queued(totalBytes: 1)) }
        #expect(state(.microphone) { $0.ledger = queued }.ledgerDownloadTitle == nil)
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

    /// The value `LevelMeterView` gives VoiceOver (it throttles updates to twice a second itself).
    @Test func meterAccessibilityValue() {
        #expect(LevelMeterView.accessibilityValue(for: -18.4) == "-20 dB")
        #expect(LevelMeterView.accessibilityValue(for: -42.6) == "-45 dB")
        #expect(LevelMeterView.accessibilityValue(for: -0.2) == "0 dB")
        #expect(LevelMeterView.accessibilityValue(for: -61) == "Below -60 dB")
    }

    @Test func tryItFormats() {
        #expect(TryPhase.hallmark(engine: "Parakeet Ultra", seconds: 0.05) == "on this Mac · Parakeet Ultra · 0.05 s")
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
        #expect(LedgerRow(id: "u", name: "U", phase: .loading).statusText == "loading")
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

    /// No shipped string is a TODO, and the trust copy never says "nothing you say leaves" (DESIGN.md).
    @Test func noPlaceholderOrOverPromise() {
        var all: [String] = OnboardingButton.allCases.map(\.title) + WaitReason.allCases.map(\.line)
        all += [TryPhase.tooShortMessage, TryPhase.silenceMessage, TryPhase.failureMessage]
        let phases: [TryPhase] = [
            .microphoneNeeded(denied: false), .microphoneNeeded(denied: true), .noInputDevice, .ready, .writing,
            .listening(level: -20, elapsed: 1, handsFree: true), .waitingForModel(.notDownloaded),
        ]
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
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let date = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 14, minute: 2, second: 31)))
        let state = DiagnosticsViewState(sections: [], checkedAt: date)
        #expect(state.checkedAtText == "Checked at 14:02:31")
        #expect(state.copyReportTitle == "Copy Report")
        #expect(DiagnosticsViewState.sectionTitles == ["Permissions", "Keyboard", "Models and speech", "System"])
    }
}
