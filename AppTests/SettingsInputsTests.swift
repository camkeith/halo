import AppKit
import Foundation
import HaloCore
import HaloData
import HaloModels
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// The Dictation pane's state from fixed inputs (add-dictation design.md D11, D14): the copy per state, the language
/// list and availability, the device list and its lines, and the chords from a fixed `ShortcutLookup`. No test reads
/// the real defaults, devices or KeyboardShortcuts.
@Suite @MainActor struct SettingsInputsTests {
    private static let locale = Locale(identifier: "en_US")

    private static let macBook = SettingsFixtures.macBook
    private static let shure = SettingsFixtures.shure
    private static let airPods = SettingsFixtures.airPods
    private static let krisp = SettingsFixtures.krisp

    private static func inputs(
        report: HealthReport = OnboardingFixtures.granted,
        environment: InputEnvironment = SettingsFixtures.environment,
        speech: SpeechServiceStatus? = SettingsFixtures.readySpeech,
        _ change: (DictationSettings) -> Void = { _ in }
    ) -> SettingsInputs {
        SettingsInputs(
            settings: SettingsFixtures.settings(change), report: report, environment: environment,
            backgroundDelivery: .seen, speech: speech, apps: SettingsFixtures.apps)
    }

    private static func state(_ inputs: SettingsInputs) -> DictationSettingsViewState {
        SettingsInputs.makeState(inputs, locale: locale)
    }

    // MARK: Personalization (add-personalization D16)

    @Test func learningSwitchesReachTheState() {
        let defaults = UserDefaults(suiteName: "halo.settings.learning.\(UUID().uuidString)")!
        let personalization = PersonalizationSettings(defaults: defaults)
        #expect(Self.state(Self.inputs()).learn)
        personalization.learn = false
        personalization.screenNames = false
        let inputs = SettingsInputs(
            settings: SettingsFixtures.settings(), personalization: personalization,
            report: OnboardingFixtures.granted, environment: SettingsFixtures.environment)
        let state = Self.state(inputs)
        #expect(!state.learn)
        #expect(!state.screenNames)
        #expect(state.languages.isEmpty == false)
    }

    /// The switch and the line under it (add-voice-commands D13).
    @Test func voiceCommandsReachTheState() {
        #expect(Self.state(Self.inputs()).commands && !Self.state(Self.inputs()).commandsNeedModel)
        var off = Self.inputs { $0.commands = false }
        off.commandsNeedModel = true
        #expect(!Self.state(off).commands && Self.state(off).commandsNeedModel)
    }

    @Test func modelsAndAboutListTheBoostingModel() {
        let choice = DownloadChoice(
            progress: OnboardingProgress(defaults: UserDefaults(suiteName: "halo.settings.boost.\(UUID())")!),
            memoryBytes: 48 * HardwareModelTiers.gibibyte)
        let models = ModelsPaneBuilder.state(
            settings: SettingsFixtures.settings(), speech: nil, coordinator: nil, chip: "Apple M4 Max",
            memoryBytes: 48 * HardwareModelTiers.gibibyte, freeBytes: 100_000_000_000, choice: choice)
        let row = models.speechRows.first { $0.id == ModelRegistry.parakeetCtc110m.id }
        #expect(row?.name == "Word boosting (Parakeet CTC 110M)")
        #expect(row?.showsCheckbox == true)
        #expect(row?.checked == false)
        #expect(models.recommendationLine == "Recommended for this Mac.")

        let about = AboutPaneBuilder.state(version: "0.1.0", build: "1")
        let credit = about.models.first { $0.id == ModelRegistry.parakeetCtc110m.id }
        #expect(credit?.name == "Parakeet CTC 110M")
        #expect(credit?.detail.hasPrefix("Parakeet CTC 110M by NVIDIA") == true)
    }

