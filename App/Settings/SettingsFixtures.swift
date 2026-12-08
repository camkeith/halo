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
            privacy: PrivacySettingsViewState? = nil, advanced: AdvancedSettingsViewState = AdvancedSettingsViewState(),
            dictionary: DictionarySettingsViewState = dictionaryState,
            snippets: SnippetsSettingsViewState = snippetsState, opening: DictionarySettingsView.Opening? = nil,
            editor: SnippetEditorState? = nil, models: ModelsSettingsViewState? = nil,
            meetings: MeetingsSettingsViewState = meetingsState(installed: false)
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
                state: GeneralSettingsViewState(loginItem: loginItem), actions: GeneralSettingsActions())
            let dictionaryView = DictionarySettingsView(
                state: dictionary, actions: DictionarySettingsActions(), opening: opening)
            let snippetsView = SnippetsSettingsView(state: snippets, actions: SnippetsSettingsActions(), editor: editor)
            let alwaysOn = AlwaysOnSettingsView(
                state: AlwaysOnSettingsViewState(audioRetention: AlwaysOnAudioRetention.oneDay.rawValue),
                actions: AlwaysOnSettingsActions())
            let meetingsPane = MeetingsSettingsView(
                state: meetings, actions: MeetingsSettingsActions(),
                recorder: {
                    AnyView(FixtureRecorder(text: SettingsInputs.shortcutText(.recordMeeting, lookup: shortcuts)))
                })
            let models = ModelsSettingsView(state: models ?? modelsState, actions: ModelsSettingsActions())
            let privacy = PrivacySettingsView(state: privacy ?? privacyState, actions: PrivacySettingsActions())
            let advanced = AdvancedSettingsView(state: advanced, actions: AdvancedSettingsActions())
            let about = AboutSettingsView(state: aboutState, actions: AboutSettingsActions())
            let window = SettingsWindowController.makeWindow(tabs: [
                .init(label: "General", symbol: "gearshape", view: AnyView(general)),
                .init(label: "Dictation", symbol: "mic", view: AnyView(dictation)),
                .init(label: "Dictionary", symbol: "character.book.closed", view: AnyView(dictionaryView)),
                .init(label: "Snippets", symbol: "text.badge.plus", view: AnyView(snippetsView)),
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

        /// Scrolls the form to its end, or `down` points from its top, once SwiftUI has measured every row (the
        /// snapshot settles for 1.5 s), because a grouped form's estimated row heights stop a bottom scroll anchor
        /// short of the last footer.
        private static func scrollToEnd(_ window: NSWindow, down: CGFloat? = nil) {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(600))
                guard let content = window.contentView, let scroll = firstScrollView(in: content),
                    let document = scroll.documentView
                else { return }
                let clip = scroll.contentView
                let end = document.frame.height - clip.bounds.height + scroll.contentInsets.bottom
                let y = down.map { min($0 - scroll.contentInsets.top, end) } ?? end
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

        /// Settings › Meetings scrolled to its model ledger, with the silence footnote above it.
        static func meetingsWindow(installed: Bool) -> NSWindow {
            let window = SettingsFixtures.window(
                dictation, startsAtBottom: true, meetings: meetingsState(installed: installed))
            (window.contentViewController as? NSTabViewController)?.selectedTabViewItemIndex = 4
            return window
        }

        static func dictionaryWindow() -> NSWindow { paneWindow(2) }
        static func alwaysOnWindow() -> NSWindow { paneWindow(5) }
        static func modelsWindow() -> NSWindow { paneWindow(6) }
        static func privacyWindow() -> NSWindow { paneWindow(7) }
        static func advancedWindow() -> NSWindow { paneWindow(8) }
        static func aboutWindow() -> NSWindow { paneWindow(9) }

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
            return paneWindow(7, privacy: state)
        }

        /// Privacy scrolled to its Meetings rows with Keep my meeting audio at 7 days; with `shortening`, the question
        /// that a shorter window asks before it erases audio (add-meeting-capture D17).
        static func privacyMeetingsWindow(shortening: Bool) -> NSWindow {
            var state = privacyState
            state.meetings = PrivacySettingsViewState.Meetings(
                keepAudio: MeetingAudioRetention.sevenDays.rawValue,
                confirmation: shortening
                    ? PrivacySettingsViewState.shortenMeetingAudio(
                        count: 3, window: MeetingAudioRetention.sevenDays.title) : nil)
            let window = SettingsFixtures.window(dictation, startsAtBottom: !shortening, privacy: state)
            (window.contentViewController as? NSTabViewController)?.selectedTabViewItemIndex = 7
            return window
        }

        /// Advanced with "Show how much Halo changed" turned off (add-dictation-history D6).
        static func advancedFinenessWindow() -> NSWindow {
            paneWindow(8, advanced: AdvancedSettingsViewState(showFineness: false))
        }

        private static func paneWindow(
            _ index: Int, privacy: PrivacySettingsViewState? = nil,
            advanced: AdvancedSettingsViewState = AdvancedSettingsViewState(),
            dictionary: DictionarySettingsViewState = dictionaryState,
            snippets: SnippetsSettingsViewState = snippetsState, opening: DictionarySettingsView.Opening? = nil,
            editor: SnippetEditorState? = nil, models: ModelsSettingsViewState? = nil, startsAtBottom: Bool = false,
            down: CGFloat? = nil
        ) -> NSWindow {
            let window = SettingsFixtures.window(
                dictation, privacy: privacy, advanced: advanced, dictionary: dictionary, snippets: snippets,
                opening: opening, editor: editor, models: models, meetings: meetingsState(installed: false))
            (window.contentViewController as? NSTabViewController)?.selectedTabViewItemIndex = index
            if startsAtBottom || down != nil { scrollToEnd(window, down: down) }
            return window
        }

        // MARK: Personalization windows (add-personalization D19)

        /// Dictionary with `state`, or opening its new row or a confirmation.
        static func dictionaryWindow(
            _ state: DictionarySettingsViewState, opening: DictionarySettingsView.Opening? = nil
        ) -> NSWindow {
            paneWindow(2, dictionary: state, opening: opening)
        }

        /// The full dictionary with the boosting footer in `boosting`.
        static func dictionaryWindow(boosting: DictionarySettingsViewState.Boosting) -> NSWindow {
            var state = dictionaryState
            state.boosting = boosting
            return dictionaryWindow(state)
        }

        static func snippetsWindow(
            _ state: SnippetsSettingsViewState = snippetsState, editor: SnippetEditorState? = nil
        ) -> NSWindow {
            paneWindow(3, snippets: state, editor: editor)
        }

        /// Models scrolled to the word-boosting row at the end of Speech, missing or installed.
        static func modelsBoostingWindow(installed: Bool) -> NSWindow {
            let state = ModelsSettingsViewState.make(
                modelsInput(boosting: boostingModel(phase: installed ? .ready : .missing)))
            return paneWindow(6, models: state, down: installed ? 380 : 300)
        }

        static func privacyBottomWindow() -> NSWindow { paneWindow(7, startsAtBottom: true) }
        static func aboutBottomWindow() -> NSWindow { paneWindow(9, startsAtBottom: true) }

        static var modelsState: ModelsSettingsViewState {
            ModelsSettingsViewState.make(modelsInput(boosting: boostingModel(phase: .missing)))
        }

        private static func modelsInput(boosting: ModelsSettingsInput.Model) -> ModelsSettingsInput {
            func model(
                _ spec: ModelSpec, kind: ModelsSettingsInput.Kind, role: String, required: String?, inUse: Bool,
                phase: ModelsSettingsInput.Phase, checked: Bool = true
            ) -> ModelsSettingsInput.Model {
                ModelsSettingsInput.Model(
                    id: spec.id, name: spec.displayName, kind: kind, role: role, bytes: spec.totalBytes,
                    revision: spec.revision, hallmark: LedgerRow.hallmark(for: spec), requiredReason: required,
                    inUse: inUse, phase: phase, checked: checked)
            }
            return ModelsSettingsInput(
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
                    boosting,
                ])
        }

        /// The word-boosting model's row as Settings › Models builds it (add-personalization D16).
        static func boostingModel(phase: ModelsSettingsInput.Phase) -> ModelsSettingsInput.Model {
            let spec = ModelRegistry.parakeetCtc110m
            return ModelsSettingsInput.Model(
                id: spec.id, name: ModelsSettingsViewState.boostingName, kind: .speech,
                role: ModelsSettingsViewState.boostingRole, bytes: spec.totalBytes, revision: spec.revision,
                hallmark: LedgerRow.hallmark(for: spec), requiredReason: nil, inUse: false, phase: phase,
                checked: false)
        }

        // MARK: Dictionary and snippets

        /// A fixed day, so the Learned filter's dates never move.
        static let personalNow = Date(timeIntervalSince1970: 1_796_040_000)

        private static func dictionaryRow(
            _ id: String, _ word: String, aliases: [String] = [], starred: Bool = false,
            source: DictionarySettingsViewState.Source = .manual, learned: DictionarySettingsViewState.Learned? = nil,
            uses: Int, commonAlias: String? = nil
        ) -> DictionarySettingsViewState.Row {
            DictionarySettingsViewState.Row(
                id: id, word: word, aliases: aliases, starred: starred, source: source, learned: learned, uses: uses,
                addedAt: personalNow.addingTimeInterval(-Double(uses) * 86_400),
                searchKeys: ([word] + aliases).map { TermFold.key($0) }, commonAlias: commonAlias)
        }

        /// The first rows of the dictionary: every source and path, a starred row.
        private static var dictionaryRows: [DictionarySettingsViewState.Row] {
            [
                dictionaryRow("1", "Siobhan Gallagher", aliases: ["Shivon Gallagher"], starred: true, uses: 31),
                dictionaryRow("2", "pgvector", aliases: ["PG vector"], uses: 24),
                dictionaryRow("3", "Kubernetes", source: .imported, uses: 18),
                dictionaryRow(
                    "4", "Joaquín", source: .learned,
                    learned: .init(date: personalNow.addingTimeInterval(-86_400), path: .field), uses: 6),
                dictionaryRow("5", "Calendly", source: .imported, uses: 5),
                dictionaryRow(
                    "6", "Mairéad", aliases: ["Marid"], source: .learned,
                    learned: .init(date: personalNow.addingTimeInterval(-3_600), path: .correction), uses: 3),
                dictionaryRow("7", "Okonkwo", uses: 2),
                dictionaryRow(
                    "8", "Tailscale", source: .learned,
                    learned: .init(date: personalNow.addingTimeInterval(-7_200), path: .teach), uses: 0),
            ]
        }

        /// Imported team names and terms that fill the dictionary to 40 entries.
        private static let importedWords = [
            "Anaïs Moreau", "Bjørn Halvorsen", "Ciarán Byrne", "Dagný Jónsdóttir", "Eoghan Walsh", "Folasade Adeyemi",
            "Grafana", "Hyun-woo Park", "Ifeoma Okafor", "Jiří Novák", "Kafka", "Lachlan McKenzie", "Mīra Ozola",
            "Nguyễn Thảo", "OAuth", "Pádraig Ó Sé", "Qdrant", "Rangi Parata", "Saoirse Kavanagh", "Terraform",
            "Úna Breathnach", "Vercel", "Wojciech Zieliński", "Xiomara Ruiz", "Yusuf Demir", "Zoë Lindqvist",
            "Figma", "Linear", "Postgres", "Redis", "SwiftUI", "WebAssembly",
        ]

        /// A dictionary of 40 entries with every source, a starred row and boosting ready.
        static var dictionaryState: DictionarySettingsViewState {
            let imported = importedWords.enumerated().map { index, word in
                dictionaryRow("i\(index)", word, source: index.isMultiple(of: 3) ? .manual : .imported, uses: index % 9)
            }
            return DictionarySettingsViewState(rows: dictionaryRows + imported, boosting: .ready, now: personalNow)
        }

        /// The Learned filter: two suggestions, then the learned entries, newest first.
        static var dictionaryLearnedState: DictionarySettingsViewState {
            var state = dictionaryState
            state.filter = .learned
            state.suggestions = [
                .init(id: "s1", wrong: "Nev", right: "Niamh", searchKeys: [TermFold.key("Niamh")]),
                .init(id: "s2", wrong: "Eefa", right: "Aoife", count: 2),
            ]
            return state
        }

        /// No entry yet, one suggestion from a first sighting: All points to Learned.
        static var dictionarySuggestionsOnlyState: DictionarySettingsViewState {
            DictionarySettingsViewState(
                suggestions: [.init(id: "s1", wrong: "Nev", right: "Niamh")], boosting: .ready, now: personalNow)
        }

        /// The search "sio": Siobhan by her name.
        static var dictionarySearchState: DictionarySettingsViewState {
            var state = dictionaryState
            state.search = "sio"
            state.searchKey = TermFold.key("sio")
            return state
        }

        /// The new row "PG Vector" next to "pgvector": the duplicate message, and the entry selected.
        static var dictionaryDuplicateState: DictionarySettingsViewState {
            var state = dictionaryState
            state.duplicate = state.rows.first { $0.word == "pgvector" }
            return state
        }

        /// A manual alias that is a common word, with its note.
        static var dictionaryCommonAliasState: DictionarySettingsViewState {
            var state = dictionaryState
            state.rows.insert(
                dictionaryRow("sql", "SQL", aliases: ["sequel"], uses: 40, commonAlias: "sequel"), at: 0)
            return state
        }

        /// An import waiting for its confirmation: the counts of a 216-row file.
        static var dictionaryImportState: DictionarySettingsViewState {
            var state = dictionaryState
            state.pendingImport = ImportSummary(kind: .words, adding: 212, duplicates: 3, tooLong: 1)
            return state
        }

        /// A file of 1,500 rows: the first 1,000 read, 500 left out.
        static var dictionaryImportOverLimitState: DictionarySettingsViewState {
            var state = dictionaryState
            state.pendingImport = ImportSummary(kind: .words, adding: 988, duplicates: 12, overLimit: 500)
            return state
        }

        static var dictionaryImportRefusedState: DictionarySettingsViewState {
            var state = dictionaryState
            state.importRefusal = ImportResult.Refusal.unsupportedFormat.message(for: .dictionary)
            return state
        }

        /// The sheet editing a snippet with a variable, its preview on the fixed day.
        static var snippetEditor: SnippetEditorState {
            snippetEditor(id: "4", trigger: "booked", expansion: "Booked for {date} at {time}. Reply here: {clipboard}")
        }

        /// A new snippet whose trigger another snippet uses.
        static var snippetDuplicateEditor: SnippetEditorState {
            snippetEditor(id: nil, trigger: "My Address", expansion: "1 Harbour Street")
        }

        /// A new snippet one character over the limit.
        static var snippetTooLongEditor: SnippetEditorState {
            let paragraph = "Thanks for reaching out. Our office hours are Monday to Friday, nine to five. "
            let text = String(String(repeating: paragraph, count: 60).prefix(SnippetEditorState.maximumExpansion + 1))
            return snippetEditor(id: nil, trigger: "office hours", expansion: text)
        }

        private static func snippetEditor(id: String?, trigger: String, expansion: String) -> SnippetEditorState {
            let now = personalNow
            return SnippetEditorState(
                id: id, trigger: trigger, expansion: expansion,
                takenKeys: Set(snippetsState.rows.filter { $0.id != id }.map { SnippetFold.key($0.trigger) }),
                triggerKey: SnippetFold.key,
                preview: { SnippetsPaneModel.preview($0, date: now, locale: Locale(identifier: "en_US")) })
        }

        static var snippetsState: SnippetsSettingsViewState {
            func row(_ id: String, _ trigger: String, _ expansion: String, uses: Int) -> SnippetsSettingsViewState.Row {
                SnippetsSettingsViewState.Row(
                    id: id, trigger: trigger, expansion: expansion, uses: uses,
                    searchKeys: [SnippetFold.key(trigger), SnippetFold.key(expansion)])
            }
            return SnippetsSettingsViewState(rows: [
                row("1", "calendar link", "https://calendly.com/halo-demo/30-minutes", uses: 42),
                row("2", "my address", "1 Harbour Street\nApartment 4\nDublin D02 X285", uses: 17),
                row("3", "sign off", "Thanks,\nAlex", uses: 9),
                row("4", "booked", "Booked for {date} at {time}.", uses: 3),
                // Wider than the column: it ends at a word, with the whole text on hover.
                row(
                    "5", "follow up",
                    "Thanks for your time today. I'll send the notes and the action items we agreed on by the end "
                        + "of the week.", uses: 1),
            ])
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

        /// The defaults with a Teach Halo chord recorded (add-personalization D13).
        static let teachShortcuts = ShortcutLookup.fixed(menuKeys: [
            .pauseDictation: MenuKeyEquivalent(keyEquivalent: " ", modifierMask: [.control, .shift]),
            .pasteLastTranscript: MenuKeyEquivalent(keyEquivalent: "v", modifierMask: [.control, .command]),
            .copyLastTranscript: MenuKeyEquivalent(keyEquivalent: "c", modifierMask: [.control, .command]),
            .teachHalo: MenuKeyEquivalent(keyEquivalent: "t", modifierMask: [.control, .option]),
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
