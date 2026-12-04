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
            loginItem: GeneralSettingsViewState.LoginItem = .enabled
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
            let window = SettingsWindowController.makeWindow(general: general, dictation: dictation)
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
        static func generalWindow() -> NSWindow {
            let window = SettingsFixtures.window(dictation)
            (window.contentViewController as? NSTabViewController)?.selectedTabViewItemIndex = 0
            return window
        }

        // MARK: Shortcuts

        static let defaultShortcuts = ShortcutLookup.fixed(menuKeys: [
            .pauseDictation: MenuKeyEquivalent(keyEquivalent: " ", modifierMask: [.control, .shift]),
            .pasteLastTranscript: MenuKeyEquivalent(keyEquivalent: "v", modifierMask: [.control, .command]),
            .copyLastTranscript: MenuKeyEquivalent(keyEquivalent: "c", modifierMask: [.control, .command]),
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