    /// Each model credit states its license once: the registry's attribution already ends with it, so the license
    /// prefix is left out; S1-mini's naming term is not in its attribution, so its license stays (QA DIAG-15).
    @Test func modelCreditsStateTheLicenseOnce() throws {
        let about = AboutPaneBuilder.state(version: "0.1.0", build: "1", languageModels: ModelRegistry.languageModels)
        let ultra = try #require(about.models.first { $0.id == ModelRegistry.parakeetUltra.id })
        #expect(ultra.detail == ModelRegistry.parakeetUltra.attribution)
        #expect(!ultra.detail.contains("CC-BY-4.0"))
        for spec in ModelRegistry.languageModels {
            let detail = try #require(about.models.first { $0.id == spec.id }?.detail)
            #expect(detail.components(separatedBy: "Apache-2.0").count == 2, "\(detail)")
        }
        let s1 = try #require(about.models.first { $0.id == ModelRegistry.s1MiniQ4KM.id })
        #expect(s1.detail.hasPrefix("Apache-2.0 with an additional naming term. S1-mini by Superwhisper"))
        #expect(
            AboutPaneBuilder.creditDetail(license: "MIT", attribution: "Model by someone.") == "MIT. Model by someone.")
        // An added model's attribution names only its publisher, whose name may hold a license's letters.
        let published = "Published by mit-han-lab on Hugging Face."
        #expect(AboutPaneBuilder.creditDetail(license: "mit", attribution: published) == "mit. \(published)")
        #expect(AboutPaneBuilder.creditDetail(license: "", attribution: published) == published)
    }

    // MARK: Status copy

    @Test func nothingToReport() {
        #expect(Self.state(Self.inputs()).statusRows.isEmpty)
    }

    @Test func secureInputNamesTheHolderAndTheKey() {
        var report = OnboardingFixtures.granted
        report.secureInput = true
        report.secureInputApp = "1Password"
        let state = Self.state(Self.inputs(report: report) { $0.key = .rightCommand })
        #expect(
            state.statusRows.map(\.text) == [
                "1Password has secure input on. Holding Right Command still works; Halo won't type into password fields."
            ])
    }

    /// The pane reads VoiceOver into the same sentence (issue #134). Control and Option stays selected.
    @Test func voiceOverReachesTheSecureInputSentence() {
        var report = OnboardingFixtures.granted
        report.secureInput = true
        report.secureInputApp = "1Password"
        var inputs = Self.inputs(report: report) { $0.key = .controlOption }
        inputs.voiceOverRunning = true
        let state = Self.state(inputs)
        #expect(state.key == .controlOption)
        #expect(state.voiceOverRunning)
        #expect(
            state.statusRows.map(\.text) == [
                "1Password has secure input on. Halo won't type into password fields."
            ])
    }

    @Test func listenerFailed() {
        var inputs = Self.inputs()
        inputs.listener = .failed
        let rows = Self.state(inputs).statusRows
        #expect(
            rows.map(\.text) == [
                "Halo couldn't start its key listener, so holding Fn in other apps won't start dictation."
            ])
        #expect(rows.first?.action?.title == "Diagnostics…")
    }

    @Test func listeningOffAndMicrophone() {
        let report = OnboardingFixtures.report(microphone: .denied)
        let rows = Self.state(Self.inputs(report: report)).statusRows
        #expect(rows.map(\.id) == ["hotkey", "microphone", "typing"])
        #expect(rows[0].text == "Holding Fn in other apps won't start dictation.")
        #expect(rows[1].text == "Halo can't use the microphone, so dictation can't start.")
        #expect(rows[2].text == "Typing into apps is off, so Halo copies your words instead.")
        #expect(
            rows.compactMap(\.action?.title) == [
                "Open Input Monitoring Settings", "Open Microphone Settings", "Open System Settings",
            ])
    }

    @Test func notNoticedFromInactiveTime() {
        var inputs = Self.inputs()
        inputs.backgroundDelivery = .unknown
        inputs.inactiveSeconds = 601
        #expect(
            Self.state(inputs).statusRows.map(\.text) == [
                "Halo hasn't noticed any keys from other apps. Input Monitoring may be off."
            ])
        inputs.inactiveSeconds = 540
        #expect(Self.state(inputs).statusRows.isEmpty)
    }

    @Test func chosenAppsOn27Point3() {
        var report = OnboardingFixtures.report(
            major: 27, minor: 3, microphone: .granted, trusted: true, allApps: false, inputMonitoring: true)
        // Clipboard reads allowed, so only the scope row shows (the clipboard row has its own test).
        report.clipboard = .alwaysAllow
        #expect(
            Self.state(Self.inputs(report: report)).statusRows.map(\.text) == [
                "Halo types only into the apps you chose. In other apps it copies your words."
            ])
    }

    @Test func clipboardPolicySkipOnlyOn27WithoutAllow() {
        func rows(major: Int, clipboard: PasteboardAccess) -> [String] {
            var report = OnboardingFixtures.report(
                major: major, minor: 0, microphone: .granted, trusted: true, inputMonitoring: true)
            report.clipboard = clipboard
            return Self.state(Self.inputs(report: report)).statusRows.map(\.id)
        }
        #expect(rows(major: 27, clipboard: .ask) == ["clipboard"])
        #expect(rows(major: 27, clipboard: .alwaysAllow).isEmpty)
        #expect(rows(major: 26, clipboard: .ask).isEmpty)
    }

    @Test func globeLineFromTheReport() {
        let report = OnboardingFixtures.report(microphone: .granted, trusted: true, fnUsage: 1)
        #expect(
            Self.state(Self.inputs(report: report)).globeLine
                == "Your Globe key switches input sources. Set it to Do Nothing to use Fn with Halo.")
        #expect(Self.state(Self.inputs(report: report) { $0.key = .rightOption }).globeLine == nil)
    }

    @Test func settingsReachTheState() {
        let state = Self.state(
            Self.inputs {
                $0.key = .rightOption
                $0.keyBehavior = .tap
                $0.controlOption = true
                $0.language = .fr
            })
        #expect(state.key == .rightOption)
        #expect(state.keyBehavior == .tap)
        #expect(state.controlOption)
        #expect(!state.showsKeySpace)
        #expect(state.language == "fr")
        #expect(state.keyBehaviorTitle == "Right Option key")
    }

    // MARK: Language

    @Test func languageOrderAndNames() {
        let languages = SettingsInputs.languages(locale: Self.locale)
        #expect(languages.count == 27)
        #expect(
            languages.prefix(7).map(\.name) == [
                "English", "German", "French", "Spanish", "Portuguese", "Italian", "Dutch",
            ])
        #expect(languages.prefix(7).allSatisfy { !$0.beta })
        #expect(!languages.dropFirst(7).contains { !$0.beta })
        #expect(
            languages.dropFirst(7).prefix(18).map(\.id) == [
                "bg", "hr", "cs", "da", "et", "fi", "el", "hu", "lv", "lt", "mt", "pl", "ro", "sk", "sl", "sv", "ru",
                "uk",
            ])
        #expect(languages.suffix(2).map(\.name) == ["Japanese", "Chinese"])
    }

    @Test func languageAvailability() {
        typealias A = DictationSettingsViewState.LanguageAvailability
        func status(_ ultra: SpeechEngineState, v2: SpeechEngineState = .notInstalled, apple: [DictationLanguage] = [])
            -> SpeechServiceStatus
        {
            SpeechServiceStatus(engines: [.ultra: ultra, .parakeetV2: v2], appleLanguages: apple)
        }
        #expect(SettingsInputs.availability(.pl, speech: nil, downloading: false) == A.ready)
        #expect(SettingsInputs.availability(.pl, speech: status(.ready), downloading: false) == A.ready)
        #expect(SettingsInputs.availability(.pl, speech: status(.loading), downloading: false) == A.loading)
        #expect(
            SettingsInputs.availability(.pl, speech: status(.notInstalled), downloading: false)
                == A.notDownloaded(downloading: false))
        #expect(
            SettingsInputs.availability(.pl, speech: status(.notInstalled), downloading: true)
                == A.notDownloaded(downloading: true))
        #expect(
            SettingsInputs.availability(.pl, speech: status(.failed(description: "x")), downloading: false)
                == A.engineFailed)
        #expect(
            SettingsInputs.availability(.en, speech: status(.notInstalled, v2: .ready), downloading: false) == A.ready)
        #expect(
            SettingsInputs.availability(.de, speech: status(.notInstalled, apple: [.de]), downloading: false) == A.ready
        )
        #expect(SettingsInputs.availability(.ja, speech: status(.ready), downloading: false) == A.appleLocaleMissing)
        #expect(SettingsInputs.availability(.ja, speech: status(.ready, apple: [.ja]), downloading: false) == A.ready)
    }

    @Test func languageLines() {
        let polish = Self.state(Self.inputs { $0.language = .pl })
        #expect(polish.languageLine == "Beta: Halo hasn't measured its accuracy in Polish yet.")
        let japanese = Self.state(Self.inputs { $0.language = .ja })
        #expect(
            japanese.languageLine
                == "Japanese needs Apple's on-device speech model for Japanese, which isn't on this Mac yet.")
        let missing = Self.state(SettingsFixtures.dictationLanguageMissing)
        #expect(missing.languageLine == "German needs Parakeet Ultra, which isn't downloaded yet.")
        #expect(missing.showsDownloadModels)
    }

    // MARK: Microphone

    @Test func devicesInPickerOrder() {
        let state = Self.state(Self.inputs())
        #expect(state.mainDevices.map(\.name) == ["Shure MV7", "MacBook Pro Microphone", "AirPods Pro"])
        #expect(state.otherDevices.map(\.name) == ["Krisp Microphone"])
        #expect(state.automaticTitle == "Automatic (MacBook Pro Microphone)")
        #expect(state.selectedDevice == nil)
        #expect(state.microphoneLine == nil)
    }

    @Test func bluetoothDefaultIsAvoided() {
        let environment = InputEnvironment(
            defaultInput: Self.airPods, devices: [Self.macBook, Self.airPods], lidClosed: false)
        let state = Self.state(Self.inputs(environment: environment))
        #expect(state.automaticTitle == "Automatic (MacBook Pro Microphone)")
        #expect(
            state.microphoneLine
                == "Halo uses the built-in mic while AirPods Pro is connected, so your audio stays at full quality.")
    }

    @Test func lidClosedNamesTheDevice() {
        let environment = InputEnvironment(
            defaultInput: Self.airPods, devices: [Self.macBook, Self.shure, Self.airPods], lidClosed: true)
        let state = Self.state(Self.inputs(environment: environment))
        #expect(state.microphoneLine == "Your Mac's lid is closed, so Halo uses Shure MV7.")
    }

    @Test func virtualDefaultIsAvoided() {
        let environment = InputEnvironment(
            defaultInput: Self.krisp, devices: [Self.macBook, Self.krisp], lidClosed: false)
        let state = Self.state(Self.inputs(environment: environment))
        #expect(state.microphoneLine == "Halo doesn't pick virtual devices like Krisp Microphone on its own.")
        #expect(state.automaticTitle == "Automatic (MacBook Pro Microphone)")
    }

    @Test func missingChosenDevice() {
        let environment = InputEnvironment(defaultInput: Self.macBook, devices: [Self.macBook], lidClosed: false)
        let state = Self.state(
            Self.inputs(environment: environment) {
                $0.microphone = .device(uid: Self.shure.uid)
                $0.microphoneName = Self.shure.name
            })
        #expect(state.microphoneLine == "Shure MV7 isn't connected. Halo uses Automatic until it's back.")
        #expect(state.selectedTitle == "Shure MV7")
        #expect(state.selectedDevice == Self.shure.uid)
    }

    @Test func chosenDeviceIsSelected() {
        let state = Self.state(Self.inputs { $0.microphone = .device(uid: Self.shure.uid) })
        #expect(state.selectedTitle == "Shure MV7")
        #expect(state.microphoneLine == nil)
    }

    // MARK: Shortcuts

    @Test func shortcutTextFromAFixedLookup() {
        let lookup = SettingsFixtures.defaultShortcuts
        #expect(SettingsInputs.shortcutText(.pasteLastTranscript, lookup: lookup) == "⌃⌘V")
        #expect(SettingsInputs.shortcutText(.copyLastTranscript, lookup: lookup) == "⌃⌘C")
        #expect(SettingsInputs.shortcutText(.pauseDictation, lookup: lookup) == "⌃⇧Space")
        #expect(SettingsInputs.shortcutText(.toggleDictation, lookup: lookup) == nil)
        #expect(
            SettingsInputs.shortcutText(.toggleDictation, lookup: SettingsFixtures.customShortcuts) == "⌃⌥D")
    }

    // MARK: Cleanup (add-dictation-cleanup D10)

    private static let notes = InstalledApp(
        id: "com.apple.Notes", name: "Notes", path: "/System/Applications/Notes.app")
    private static let terminal = InstalledApp(
        id: "com.apple.Terminal", name: "Terminal", path: "/System/Applications/Utilities/Terminal.app")

    private static func cleanupState(
        apps: [InstalledApp], _ change: (CleanupSettings) -> Void = { _ in }
    ) -> CleanupRowsState {
        let inputs = SettingsInputs(
            settings: SettingsFixtures.settings(), report: OnboardingFixtures.granted,
            environment: SettingsFixtures.environment, speech: SettingsFixtures.readySpeech,
            cleanup: SettingsFixtures.cleanup(change), apps: .fixed(apps), cleanupModel: SettingsFixtures.s1Ready)
        return Self.state(inputs).cleanup
    }

    @Test func addedAppIsARowOnlyWhenInstalled() {
        let installed = Self.cleanupState(apps: [Self.terminal, Self.notes]) { $0.add("com.apple.Notes") }
        #expect(installed.apps.map(\.name) == ["Terminal", "Notes"])
        #expect(installed.apps.last?.removeLabel == "Remove Notes")
        #expect(installed.apps.last?.isFixed == false)
        #expect(installed.apps.last?.iconKey == "/System/Applications/Notes.app")
        let missing = Self.cleanupState(apps: [Self.terminal]) { $0.add("com.apple.Notes") }
        #expect(missing.apps.map(\.name) == ["Terminal"])
        // A default app the user removed is not listed.
        let xcode = InstalledApp(id: "com.apple.dt.Xcode", name: "Xcode", path: "/Applications/Xcode.app")
        #expect(Self.cleanupState(apps: [xcode]).apps.map(\.name) == ["Xcode"])
        #expect(Self.cleanupState(apps: [xcode]) { $0.remove("com.apple.dt.Xcode") }.apps.isEmpty)
        // Restore Defaults has an effect only on a changed list (review finding 13).
        #expect(!Self.cleanupState(apps: [xcode]).isCustomized)
        #expect(Self.cleanupState(apps: [xcode]) { $0.remove("com.apple.dt.Xcode") }.isCustomized)
        #expect(Self.cleanupState(apps: [xcode]) { $0.add("com.apple.Notes") }.isCustomized)
        #expect(!Self.cleanupState(apps: [xcode]) { $0.remove("com.apple.Terminal") }.isCustomized)
    }

    @Test func installedTerminalIsAFixedRowFirst() {
        let cursor = InstalledApp(
            id: "com.todesktop.230313mzl4w4u92", name: "Cursor", path: "/Applications/Cursor.app")
        let state = Self.cleanupState(apps: [cursor, Self.terminal])
        #expect(state.apps.map(\.name) == ["Terminal", "Cursor"])
        #expect(state.apps.map(\.isFixed) == [true, false])
        // Removing a terminal changes nothing.
        #expect(Self.cleanupState(apps: [Self.terminal]) { $0.remove("com.apple.Terminal") }.apps.count == 1)
    }

    @Test func storedValuesAndReadinessReachTheState() {
        let state = Self.cleanupState(apps: []) {
            $0.enabled = false
            $0.lists = false
            $0.matchContext = false
        }
        #expect(!state.enabled && !state.lists && !state.matchContext)
        #expect(state.model == .ready && state.service == .ready)
        var inputs = Self.inputs()
        inputs.cleanupModel = .downloading(completedBytes: 42, totalBytes: 100)
        #expect(Self.state(inputs).cleanup.profileLine == "Downloading, 42%. Cleanup uses rules until it is ready.")
        inputs.cleanupModel = .failed(.download(description: "offline"))
        #expect(Self.state(inputs).cleanup.offersDownload)
        inputs.language = .de
        #expect(Self.state(inputs).cleanup.languageName == "German")
    }

    // MARK: Writing style (add-writing-styles-and-languages D6)

    private static let messages = InstalledApp(
        id: "com.apple.MobileSMS", name: "Messages", path: "/System/Applications/Messages.app")
    private static let whatsApp = InstalledApp(
        id: "net.whatsapp.WhatsApp", name: "WhatsApp", path: "/Applications/WhatsApp.app")

    private static func styleState(
        apps: [InstalledApp] = [], adding languages: [DictationLanguage] = [],
        _ change: (CleanupSettings) -> Void = { _ in }
    ) -> WritingStyleRowsState {
        let inputs = SettingsInputs(
            settings: SettingsFixtures.settings { settings in
                for language in languages { settings.addLanguage(language) }
            },
            report: OnboardingFixtures.granted, environment: SettingsFixtures.environment,
            speech: SettingsFixtures.readySpeech, cleanup: SettingsFixtures.cleanup(change), apps: .fixed(apps),
            cleanupModel: SettingsFixtures.s1Ready)
        return Self.state(inputs).writingStyle
    }

    @Test func everyKindListsItsInstalledAppsAndItsStyle() throws {
        let state = Self.styleState(apps: [Self.whatsApp, Self.messages, Self.notes])
        #expect(state.enabled)
        #expect(state.rows.map(\.kind) == [.email, .workChat, .personal, .other])
        #expect(state.row(.personal)?.appsLine == "Messages, WhatsApp")
        #expect(state.row(.personal)?.summary == "Casual, no final period")
        #expect(state.row(.email)?.appsLine == "No apps yet")
        #expect(state.row(.other)?.appsLine == nil)
        #expect(state.rows.allSatisfy { !$0.isCustomized })
        #expect(!Self.styleState { $0.enabled = false }.enabled)
    }

    @Test func aMovedAppAndAChosenStyleReachTheRows() throws {
        let state = Self.styleState(apps: [Self.whatsApp, Self.messages, Self.notes]) {
            $0.move("com.apple.Notes", to: .personal)
            $0.removeApp("net.whatsapp.WhatsApp")
            $0.setFinalPeriod(.keep, for: .personal)
            $0.setPreset(.veryCasual, for: .other)
        }
        let personal = try #require(state.row(.personal))
        #expect(personal.appsLine == "Messages, Notes")
        #expect(personal.finalPeriod == .keep && personal.isCustomized)
        #expect(personal.summary == "Casual")
        let other = try #require(state.row(.other))
        #expect(other.preset == .veryCasual && other.forcesFields)
        #expect(other.finalPeriod == .never && other.lowercase)
    }

    @Test func anAppThatKeepsItsWordingSaysSoInItsKind() throws {
        let state = Self.styleState(apps: [Self.messages, Self.whatsApp]) { $0.add("com.apple.MobileSMS") }
        let personal = try #require(state.row(.personal))
        #expect(personal.apps.map(\.keepsWording) == [true, false])
    }

    @Test func theStyleLineNamesTheLanguagesItReachesLess() {
        #expect(Self.styleState().languageLine == nil)
        let line = Self.styleState(adding: [.de]).languageLine
        #expect(line?.hasPrefix("In German, a style changes only the final period and capitals.") == true)
    }

    // MARK: Languages (add-writing-styles-and-languages D7)

    @Test func addedAndRememberedLanguagesReachTheState() throws {
        let settings = SettingsFixtures.settings {
            $0.addLanguage(.es)
            $0.addLanguage(.ja)
            $0.choose(.es, for: "net.whatsapp.WhatsApp")
            $0.choose(.ja, for: "com.example.notInstalled")
        }
        let state = Self.state(
            SettingsInputs(
                settings: settings, report: OnboardingFixtures.granted, environment: SettingsFixtures.environment,
                speech: SettingsFixtures.readySpeech, apps: .fixed([Self.whatsApp])))
        #expect(state.language == "en")
        #expect(state.addedLanguages.map(\.name) == ["Spanish", "Japanese"])
        #expect(state.addedLanguages.map(\.availability) == [.ready, .appleLocaleMissing])
        // An app that is not installed keeps its row in the settings and shows none here.
        #expect(
            state.appLanguages == [
                .init(
                    id: "net.whatsapp.WhatsApp", name: "WhatsApp", iconKey: "/Applications/WhatsApp.app",
                    language: "es")
            ])
        #expect(state.ownLanguages.map(\.id) == ["en", "es", "ja"])
    }

    /// Settings shows the main language, not the one of the app in front, which is Halo itself.
    @Test func settingsShowsTheMainLanguage() {
        let settings = SettingsFixtures.settings {
            $0.addLanguage(.es)
            $0.choose(.es, for: "io.github.camkeith.halo")
            $0.frontApp = { "io.github.camkeith.halo" }
        }
        #expect(settings.language == .es)
        let inputs = SettingsInputs(
            settings: settings, report: OnboardingFixtures.granted, environment: SettingsFixtures.environment)
        #expect(Self.state(inputs).language == "en")
    }

    @Test func theLanguageActionsWriteTheSettings() {
        let world = SettingsWindowTests.FakeWorld()
        let sources = SettingsWindowTests.sources(world)
        let actions = SettingsWindowController(sources: sources).dictationActions
        let settings = sources.settings
        actions.addLanguage("es")
        actions.addLanguage("nonsense")
        actions.setAppLanguage("com.apple.mail", "es")
        #expect(settings.languages == [.en, .es])
        #expect(settings.appLanguages == ["com.apple.mail": .es])
        actions.forgetAppLanguage("com.apple.mail")
        #expect(settings.appLanguages.isEmpty)
        actions.setLanguage("es")
        #expect(settings.languages == [.es, .en])
        actions.removeLanguage("en")
        #expect(settings.languages == [.es])
    }

    @Test func theStyleActionsWriteTheSettings() {
        let world = SettingsWindowTests.FakeWorld()
        let sources = SettingsWindowTests.sources(world)
        let actions = SettingsWindowController(sources: sources).dictationActions
        let cleanup = sources.cleanup
        actions.setWritingPreset(.email, .casual)
        actions.setWritingFinalPeriod(.email, .never)
        actions.setWritingLowercase(.email, true)
        #expect(cleanup.writingStyle(for: .email) == .init(preset: .casual, finalPeriod: .never, lowercase: true))
        actions.removeAppFromKind(.personal, "com.apple.MobileSMS")
        #expect(cleanup.writingKind(bundleID: "com.apple.MobileSMS") == .other)
        actions.restoreKind(.email)
        actions.restoreKind(.personal)
        #expect(cleanup.writingStyle(for: .email) == .defaults(for: .email))
        #expect(cleanup.writingKind(bundleID: "com.apple.MobileSMS") == .personal)
    }

    @Test func downloadS1MiniRequestsExactlyThatModel() {
        let world = SettingsWindowTests.FakeWorld()
        let controller = SettingsWindowController(sources: SettingsWindowTests.sources(world))
        controller.dictationActions.downloadCleanupModel()
        #expect(world.downloads == [ModelRegistry.s1MiniQ4KM.id])
    }

    @Test func powerStateNotificationAddsAndRemovesTheLowPowerRow() {
        final class Power { var on = false }
        let center = NotificationCenter()
        let power = Power()
        let lowPower = LowPowerState(center: center, read: { power.on })
        func rows() -> [String] {
            var inputs = Self.inputs()
            inputs.lowPower = lowPower.isOn
            return Self.state(inputs).statusRows.map(\.id)
        }
        #expect(rows().isEmpty)
        power.on = true
        center.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
        #expect(rows() == ["cleanupLowPower"])
        power.on = false
        center.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
        #expect(rows().isEmpty)
    }

    @Test func failedServiceGivesTheStatusRow() {
        var inputs = Self.inputs(
            speech: {
                var speech = SettingsFixtures.readySpeech
                speech.cleanup = .failed(description: "load")
                return speech
            }())
        inputs.cleanupModel = SettingsFixtures.s1Ready
        let rows = Self.state(inputs).statusRows
        #expect(rows.map(\.text) == ["AI cleanup could not start. Dictation uses rules."])
        #expect(rows.first?.action == .showDiagnostics)
        #expect(Self.state(inputs).cleanup.profileLine == "Could not start. Dictation uses rules.")
    }

    // MARK: Reset Settings

    /// Reset Settings puts every cleanup key back (add-dictation-cleanup D10, task 8.1), with dictation's.
    @Test func resetSettingsRestoresEveryCleanupKey() async throws {
        let suite = "SettingsInputsTests.reset.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let cleanup = CleanupSettings(defaults: defaults)
        cleanup.enabled = false
        cleanup.style = .veryCasual
        cleanup.lists = false
        cleanup.matchContext = false
        cleanup.add("com.apple.Notes")
        cleanup.remove("com.apple.dt.Xcode")
        cleanup.setFinalPeriod(.never, for: .email)
        cleanup.move("com.apple.Notes", to: .workChat)
        let settings = DictationSettings(defaults: defaults, globe: { .doNothing })
        settings.language = .de
        settings.addLanguage(.es)
        settings.choose(.es, for: "com.apple.mail")
        let history = HistorySettingsModel(settings: DictationHistorySettings(defaults: defaults))
        history.store = FakeHistoryCounts()
        defaults.set(3.0, forKey: PlaybackKind.dictation.speedDefaultsKey)
        let player = TranscriptPlayer(
            output: TranscriptPlayerTests.FakeOutput(), clock: TestClock(), defaults: defaults)
        await AppDelegate.resetSettings(
            dictation: settings, cleanup: cleanup, personalization: PersonalizationSettings(defaults: defaults),
            history: history, player: player, shortcuts: {})
        // add-transcript-player D2: the remembered speeds too.
        #expect(defaults.object(forKey: PlaybackKind.dictation.speedDefaultsKey) == nil)

        // A fresh read of the stored values, so the test sees what the next launch would.
        let stored = CleanupSettings(defaults: defaults)
        for read in [cleanup, stored] {
            #expect(read.enabled)
            #expect(read.style == .standard)
            #expect(read.kindStyles.isEmpty)
            #expect(read.appKinds.isEmpty)
            #expect(read.lists)
            #expect(read.matchContext)
            #expect(read.rulesOnlyAdded.isEmpty)
            #expect(read.rulesOnlyRemoved.isEmpty)
            #expect(read.effectiveRulesOnly == CleanupRouting.defaultRulesOnlyBundleIDs)
        }
        let languages = DictationSettings(defaults: defaults, globe: { .doNothing })
        #expect(languages.languages == [.en])
        #expect(languages.appLanguages.isEmpty)
    }

    /// Reset Settings puts the recorded shortcuts back too (QA settings-6); the live closure resets KeyboardShortcuts'
    /// names, which a test never touches because they live in the app's real defaults.
    @Test func resetSettingsResetsTheShortcuts() async throws {
        let suite = "SettingsInputsTests.resetShortcuts.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        final class Calls { var shortcuts = 0 }
        let calls = Calls()
        let history = HistorySettingsModel(settings: DictationHistorySettings(defaults: defaults))
        history.store = FakeHistoryCounts()
        await AppDelegate.resetSettings(
            dictation: DictationSettings(defaults: defaults, globe: { .doNothing }),
            cleanup: CleanupSettings(defaults: defaults), personalization: PersonalizationSettings(defaults: defaults),
            history: history, player: nil, shortcuts: { calls.shortcuts += 1 })
        #expect(calls.shortcuts == 1)
    }

    /// add-notes-ai D19: a reset turns Write short titles off, its default.
    @Test func resetSettingsTurnsShortTitlesOff() async throws {
        let suite = "SettingsInputsTests.resetTitles.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let titles = TitleSettings(defaults: defaults)
        titles.set(true)
        let history = HistorySettingsModel(settings: DictationHistorySettings(defaults: defaults))
        history.store = FakeHistoryCounts()
        await AppDelegate.resetSettings(
            dictation: DictationSettings(defaults: defaults, globe: { .doNothing }),
            cleanup: CleanupSettings(defaults: defaults), personalization: PersonalizationSettings(defaults: defaults),
            history: history, player: nil, shortcuts: {}, titles: titles)
        #expect(!titles.writesTitles)
        #expect(!TitleSettings(defaults: defaults).writesTitles)
    }

    /// add-notes-ai D19: the General rows say what is set, and whether a model is there to write titles.
    @Test func theTitleRowsShowTheSettingAndAMissingModel() throws {
        let suite = "SettingsInputsTests.titleRows.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = TitleSettings(defaults: defaults)
        let section = SettingsWindowController.TitlesSection(
            settings: settings, hasModel: { false }, set: { _ in }, openModels: {})
        var state = GeneralSettingsViewState(loginItem: .enabled)
        #expect(!state.writeShortTitles)
        section.fill(&state)
        #expect(!state.writeShortTitles)
        #expect(!state.hasLanguageModel)
        settings.set(true)
        section.fill(&state)
        #expect(state.writeShortTitles)
    }

    /// Privacy and Advanced name the reset the same way and ask the same question, which names the shortcuts.
    @Test func bothResetButtonsShareOneNameAndQuestion() {
        #expect(AdvancedSettingsView.resetTitle == PrivacySettingsViewState.resetSettingsTitle)
        #expect(AdvancedSettingsView.resetTitle == "Reset Settings")
        #expect(AdvancedSettingsView.resetConfirm == PrivacySettingsViewState.resetSettingsConfirm)
        let words = [
            "shortcuts", "microphone", "cleanup", "learning", "dictation history", "Ask", "Web search", "short titles",
        ]
        for word in words {
            #expect(PrivacySettingsViewState.resetSettingsConfirm.contains(word), "\(word)")
        }
        // This build has no Always-on recording, so the question does not name it.
        #expect(!PrivacySettingsViewState.resetSettingsConfirm.localizedCaseInsensitiveContains("always-on"))
    }

    @Test func resetSettingsRestoresTheHistoryDefaults() async throws {
        let name = "halo.settings.reset.\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: name) }
        let defaults = UserDefaults(suiteName: name)!
        let dictation = DictationSettings(defaults: defaults, globe: { .doNothing })
        let personalization = PersonalizationSettings(defaults: defaults)
        personalization.learn = false
        personalization.screenNames = false
        let library = try await TemporaryStore()
        defer { library.remove() }
        _ = try await library.store.addWord(term: "Cameron")
        let alwaysOn = AlwaysOnSettings(defaults: defaults, domain: name)
        let history = DictationHistorySettings(defaults: defaults)
        history.keep = .forever
        history.audio = .thirtyDays
        history.showFineness = false
        alwaysOn.audioRetention = .sevenDays
        // No dictation is older than 30 days and no audio older than 7 days, so nothing is asked.
        let counts = FakeHistoryCounts()
        let model = HistorySettingsModel(settings: history)
        model.store = counts
        await AppDelegate.resetSettings(
            dictation: dictation, cleanup: CleanupSettings(defaults: defaults), personalization: personalization,
            history: model, player: nil, shortcuts: {})
        #expect(model.state.confirmation == nil)
        // add-personalization D16: both learning switches come back on; the dictionary is library data and stays.
        #expect(personalization.learn)
        #expect(personalization.screenNames)
        #expect(PersonalizationSettings(defaults: defaults).learn)
        #expect(try await library.store.dictionaryEntries().map(\.term) == ["Cameron"])
        #expect(history.keep == .thirtyDays)
        #expect(history.audio == .sevenDays)
        #expect(history.showFineness)
        // add-always-on D4: Reset Settings never changes Always-on, since a reset could lengthen what it keeps.
        #expect(alwaysOn.audioRetention == .sevenDays)
        #expect(AlwaysOnSettings(defaults: defaults, domain: name).audioRetention == .sevenDays)
        let stored = DictationHistorySettings(defaults: defaults)
        #expect(stored.keep == .thirtyDays)
        #expect(stored.audio == .sevenDays)
        #expect(stored.showFineness)
    }

    /// D5: a reset from Forever that would delete older dictations states how many and asks; Cancel keeps Forever.
    @Test func resetFromForeverAsksBeforeDeleting() async {
        let history = temporaryHistorySettings()
        history.keep = .forever
        history.audio = .thirtyDays
        history.showFineness = false
        let counts = FakeHistoryCounts(dictations: 4)
        let model = HistorySettingsModel(settings: history)
        model.store = counts
        await model.reset()
        #expect(model.state.confirmation == PrivacySettingsViewState.shortenDictations(count: 4, window: "30 days"))
        #expect(history.keep == .forever)
        #expect(history.showFineness)
        model.cancel()
        #expect(history.keep == .forever)
        #expect(history.audio == .thirtyDays)
        await model.reset()
        model.confirm()
        #expect(history.keep == .thirtyDays)
        #expect(history.audio == .sevenDays)
    }

    /// update-legal-terms: the audio default is 7 days, so a reset from a longer audio window that would delete the
    /// audio of dictations older than 7 days states how many and asks; Cancel keeps the longer window.
    @Test func resetFromALongerAudioWindowAsksBeforeDeletingAudio() async {
        let history = temporaryHistorySettings()
        history.audio = .sameAsDictations
        let counts = FakeHistoryCounts(audio: 5)
        let model = HistorySettingsModel(settings: history, now: { Self.now })
        model.store = counts
        await model.reset()
        #expect(model.state.confirmation == PrivacySettingsViewState.shortenAudio(count: 5, window: "7 days"))
        #expect(await counts.dictationCutoffs.isEmpty)
        #expect(await counts.audioCutoffs == [Self.now.addingTimeInterval(-7 * 86_400)])
        model.cancel()
        #expect(history.audio == .sameAsDictations)
        await model.reset()
        model.confirm()
        #expect(history.keep == .thirtyDays)
        #expect(history.audio == .sevenDays)
    }

    /// A reset from Forever with Same as dictations names the dictations it deletes and the audio of the newer ones.
    @Test func resetThatDeletesDictationsAndAudioNamesBoth() async {
        let history = temporaryHistorySettings()
        history.keep = .forever
        history.audio = .sameAsDictations
        let thirtyDaysAgo = Self.now.addingTimeInterval(-30 * 86_400)
        let counts = FakeHistoryCounts(dictations: 3, audio: 8, olderAudio: 3, olderThan: thirtyDaysAgo)
        let model = HistorySettingsModel(settings: history, now: { Self.now })
        model.store = counts
        await model.reset()
        #expect(
            model.state.confirmation
                == PrivacySettingsViewState.shortenDictationsAndAudio(
                    count: 3, window: "30 days", audioCount: 5, audioWindow: "7 days"))
        #expect(history.keep == .forever)
        model.confirm()
        #expect(history.keep == .thirtyDays)
        #expect(history.audio == .sevenDays)
    }

    /// From Don't keep, a reset turns history back on at once; nothing existing is deleted.
    @Test func resetFromDontKeepTurnsHistoryOn() async {
        let history = temporaryHistorySettings()
        history.keep = .off
        let model = HistorySettingsModel(settings: history)
        model.store = FakeHistoryCounts()
        await model.reset()
        #expect(model.state.confirmation == nil)
        #expect(history.keep == .thirtyDays)
    }

    // MARK: Dictation history (add-dictation-history D5, D6)

    /// Fixed counts by the cutoff each query asks for, so a test checks the window as well as the copy.
    actor FakeHistoryCounts: HistorySettingsStore {
        var dictations = 0
        var audio = 0
        /// Audio counted for cutoffs at or before `olderThan` (the audio of dictations a reset deletes anyway).
        var olderAudio: Int?
        var olderThan: Date?
        private(set) var dictationCutoffs: [Date] = []
        private(set) var audioCutoffs: [Date] = []
        private let read: @Sendable (Int) async throws -> Int

        init(
            dictations: Int = 0, audio: Int = 0, olderAudio: Int? = nil, olderThan: Date? = nil,
            read: @escaping @Sendable (Int) async throws -> Int = { $0 }
        ) {
            self.dictations = dictations
            self.audio = audio
            self.olderAudio = olderAudio
            self.olderThan = olderThan
            self.read = read
        }

        func dictationCount(createdBefore date: Date) async throws -> Int {
            dictationCutoffs.append(date)
            return try await read(dictations)
        }

        func dictationAudioCount(createdBefore date: Date) async throws -> Int {
            audioCutoffs.append(date)
            if let olderAudio, let olderThan, date <= olderThan { return try await read(olderAudio) }
            return try await read(audio)
        }
    }

    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private struct RetentionCountFailure: Error {}

    private static func historyModel(
        _ store: FakeHistoryCounts?, deleteAll: @escaping @MainActor () async -> DictationDeletion = { .finished }
    ) -> (HistorySettingsModel, DictationHistorySettings) {
        let settings = temporaryHistorySettings()
        let model = HistorySettingsModel(settings: settings, now: { Self.now }, deleteAll: deleteAll)
        model.store = store
        return (model, settings)
    }

    @Test func shorteningTheDictationWindowAsksWithTheCountAndCancelRestoresIt() async {
        let counts = FakeHistoryCounts(dictations: 12)
        let (model, settings) = Self.historyModel(counts)
        await model.setKeep(.sevenDays)
        #expect(model.state.confirmation == "Delete 12 dictations older than 7 days now?")
        #expect(model.state.keep == "sevenDays")
        #expect(settings.keep == .thirtyDays)
        #expect(await counts.dictationCutoffs == [Self.now.addingTimeInterval(-7 * 86_400)])
        model.cancel()
        #expect(model.state.confirmation == nil)
        #expect(model.state.keep == "thirtyDays")
        #expect(settings.keep == .thirtyDays)
    }

    @Test func confirmingTheShorterDictationWindowWritesIt() async {
        let (model, settings) = Self.historyModel(FakeHistoryCounts(dictations: 3))
        await model.setKeep(.off)
        #expect(model.state.confirmation == "Delete 3 dictations older than 24 hours now?")
        model.confirm()
        // A Cancel after the answer (the dialog's dismissal) changes nothing.
        model.cancel()
        #expect(settings.keep == .off)
        #expect(model.state.confirmation == nil)
        #expect(model.state.audioChoices == ["untilTranscribed", "sameAsDictations"])
    }

    @Test func aLongerWindowOrNothingToDeleteAppliesWithoutAsking() async {
        let counts = FakeHistoryCounts(dictations: 0)
        let (model, settings) = Self.historyModel(counts)
        await model.setKeep(.forever)
        #expect(settings.keep == .forever)
        #expect(await counts.dictationCutoffs.isEmpty)
        await model.setKeep(.sevenDays)
        #expect(settings.keep == .sevenDays)
        #expect(model.state.confirmation == nil)
        let (locked, lockedSettings) = Self.historyModel(nil)
        await locked.setKeep(.forever)
        #expect(lockedSettings.keep == .forever)
        #expect(!locked.state.needsLibrary)
        #expect(!locked.state.canDeleteAll)
    }

    /// QA settings-8: without an open library Halo cannot count what a shorter window would delete, so it refuses the
    /// choice and says so, instead of saving it for retention to apply unasked when the library opens.
    @Test func aShorterWindowWhileTheLibraryIsClosedIsRefused() async {
        let (model, settings) = Self.historyModel(nil)
        await model.setKeep(.oneDay)
        #expect(settings.keep == .thirtyDays)
        #expect(model.state.keep == "thirtyDays")
        #expect(model.state.confirmation == nil)
        #expect(model.state.needsLibrary)
        await model.setAudio(.oneDay)
        #expect(settings.audio == .sevenDays)
        #expect(model.state.needsLibrary)

        // A longer window still applies and clears the line.
        await model.setKeep(.forever)
        #expect(settings.keep == .forever)
        #expect(!model.state.needsLibrary)

        // Reset from Forever keeps both windows, as a failed count does.
        settings.audio = .sevenDays
        await model.reset()
        #expect(settings.keep == .forever)
        #expect(settings.audio == .sevenDays)
        #expect(model.state.needsLibrary)

        // Once the library opens, the same choice asks first.
        model.store = FakeHistoryCounts(dictations: 2)
        #expect(!model.state.needsLibrary)
        await model.setKeep(.oneDay)
        #expect(model.state.confirmation != nil)
        #expect(settings.keep == .forever)
    }

    @Test func failedDictationCountKeepsBothRetentionChoices() async {
        let counts = FakeHistoryCounts { _ in throw RetentionCountFailure() }
        let (model, settings) = Self.historyModel(counts)
        settings.audio = .sevenDays
        await model.setKeep(.oneDay)
        #expect(settings.keep == .thirtyDays)
        #expect(settings.audio == .sevenDays)
        #expect(model.state.keep == "thirtyDays")
        #expect(model.state.confirmation == nil)
        #expect(await counts.dictationCutoffs.count == 1)

        model.store = FakeHistoryCounts(dictations: 2)
        await model.setKeep(.oneDay)
        #expect(model.state.confirmation != nil)
        model.cancel()
        #expect(settings.keep == .thirtyDays)
        #expect(settings.audio == .sevenDays)
    }

    @Test func failedAudioCountKeepsBothRetentionChoices() async {
        let counts = FakeHistoryCounts { _ in throw RetentionCountFailure() }
        let (model, settings) = Self.historyModel(counts)
        await model.setAudio(.oneDay)
        #expect(settings.keep == .thirtyDays)
        #expect(settings.audio == .sevenDays)
        #expect(model.state.audio == "sevenDays")
        #expect(model.state.confirmation == nil)
        #expect(await counts.audioCutoffs.count == 1)
    }

    @Test func failedResetCountKeepsBothRetentionChoices() async {
        let counts = FakeHistoryCounts { _ in throw RetentionCountFailure() }
        let (model, settings) = Self.historyModel(counts)
        settings.keep = .forever
        settings.audio = .sevenDays
        settings.showFineness = false
        await model.reset()
        #expect(settings.keep == .forever)
        #expect(settings.audio == .sevenDays)
        #expect(settings.showFineness)
        #expect(model.state.keep == "forever")
        #expect(model.state.audio == "sevenDays")
        #expect(model.state.confirmation == nil)
        #expect(await counts.dictationCutoffs.count == 1)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func staleResetCountLeavesNewResetPending(firstFails: Bool) async throws {
        let (requests, writer) = AsyncStream<CheckedContinuation<Int, any Error>>.makeStream()
        let counts = FakeHistoryCounts { _ in
            try await withCheckedThrowingContinuation { writer.yield($0) }
        }
        let (model, settings) = Self.historyModel(counts)
        settings.keep = .forever
        settings.audio = .sevenDays
        var reads = requests.makeAsyncIterator()

        let first = Task { await model.reset() }
        let firstCount = try #require(await reads.next())
        let second = Task { await model.reset() }
        let secondCount = try #require(await reads.next())
        if firstFails {
            firstCount.resume(throwing: RetentionCountFailure())
        } else {
            firstCount.resume(returning: 0)
        }
        await first.value
        #expect(settings.keep == .forever)
        #expect(settings.audio == .sevenDays)
        #expect(model.state.confirmation == nil)

        secondCount.resume(returning: 4)
        await second.value
        writer.finish()
        #expect(model.state.confirmation == PrivacySettingsViewState.shortenDictations(count: 4, window: "30 days"))
        #expect(settings.keep == .forever)
        #expect(settings.audio == .sevenDays)
        model.confirm()
        #expect(settings.keep == .thirtyDays)
        #expect(settings.audio == .sevenDays)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aCountFromTheOldStoreCannotChangeRetention(locked: Bool) async throws {
        let (requests, writer) = AsyncStream<CheckedContinuation<Int, any Error>>.makeStream()
        let counts = FakeHistoryCounts { _ in
            try await withCheckedThrowingContinuation { writer.yield($0) }
        }
        let (model, settings) = Self.historyModel(counts)
        var reads = requests.makeAsyncIterator()
        let first = Task { await model.setKeep(.sevenDays) }
        let firstCount = try #require(await reads.next())
        model.store = counts
        model.confirm()
        model.cancel()
        #expect(model.state.keep == "sevenDays")
        #expect(settings.keep == .thirtyDays)

        let replacement = FakeHistoryCounts(dictations: 3)
        model.store = locked ? nil : replacement
        await model.setKeep(.oneDay)
        firstCount.resume(returning: 0)
        await first.value
        writer.finish()

        if locked {
            #expect(settings.keep == .thirtyDays)
            #expect(model.state.confirmation == nil)
            #expect(model.state.needsLibrary)
        } else {
            #expect(settings.keep == .thirtyDays)
            #expect(model.state.confirmation != nil)
            model.store = replacement
            #expect(model.state.confirmation != nil)
            model.cancel()
            #expect(model.state.keep == "thirtyDays")
        }
        #expect(settings.audio == .sevenDays)
    }

    @Test func shorteningTheAudioWindowAsksWithTheCountAndCancelRestoresIt() async {
        let counts = FakeHistoryCounts(audio: 12)
        let (model, settings) = Self.historyModel(counts)
        await model.setAudio(.oneDay)
        #expect(
            model.state.confirmation == "Delete the audio of 12 dictations older than 24 hours now? The text stays.")
        #expect(model.state.audio == "oneDay")
        #expect(settings.audio == .sevenDays)
        #expect(await counts.audioCutoffs == [Self.now.addingTimeInterval(-86_400)])
        model.cancel()
        #expect(model.state.audio == "sevenDays")
        #expect(settings.audio == .sevenDays)
        await model.setAudio(.untilTranscribed)
        #expect(
            model.state.confirmation == "Delete the audio of 12 transcribed dictations now? The text stays.")
        #expect(await counts.audioCutoffs.last == Self.now)
        model.confirm()
        #expect(settings.audio == .untilTranscribed)
    }

    @Test func theAudioPickerOffersOnlyChoicesShorterThanTheDictationWindow() async {
        let (model, settings) = Self.historyModel(FakeHistoryCounts())
        #expect(model.state.audioChoices == ["untilTranscribed", "oneDay", "sevenDays", "sameAsDictations"])
        await model.setKeep(.oneDay)
        #expect(model.state.audioChoices == ["untilTranscribed", "sameAsDictations"])
        // The 7-day audio choice is kept and shown as Same as dictations; a longer window brings 7 days back.
        #expect(model.state.audio == "sameAsDictations")
        #expect(settings.audio == .sevenDays)
        await model.setKeep(.forever)
        #expect(model.state.audio == "sevenDays")
        // The pane's option ids and titles are the stored settings' raw values and titles, in the same order.
        #expect(PrivacySettingsViewState.keepOptions.map(\.id) == DictationKeep.allCases.map(\.rawValue))
        #expect(PrivacySettingsViewState.keepOptions.map(\.title) == DictationKeep.allCases.map(\.title))
        #expect(PrivacySettingsViewState.audioOptions.map(\.id) == DictationAudioKeep.allCases.map(\.rawValue))
        #expect(PrivacySettingsViewState.audioOptions.map(\.title) == DictationAudioKeep.allCases.map(\.title))
    }

    @Test func deleteAllRunsOnlyWithAnOpenLibrary() async {
        final class Calls { var deleteAll = 0 }
        let calls = Calls()
        let (model, _) = Self.historyModel(FakeHistoryCounts()) {
            calls.deleteAll += 1
            return .finished
        }
        #expect(model.state.canDeleteAll)
        await model.deleteAll()
        #expect(calls.deleteAll == 1)
        #expect(model.state.deletionWarning == nil)
        model.store = nil
        await model.deleteAll()
        #expect(calls.deleteAll == 1)
    }

    @Test func aFailedDeleteAllSaysSo() async {
        let (model, _) = Self.historyModel(FakeHistoryCounts()) { .failed }
        await model.deleteAll()
        #expect(model.state.deletionWarning == "Couldn't delete your dictations. They are still on this Mac.")
    }

    @Test func deleteAllEmptiesTheLibraryAndTheDictationsList() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let dictations = DictationsModelTests()
        let list = await dictations.makeModel(fixture.store, speech: ScriptedSpeech([]).transcriber)
        try await dictations.dictate(fixture.store, "the first note", minutesAgo: 5)
        try await dictations.dictate(fixture.store, "the second note", minutesAgo: 2)
        await list.reload()
        #expect(list.summaries.count == 2)
        let model = HistorySettingsModel(settings: temporaryHistorySettings(), deleteAll: { await list.deleteAll() })
        model.store = fixture.store
        await model.deleteAll()
        #expect(list.summaries.isEmpty)
        #expect(try await fixture.store.dictationCount(createdBefore: .distantFuture) == 0)
        #expect(fixture.audioFiles().isEmpty)
    }

    /// add-trash-everywhere D8: Move to Trash (the default) keeps every dictation in Trash with its audio, the pane
    /// says how many with Undo, and Undo puts them back.
    @Test func deleteAllMovesToTrashAndUndoPutsThemBack() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let dictations = DictationsModelTests()
        let list = await dictations.makeModel(fixture.store, speech: ScriptedSpeech([]).transcriber)
        try await dictations.dictate(fixture.store, "the first note", minutesAgo: 5)
        try await dictations.dictate(fixture.store, "the second note", minutesAgo: 2)
        await list.reload()
        let model = HistorySettingsModel(
            settings: temporaryHistorySettings(), deleteAll: { await list.deleteAll() },
            trashAll: { await list.trashAll() }, undoTrash: { await list.undoTrash(changeSetID: $0) })
        model.store = fixture.store
        await model.trashAll()
        #expect(list.summaries.isEmpty)
        #expect(model.state.movedToTrash == 2)
        #expect(model.state.deletion == .finished)
        #expect(try await fixture.store.trashRows().count == 2)
        #expect(fixture.audioFiles().count == 2)
        await model.undoTrashAll()
        #expect(model.state.movedToTrash == nil)
        #expect(list.summaries.count == 2)
        #expect(try await fixture.store.trashRows().isEmpty)
        // Erase Immediately also erases what is already in Trash.
        await model.trashAll()
        await model.deleteAll()
        #expect(model.state.movedToTrash == nil)
        #expect(try await fixture.store.trashRows().isEmpty)
        #expect(fixture.audioFiles().isEmpty)
    }

    @Test func aFailedMoveToTrashSaysSo() async {
        let model = HistorySettingsModel(settings: temporaryHistorySettings(), trashAll: { .failed })
        model.store = FakeHistoryCounts()
        await model.trashAll()
        #expect(model.state.deletion == .failed)
        #expect(model.state.movedToTrash == nil)
    }

    @Test func turningTheFinenessLineOffHidesItInDictations() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let settings = temporaryHistorySettings()
        let list = DictationsModel(
            retry: DictationRetry(speech: ScriptedSpeech([]).transcriber, status: { DictationsModelTests.status }),
            player: TranscriptPlayer(
                output: TranscriptPlayerTests.FakeOutput(), clock: TestClock(), defaults: temporaryDefaults()),
            history: nil,
            pasteboard: PasteboardWriter(
                pasteboard: NSPasteboard(name: NSPasteboard.Name("halo-settings-tests-\(UUID().uuidString)")),
                sourceBundleID: "io.github.camkeith.halo.dev"),
            settings: settings)
        await list.attach(fixture.store)
        let model = HistorySettingsModel(settings: settings)
        #expect(model.showFineness)
        #expect(list.state.showFineness)
        model.setShowFineness(false)
        #expect(!model.showFineness)
        #expect(!list.state.showFineness)
    }

    // MARK: Models checks (add-model-self-test D8, D9)

    /// Self-tests published from stored records that match this build: Parakeet Ultra failed its check, Parakeet
    /// TDT v2 passed in 0.09 s and S1-mini failed its cleanup check. Nothing runs.
    private static func checks(
        _ outcomes: [ModelSpec.ID: ModelSelfTestRecord.Outcome], language: DictationLanguage = .en,
        status: SpeechServiceStatus? = nil
    ) -> (ModelSelfTests, ModelSelfTestsTests.FakeInstalls) {
        let installs = ModelSelfTestsTests.FakeInstalls()
        let store = ModelSelfTestStore.inMemory(osBuild: "25B78", appBuild: "1")
        for (id, outcome) in outcomes {
            installs.readiness[id] = .ready(URL(filePath: "/nonexistent"))
            store.save(ModelSelfTestRecord(modelID: id, stamp: store.currentStamp(for: id), outcome: outcome))
        }
        let latest = LatestSpeechStatus()
        let service = SelfTestService(
            latest: latest, prepare: { throw SpeechServiceError.sessionNotFound },
            status: latest.noting {
                guard let status else { throw SpeechServiceError.sessionNotFound }
                return status
            },
            begin: { _ in throw SpeechServiceError.sessionNotFound }, append: { _, _ in },
            finish: { _ in throw SpeechServiceError.sessionNotFound }, cancel: { _ in },
            cleanup: { _ in throw SpeechServiceError.sessionNotFound })
        let selfTests = ModelSelfTests(
            installs: installs, service: service, store: store, quiet: .alwaysOpen(), speechPin: { nil },
            language: { language })
        selfTests.start()
        return (selfTests, installs)
    }

    private static let routedAround: [ModelSpec.ID: ModelSelfTestRecord.Outcome] = [
        ModelRegistry.parakeetUltra.id: .failed(.transcriptMismatch),
        ModelRegistry.parakeetV2.id: .passed(milliseconds: 90, engine: .parakeetV2),
        ModelRegistry.s1MiniQ4KM.id: .failed(.cleanupFailed),
    ]

    @Test("models check mapping") func modelsCheckMapping() {
        let (selfTests, _) = Self.checks(Self.routedAround)
        #expect(
            ModelsPaneBuilder.check(ModelRegistry.parakeetUltra, selfTests: selfTests, pin: nil)
                == .failed(
                    "Parakeet Ultra didn't pass its check on this Mac, so dictation uses Parakeet\u{00A0}TDT\u{00A0}v2 · 0.09 s",
                    fallbackTitle: nil, fallbackChecking: nil))
        #expect(
            ModelsPaneBuilder.check(ModelRegistry.parakeetUltra, selfTests: selfTests, pin: .ultra)
                == .failed(
                    "Parakeet Ultra didn't pass its check on this Mac. Dictation still uses it because it's chosen in "
                        + "Settings.", fallbackTitle: nil, fallbackChecking: nil))
        #expect(
            ModelsPaneBuilder.check(ModelRegistry.parakeetV2, selfTests: selfTests, pin: nil) == .passed(seconds: 0.09))
        #expect(
            ModelsPaneBuilder.check(ModelRegistry.s1MiniQ4KM, selfTests: selfTests, pin: nil)
                == .failed(
                    "S1-mini didn't pass its check. Dictation uses Halo's rules until it does.", fallbackTitle: nil,
                    fallbackChecking: nil))
        #expect(ModelsPaneBuilder.check(ModelRegistry.parakeetUltra, selfTests: nil, pin: nil) == .none)
        let (fresh, _) = Self.checks([ModelRegistry.s1MiniQ4KM.id: .passed(milliseconds: nil, engine: nil)])
        #expect(ModelsPaneBuilder.check(ModelRegistry.s1MiniQ4KM, selfTests: fresh, pin: nil) == .passed(seconds: nil))
        #expect(ModelsPaneBuilder.check(ModelRegistry.parakeetUltra, selfTests: fresh, pin: nil) == .none)
        // A model whose check failed is kept for Check Again, not because dictation needs it now.
        let ultra = ModelRegistry.parakeetUltra.id
        #expect(ModelsPaneBuilder.requiredReason(ultra, checkFailed: false) == "Halo needs Parakeet Ultra to dictate.")
        #expect(
            ModelsPaneBuilder.requiredReason(ultra, checkFailed: true)
                == "Halo keeps Parakeet Ultra so Check Again can try it.")
        #expect(ModelsPaneBuilder.requiredReason(ModelRegistry.parakeetCtc110m.id, checkFailed: true) == nil)
    }

    @Test("engine line names the route-around engine") func engineLineNamesTheRouteAroundEngine() {
        let speech = SpeechServiceStatus(
            engines: [.ultra: .ready, .parakeetV2: .ready], appleLanguages: [.en], cleanup: .ready)
        let (selfTests, _) = Self.checks(Self.routedAround)
        let choice = DownloadChoice(
            progress: OnboardingProgress(defaults: UserDefaults(suiteName: "halo.settings.checks.\(UUID())")!),
            memoryBytes: 16 * HardwareModelTiers.gibibyte)
        func line(
            _ selfTests: ModelSelfTests?, status: SpeechServiceStatus? = nil,
            _ change: (DictationSettings) -> Void = { _ in }
        ) -> String {
            ModelsPaneBuilder.state(
                settings: SettingsFixtures.settings(change), speech: status ?? speech, coordinator: nil,
                selfTests: selfTests, locale: Self.locale, chip: "Apple M4 Max", memoryBytes: 0, freeBytes: 0,
                choice: choice
            ).speechLine
        }
        #expect(
            line(selfTests) == "Automatic. English uses Parakeet TDT v2 because Parakeet Ultra didn't pass its check.")
        #expect(line(nil) == "Automatic. English uses Parakeet Ultra.")
        #expect(line(selfTests) { $0.speechPin = .ultra } == "Parakeet Ultra is in use for English.")
        let (passed, _) = Self.checks([
            ModelRegistry.parakeetUltra.id: .passed(milliseconds: 70, engine: .ultra),
            ModelRegistry.parakeetV2.id: .passed(milliseconds: 90, engine: .parakeetV2),
        ])
        #expect(line(passed) == "Automatic. English uses Parakeet Ultra.")

        // Ultra failed to load, so the service's table already skips it: the line still says why.
        let unloaded = SpeechServiceStatus(
            engines: [.ultra: .failed(description: "load"), .parakeetV2: .ready], appleLanguages: [.en, .de],
            cleanup: .ready)
        let v2 = ModelRegistry.parakeetV2.id
        let (loadFailed, _) = Self.checks([
            ModelRegistry.parakeetUltra.id: .failed(.loadFailed), v2: .passed(milliseconds: 90, engine: .parakeetV2),
        ])
        #expect(
            line(loadFailed, status: unloaded)
                == "Automatic. English uses Parakeet TDT v2 because Parakeet Ultra didn't pass its check.")
        // Parakeet TDT v2 never served German, so its failure is not why German uses Apple Speech.
        let (v2Failed, _) = Self.checks(
            [
                v2: .failed(.loadFailed),
                ModelSelfTestStore.appleSpeechID: .passed(milliseconds: 90, engine: .appleSpeech),
            ], language: .de)
        #expect(
            line(v2Failed, status: SpeechServiceStatus(engines: [:], appleLanguages: [.en, .de])) { $0.language = .de }
                == "Automatic. German uses Apple Speech.")
    }

    @Test("engine line names Apple Speech for another language when ultra failed")
    func engineLineNamesAppleSpeechForAnotherLanguage() async {
        let speech = SpeechServiceStatus(
            engines: [.ultra: .ready, .parakeetV2: .ready], appleLanguages: [.en, .de], cleanup: .ready)
        let (selfTests, _) = Self.checks(Self.routedAround, language: .de, status: speech)
        await selfTests.readStatus()
        let choice = DownloadChoice(
            progress: OnboardingProgress(defaults: UserDefaults(suiteName: "halo.settings.checks.\(UUID())")!),
            memoryBytes: 16 * HardwareModelTiers.gibibyte)
        let state = ModelsPaneBuilder.state(
            settings: SettingsFixtures.settings { $0.language = .de }, speech: speech, coordinator: nil,
            selfTests: selfTests, locale: Self.locale, chip: "Apple M4 Max", memoryBytes: 0, freeBytes: 0,
            choice: choice)
        #expect(
            state.speechLine == "Automatic. German uses Apple Speech because Parakeet Ultra didn't pass its check.")
    }

    // MARK: Inactive time

    @Test func inactiveTimeSumsOnlyInactiveStretches() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        var time = InactiveTime()
        time.reset(at: start, active: true)
        time.resignActive(at: start.addingTimeInterval(10))
        time.becomeActive(at: start.addingTimeInterval(70))
        #expect(time.seconds(at: start.addingTimeInterval(100)) == 60)
        time.resignActive(at: start.addingTimeInterval(100))
        #expect(time.seconds(at: start.addingTimeInterval(130)) == 90)
        time.reset(at: start.addingTimeInterval(130), active: false)
        #expect(time.seconds(at: start.addingTimeInterval(140)) == 10)
    }
}
