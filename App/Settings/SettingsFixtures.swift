#if DEBUG
    import AppKit
    import Foundation
    import HaloCore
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

        static func window(
            _ inputs: SettingsInputs, shortcuts: ShortcutLookup = defaultShortcuts, startsAtBottom: Bool = false,
            loginItem: GeneralSettingsViewState.LoginItem = .enabled, privacy: PrivacySettingsViewState? = nil,
            advanced: AdvancedSettingsViewState = AdvancedSettingsViewState(),
            meetings: MeetingsSettingsViewState = meetingsState(installed: false)
        ) -> NSWindow {
            let dictation = DictationSettingsView(
                state: SettingsInputs.makeState(inputs, locale: Locale(identifier: "en_US")),
                actions: DictationSettingsActions(),
                recorder: { shortcut in
                    let action = ShortcutAction(rawValue: shortcut.rawValue) ?? .toggleDictation
                    return AnyView(FixtureRecorder(text: SettingsInputs.shortcutText(action, lookup: shortcuts)))
                })
            let general = GeneralSettingsView(
                state: GeneralSettingsViewState(loginItem: loginItem), actions: GeneralSettingsActions())
            let alwaysOn = AlwaysOnSettingsView(
                state: AlwaysOnSettingsViewState(audioRetention: AlwaysOnAudioRetention.oneDay.rawValue),
                actions: AlwaysOnSettingsActions())
            let meetingsPane = MeetingsSettingsView(
                state: meetings, actions: MeetingsSettingsActions(),
                recorder: {
                    AnyView(FixtureRecorder(text: SettingsInputs.shortcutText(.recordMeeting, lookup: shortcuts)))
                })
            let models = ModelsSettingsView(state: modelsState, actions: ModelsSettingsActions())
            let privacy = PrivacySettingsView(state: privacy ?? privacyState, actions: PrivacySettingsActions())
            let advanced = AdvancedSettingsView(state: advanced, actions: AdvancedSettingsActions())
            let about = AboutSettingsView(state: aboutState, actions: AboutSettingsActions())
            let window = SettingsWindowController.makeWindow(tabs: [
                .init(label: "General", symbol: "gearshape", view: AnyView(general)),
                .init(label: "Dictation", symbol: "mic", view: AnyView(dictation)),
                .init(label: "Meetings", symbol: "video", view: AnyView(meetingsPane)),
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

        /// The window on its General tab.
        static func generalWindow() -> NSWindow { paneWindow(0) }

        /// Settings › Meetings scrolled to its model ledger, with the silence footnote above it.
        static func meetingsWindow(installed: Bool) -> NSWindow {
            let window = SettingsFixtures.window(
                dictation, startsAtBottom: true, meetings: meetingsState(installed: installed))
            (window.contentViewController as? NSTabViewController)?.selectedTabViewItemIndex = 2
            return window
        }

        static func alwaysOnWindow() -> NSWindow { paneWindow(3) }
        static func modelsWindow() -> NSWindow { paneWindow(4) }
        static func privacyWindow() -> NSWindow { paneWindow(5) }
        static func advancedWindow() -> NSWindow { paneWindow(6) }
        static func aboutWindow() -> NSWindow { paneWindow(7) }

        /// Settings › Meetings on a fresh defaults suite: the three switches on, Meeting audio and Calendar not set
        /// up, and the two meeting models missing or installed (add-meeting-capture D17).
        static func meetingsState(installed: Bool) -> MeetingsSettingsViewState {
            let name = "halo-meetings-fixture"
            let defaults = UserDefaults(suiteName: name)!
            defaults.removePersistentDomain(forName: name)
            let settings = MeetingSettings(defaults: defaults)
            let models = ModelRegistry.meetings.map { spec in
                MeetingModelRows.row(spec, readiness: installed ? .ready(URL(filePath: "/")) : .missing)
            }
            return MeetingsPaneBuilder.state(settings: settings, calendar: .notDetermined, models: models)
        }

        /// Privacy with a shorter dictation window chosen: 7 days, audio for 24 hours (add-dictation-history D5).
        static func privacyHistoryWindow() -> NSWindow {
            var state = privacyState
            state.history = PrivacySettingsViewState.History(
                keep: DictationKeep.sevenDays.rawValue, audio: DictationAudioKeep.oneDay.rawValue,
                audioChoices: DictationKeep.sevenDays.audioChoices.map(\.rawValue))
            return paneWindow(5, privacy: state)
        }

        /// Privacy scrolled to its Meetings rows with Keep meeting audio at 7 days; with `shortening`, the question that
        /// a shorter window asks before it erases audio (add-meeting-capture D17).
        static func privacyMeetingsWindow(shortening: Bool) -> NSWindow {
            var state = privacyState
            state.meetings = PrivacySettingsViewState.Meetings(
                keepAudio: MeetingAudioRetention.sevenDays.rawValue,
                confirmation: shortening
                    ? PrivacySettingsViewState.shortenMeetingAudio(
                        count: 3, window: MeetingAudioRetention.sevenDays.title) : nil)
            let window = SettingsFixtures.window(dictation, startsAtBottom: !shortening, privacy: state)
            (window.contentViewController as? NSTabViewController)?.selectedTabViewItemIndex = 5
            return window
        }

        /// Advanced with "Show how much Halo changed" turned off (add-dictation-history D6).
        static func advancedFinenessWindow() -> NSWindow {
            paneWindow(6, advanced: AdvancedSettingsViewState(showFineness: false))
        }

        private static func paneWindow(
            _ index: Int, privacy: PrivacySettingsViewState? = nil,
            advanced: AdvancedSettingsViewState = AdvancedSettingsViewState(),
            meetings: MeetingsSettingsViewState = meetingsState(installed: false)
        ) -> NSWindow {
            let window = SettingsFixtures.window(dictation, privacy: privacy, advanced: advanced, meetings: meetings)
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
            .recordMeeting: MenuKeyEquivalent(keyEquivalent: "r", modifierMask: [.option, .command]),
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
            engines: [.ultra: .ready, .parakeetV2: .notInstalled], appleLanguages: [.en, .de, .fr, .es, .it, .pt])

        // MARK: Inputs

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
                backgroundDelivery: .seen, speech: readySpeech, level: -24)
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
                backgroundDelivery: .seen, speech: readySpeech, level: -18)
        }

        /// Every Status row that can show together: Input Monitoring off on 27.3, Microphone not allowed, chosen apps
        /// only, the clipboard asked about, Secure Input held by 1Password; the Globe key on Emoji & Symbols.
        static var dictationAttention: SettingsInputs {
            var report = OnboardingFixtures.report(
                major: 27, minor: 3, microphone: .denied, trusted: true, allApps: false, fnUsage: 2)
            report.clipboard = .ask
            report.secureInput = true
            report.secureInputApp = "1Password"
            return SettingsInputs(
                settings: settings(), report: report, environment: environment, listener: .off, speech: readySpeech)
        }

        /// Scrolled to the end: Polish (beta) and AirPods as the default input, so Automatic uses the built-in mic.
        static var dictationLower: SettingsInputs {
            let settings = settings { $0.language = .pl }
            let environment = InputEnvironment(
                defaultInput: airPods, devices: [macBook, shure, airPods, krisp], lidClosed: false)
            return SettingsInputs(
                settings: settings, report: OnboardingFixtures.granted, environment: environment,
                backgroundDelivery: .seen, speech: readySpeech, level: -30)
        }

        /// German with Parakeet Ultra not downloaded and Apple's German model absent: the line with Download Models.
        static var dictationLanguageMissing: SettingsInputs {
            let settings = settings { $0.language = .de }
            return SettingsInputs(
                settings: settings, report: OnboardingFixtures.granted, environment: environment,
                backgroundDelivery: .seen,
                speech: SpeechServiceStatus(
                    engines: [.ultra: .notInstalled, .parakeetV2: .notInstalled], appleLanguages: [.en]),
                level: -24)
        }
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
