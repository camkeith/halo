#if DEBUG
    import AppKit
    import Foundation
    import HaloCore
    import HaloModels
    import HaloPlatform
    import HaloUI
    import SwiftUI

    /// Fixed Settings windows for `make snapshots` and the window tests (add-dictation design.md D17): each comes from
    /// fixed `SettingsInputs` passed through the real state mapping, with no-op actions and a recorder that shows the
    /// fixed chord as text (the live recorder reads `UserDefaults.standard`, D4). Nothing live runs. Fixed content only,
    /// never user data.
    @MainActor
    enum SettingsFixtures {
        // MARK: Windows

        /// `scrollsTo` names a section id the Dictation pane scrolls to the top of once its rows are measured (the
        /// Cleanup section, add-dictation-cleanup D10).
        static func window(
            _ inputs: SettingsInputs, shortcuts: ShortcutLookup = defaultShortcuts, startsAtBottom: Bool = false,
            scrollsTo: String? = nil, loginItem: GeneralSettingsViewState.LoginItem = .enabled,
            general: GeneralSettingsViewState? = nil, privacy: PrivacySettingsViewState? = nil,
            advanced: AdvancedSettingsViewState = AdvancedSettingsViewState()
        ) -> NSWindow {
            let dictation = DictationSettingsView(
                state: SettingsInputs.makeState(inputs, locale: Locale(identifier: "en_US")),
                actions: DictationSettingsActions(),
                recorder: { shortcut in
                    let action = ShortcutAction(rawValue: shortcut.rawValue) ?? .toggleDictation
                    return AnyView(FixtureRecorder(text: SettingsInputs.shortcutText(action, lookup: shortcuts)))
                },
                appIcon: SettingsInputs.appIcon, scrollTarget: scrollsTo)
            let general = GeneralSettingsView(
                state: general ?? GeneralSettingsViewState(loginItem: loginItem), actions: GeneralSettingsActions())
            let alwaysOn = AlwaysOnSettingsView(
                state: AlwaysOnSettingsViewState(audioRetention: AlwaysOnAudioRetention.oneDay.rawValue),
                actions: AlwaysOnSettingsActions())
            let models = ModelsSettingsView(state: modelsState, actions: ModelsSettingsActions())
            let privacy = PrivacySettingsView(state: privacy ?? privacyState, actions: PrivacySettingsActions())
            let advanced = AdvancedSettingsView(state: advanced, actions: AdvancedSettingsActions())
            let about = AboutSettingsView(state: aboutState, actions: AboutSettingsActions())
            let window = SettingsWindowController.makeWindow(tabs: [
                .init(label: "General", symbol: "gearshape", view: AnyView(general)),
                .init(label: "Dictation", symbol: "mic", view: AnyView(dictation)),
                .init(label: "Always-on", symbol: "waveform", view: AnyView(alwaysOn)),
                .init(label: "Models", symbol: "square.stack.3d.up", view: AnyView(models)),
                .init(label: "Privacy", symbol: "hand.raised", view: AnyView(privacy)),
                .init(label: "Advanced", symbol: "slider.horizontal.3", view: AnyView(advanced)),
                .init(label: "About", symbol: "info.circle", view: AnyView(about)),
            ])
            if startsAtBottom { scrollToEnd(window) }
            return window
        }

        /// Scrolls the form to its end once SwiftUI has measured every row (the snapshot settles for 1.5 s), because
        /// a grouped form's estimated row heights stop a bottom scroll anchor short of the last footer.
        private static func scrollToEnd(_ window: NSWindow) {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(600))
                guard let content = window.contentView, let scroll = firstScrollView(in: content),
                    let document = scroll.documentView
                else { return }
                let clip = scroll.contentView
                let y = document.frame.height - clip.bounds.height + scroll.contentInsets.bottom
                clip.scroll(to: NSPoint(x: clip.bounds.minX, y: max(y, clip.bounds.minY)))
                scroll.reflectScrolledClipView(clip)
            }
        }

        private static func firstScrollView(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            return view.subviews.lazy.compactMap { firstScrollView(in: $0) }.first
        }

        /// A Cleanup state scrolled to the Cleanup section, or with `list` to "Keep my wording in" (D10).
        static func cleanupWindow(_ inputs: SettingsInputs, list: Bool = false) -> NSWindow {
            window(inputs, scrollsTo: list ? CleanupRowsState.appsSectionID : CleanupRowsState.sectionID)
        }

        /// The window on its General tab.
        static func generalWindow() -> NSWindow { paneWindow(0) }

        /// General with the Notices rows changed from their defaults, or with Halo's menu bar icon behind the camera
        /// (improve-notch-island D7, D20).
        static func generalNoticesWindow(iconHidden: Bool = false) -> NSWindow {
            let notices = GeneralSettingsViewState.Notices(
                showAttention: true, showBackground: false, keep: .longer, announceListening: .always)
            let general = GeneralSettingsViewState(
                loginItem: .enabled, menuBarIconHidden: iconHidden,
                notices: iconHidden ? GeneralSettingsViewState.Notices() : notices)
            // The hidden-icon line is in the Menu bar section at the pane's end.
            let window = SettingsFixtures.window(dictation, startsAtBottom: iconHidden, general: general)
            (window.contentViewController as? NSTabViewController)?.selectedTabViewItemIndex = 0
            return window
        }

        /// Dictation scrolled to the Notch rows, with the two notch chords bound (D20). `historyOn` false is
        /// Privacy keeping no dictations, which disables Show recent dictations.
        static func notchWindow(historyOn: Bool = true) -> NSWindow {
            window(notchInputs(historyOn: historyOn), shortcuts: notchShortcuts, startsAtBottom: true)
        }

        /// Dictation scrolled to the four notch shortcut rows (D20).
        static func notchShortcutsWindow() -> NSWindow {
            window(
                notchInputs(historyOn: true), shortcuts: notchShortcuts,
                scrollsTo: DictationSettingsViewState.Shortcut.showHaloControls.id)
        }

        static func alwaysOnWindow() -> NSWindow { paneWindow(2) }
        static func modelsWindow() -> NSWindow { paneWindow(3) }
        static func privacyWindow() -> NSWindow { paneWindow(4) }
        static func advancedWindow() -> NSWindow { paneWindow(5) }
        static func aboutWindow() -> NSWindow { paneWindow(6) }

        /// Privacy with a shorter dictation window chosen: 7 days, audio for 24 hours (add-dictation-history D5).
        static func privacyHistoryWindow() -> NSWindow {
            var state = privacyState
            state.history = PrivacySettingsViewState.History(
                keep: DictationKeep.sevenDays.rawValue, audio: DictationAudioKeep.oneDay.rawValue,
                audioChoices: DictationKeep.sevenDays.audioChoices.map(\.rawValue))
            return paneWindow(4, privacy: state)
        }

        /// Advanced with "Show how much Halo changed" turned off (add-dictation-history D6).
        static func advancedFinenessWindow() -> NSWindow {
            paneWindow(5, advanced: AdvancedSettingsViewState(showFineness: false))
        }

        private static func paneWindow(
            _ index: Int, privacy: PrivacySettingsViewState? = nil,
            advanced: AdvancedSettingsViewState = AdvancedSettingsViewState()
        ) -> NSWindow {
            let window = SettingsFixtures.window(dictation, privacy: privacy, advanced: advanced)
            (window.contentViewController as? NSTabViewController)?.selectedTabViewItemIndex = index
            return window
        }

        static var modelsState: ModelsSettingsViewState {
            func model(
                _ spec: ModelSpec, kind: ModelsSettingsInput.Kind, role: String, required: String?, inUse: Bool,
                phase: ModelsSettingsInput.Phase, checked: Bool = true
            ) -> ModelsSettingsInput.Model {
                ModelsSettingsInput.Model(
                    id: spec.id, name: spec.displayName, kind: kind, role: role, bytes: spec.totalBytes,
                    revision: spec.revision, hallmark: LedgerRow.hallmark(for: spec), requiredReason: required,
                    inUse: inUse, phase: phase, checked: checked)
            }
            return ModelsSettingsViewState.make(
                ModelsSettingsInput(
                    chip: "Apple M4 Max", memoryBytes: 51_539_607_552, freeBytes: 120_400_000_000,
                    choice: .automatic, pinApplied: false, languageName: "English", languageIsEnglish: true,
                    routedName: "Parakeet Ultra", appleLanguageNames: ["English", "French", "German"],
                    models: [
                        model(
                            ModelRegistry.parakeetUltra, kind: .speech, role: "Dictation",
                            required: "Halo needs Parakeet Ultra to dictate.", inUse: true, phase: .ready),
                        model(
                            ModelRegistry.parakeetV2, kind: .speech, role: "English fallback", required: nil,
                            inUse: false, phase: .missing, checked: false),
                        model(
                            ModelRegistry.s1MiniQ4KM, kind: .cleanup, role: "Cleanup",
                            required: "Halo keeps S1-mini for cleanup.", inUse: false, phase: .ready),
                    ]))
        }

        static var privacyState: PrivacySettingsViewState {
            PrivacyPaneBuilder.state(OnboardingFixtures.granted)
        }

        static var aboutState: AboutSettingsViewState {
            AboutPaneBuilder.state(version: "0.1.0", build: "1")
        }

        // MARK: Shortcuts

        static let defaultShortcuts = ShortcutLookup.fixed(menuKeys: [
            .pauseDictation: MenuKeyEquivalent(keyEquivalent: " ", modifierMask: [.control, .shift]),
            .pasteLastTranscript: MenuKeyEquivalent(keyEquivalent: "v", modifierMask: [.control, .command]),
            .copyLastTranscript: MenuKeyEquivalent(keyEquivalent: "c", modifierMask: [.control, .command]),
        ])

        /// The defaults with Show Halo Controls (⌃⇧⌘N) and Hide While Presenting (⌃⇧⌘H) bound, as they ship.
        static let notchShortcuts = ShortcutLookup.fixed(menuKeys: [
            .pauseDictation: MenuKeyEquivalent(keyEquivalent: " ", modifierMask: [.control, .shift]),
            .pasteLastTranscript: MenuKeyEquivalent(keyEquivalent: "v", modifierMask: [.control, .command]),
            .copyLastTranscript: MenuKeyEquivalent(keyEquivalent: "c", modifierMask: [.control, .command]),
            .showHaloControls: MenuKeyEquivalent(keyEquivalent: "n", modifierMask: [.control, .shift, .command]),
            .hideWhilePresenting: MenuKeyEquivalent(keyEquivalent: "h", modifierMask: [.control, .shift, .command]),
        ])

        static let customShortcuts = ShortcutLookup.fixed(menuKeys: [
            .toggleDictation: MenuKeyEquivalent(keyEquivalent: "d", modifierMask: [.control, .option]),
            .pauseDictation: MenuKeyEquivalent(keyEquivalent: " ", modifierMask: [.control, .shift]),
            .pasteLastTranscript: MenuKeyEquivalent(keyEquivalent: "v", modifierMask: [.control, .option]),
            .copyLastTranscript: MenuKeyEquivalent(keyEquivalent: "c", modifierMask: [.control, .command]),
        ])

        // MARK: Devices

        static let macBook = InputDevice(
            name: "MacBook Pro Microphone", uid: "BuiltInMicrophoneDevice", transport: .builtIn)
        static let shure = InputDevice(name: "Shure MV7", uid: "AppleUSBAudioEngine:Shure:MV7", transport: .wired)
        static let airPods = InputDevice(name: "AirPods Pro", uid: "AirPodsPro:input", transport: .bluetooth)
        static let krisp = InputDevice(name: "Krisp Microphone", uid: "KrispMicrophone", transport: .virtual)

        static let environment = InputEnvironment(
            defaultInput: macBook, devices: [macBook, shure, airPods, krisp], lidClosed: false)

        static let readySpeech = SpeechServiceStatus(
            engines: [.ultra: .ready, .parakeetV2: .notInstalled], appleLanguages: [.en, .de, .fr, .es, .it, .pt],
            cleanup: .ready)

        // MARK: Apps

        /// The installed apps the fixtures see: Terminal, two code editors and Notes, at their usual paths, so the
        /// rows show their real icons on a Mac that has them.
        static let apps = AppLookup.fixed([
            InstalledApp(
                id: "com.apple.Terminal", name: "Terminal", path: "/System/Applications/Utilities/Terminal.app"),
            InstalledApp(id: "com.apple.dt.Xcode", name: "Xcode", path: "/Applications/Xcode.app"),
            InstalledApp(id: "com.todesktop.230313mzl4w4u92", name: "Cursor", path: "/Applications/Cursor.app"),
            InstalledApp(id: "com.apple.Notes", name: "Notes", path: "/System/Applications/Notes.app"),
        ])

        static let s1Ready = ModelReadiness.ready(URL(filePath: "/private/var/empty"))

        // MARK: Inputs

        /// Cleanup settings over a throwaway suite, so fixtures never touch the app's defaults.
        static func cleanup(_ change: (CleanupSettings) -> Void = { _ in }) -> CleanupSettings {
            let suite = "io.github.camkeith.halo.fixtures.cleanup"
            let defaults = UserDefaults(suiteName: suite) ?? .standard
            defaults.removePersistentDomain(forName: suite)
            let cleanup = CleanupSettings(defaults: defaults)
            change(cleanup)
            defaults.removePersistentDomain(forName: suite)
            return cleanup
        }

        /// A settings store over a throwaway suite, so fixtures never touch the app's defaults.
        static func settings(_ change: (DictationSettings) -> Void = { _ in }) -> DictationSettings {
            let suite = "io.github.camkeith.halo.fixtures.settings"
            let defaults = UserDefaults(suiteName: suite) ?? .standard
            defaults.removePersistentDomain(forName: suite)
            let settings = DictationSettings(defaults: defaults, globe: { .doNothing })
            change(settings)
            defaults.removePersistentDomain(forName: suite)
            return settings
        }

        /// Everything granted on macOS 26.1, Fn, English, Automatic on the built-in microphone, the meter at -24 dBFS.
        static var dictation: SettingsInputs {
            SettingsInputs(
                settings: settings(), report: OnboardingFixtures.granted, environment: environment,
                backgroundDelivery: .seen, speech: readySpeech, level: -24, apps: apps, cleanupModel: s1Ready)
        }

        /// Everything granted, with the notch chords bound and the recent dictations shelf turned on.
        static func notchInputs(historyOn: Bool) -> SettingsInputs {
            SettingsInputs(
                settings: settings { $0.showRecentDictations = true }, report: OnboardingFixtures.granted,
                environment: environment, backgroundDelivery: .seen, speech: readySpeech, level: -24, apps: apps,
                cleanupModel: s1Ready, historyOn: historyOn, shortcuts: notchShortcuts)
        }

        /// Right Command tapped, Control and Option on, German, the Shure microphone, recorded chords.
        static var dictationCustom: SettingsInputs {
            let settings = settings {
                $0.key = .rightCommand
                $0.keyBehavior = .tap
                $0.controlOption = true
                $0.language = .de
                $0.microphone = .device(uid: shure.uid)
                $0.microphoneName = shure.name
            }
            return SettingsInputs(
                settings: settings, report: OnboardingFixtures.granted, environment: environment,
                backgroundDelivery: .seen, speech: readySpeech, level: -18, apps: apps, cleanupModel: s1Ready)
        }

        /// Every Status row that can show together: Input Monitoring off on 27.3, Microphone not allowed, chosen apps
        /// only, the clipboard asked about, Secure Input held by 1Password; the Globe key on Emoji & Symbols.
        static var dictationAttention: SettingsInputs {
            var report = OnboardingFixtures.report(
                major: 27, minor: 3, microphone: .denied, trusted: true, allApps: false, fnUsage: 2)
            report.clipboard = .ask
            report.secureInput = true
            report.secureInputApp = "1Password"
            var speech = readySpeech
            speech.cleanup = .failed(description: "fixture")
            return SettingsInputs(
                settings: settings(), report: report, environment: environment, listener: .off, speech: speech,
                apps: apps, cleanupModel: s1Ready, lowPower: true)
        }

        /// Scrolled to the end: Polish (beta) and AirPods as the default input, so Automatic uses the built-in mic.
        static var dictationLower: SettingsInputs {
            let settings = settings { $0.language = .pl }
            let environment = InputEnvironment(
                defaultInput: airPods, devices: [macBook, shure, airPods, krisp], lidClosed: false)
            return SettingsInputs(
                settings: settings, report: OnboardingFixtures.granted, environment: environment,
                backgroundDelivery: .seen, speech: readySpeech, level: -30, apps: apps, cleanupModel: s1Ready)
        }

        /// German with Parakeet Ultra not downloaded and Apple's German model absent: the line with Download Models.
        static var dictationLanguageMissing: SettingsInputs {
            let settings = settings { $0.language = .de }
            return SettingsInputs(
                settings: settings, report: OnboardingFixtures.granted, environment: environment,
                backgroundDelivery: .seen,
                speech: SpeechServiceStatus(
                    engines: [.ultra: .notInstalled, .parakeetV2: .notInstalled], appleLanguages: [.en]),
                level: -24, apps: apps, cleanupModel: .missing)
        }

        // MARK: Cleanup (add-dictation-cleanup D10)

        /// The Cleanup states, each scrolled to the Cleanup section: English, everything granted, S1-mini ready.
        static func cleanupInputs(
            cleanup: CleanupSettings = cleanup(), model: ModelReadiness? = s1Ready,
            service: SpeechEngineState = .ready, language: DictationLanguage = .en, lowPower: Bool = false
        ) -> SettingsInputs {
            var speech = readySpeech
            speech.cleanup = service
            return SettingsInputs(
                settings: settings { $0.language = language }, report: OnboardingFixtures.granted,
                environment: environment, backgroundDelivery: .seen, speech: speech, level: -24,
                cleanup: cleanup, apps: apps, cleanupModel: model, lowPower: lowPower)
        }

        static var cleanupDefaults: SettingsInputs { cleanupInputs() }
        static var cleanupOff: SettingsInputs { cleanupInputs(cleanup: cleanup { $0.enabled = false }) }
        static var cleanupNotDownloaded: SettingsInputs { cleanupInputs(model: .missing, service: .notInstalled) }
        /// 42% of the 484,219,808-byte model.
        static var cleanupDownloading: SettingsInputs {
            cleanupInputs(
                model: .downloading(completedBytes: 203_372_320, totalBytes: 484_219_808), service: .notInstalled)
        }
        static var cleanupFailed: SettingsInputs { cleanupInputs(service: .failed(description: "fixture")) }
        static var cleanupLanguage: SettingsInputs { cleanupInputs(language: .de) }
        /// Notes added, Xcode removed; Terminal stays a fixed row.
        static var cleanupCustomList: SettingsInputs {
            cleanupInputs(
                cleanup: cleanup {
                    $0.add("com.apple.Notes")
                    $0.remove("com.apple.dt.Xcode")
                    $0.style = .casual
                })
        }
        static var cleanupLowPower: SettingsInputs { cleanupInputs(lowPower: true) }
    }

    /// The fixtures' stand-in for the shortcut recorder: the fixed chord in a recorder-shaped field.
    private struct FixtureRecorder: View {
        let text: String?

        var body: some View {
            Text(text ?? "Record Shortcut")
                .haloTextStyle(HaloTokens.Typography.body)
                .foregroundStyle((text == nil ? HaloTokens.Color.ink3 : HaloTokens.Color.ink).color)
                .frame(width: 130, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: HaloTokens.Radius.md).fill(HaloTokens.Color.surface.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: HaloTokens.Radius.md)
                        .strokeBorder(HaloTokens.Color.rule.color, lineWidth: 1))
        }
    }
#endif
