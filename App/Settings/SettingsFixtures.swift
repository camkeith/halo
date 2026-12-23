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
            general: GeneralSettingsViewState? = nil,
            privacy: PrivacySettingsViewState? = nil, scrollPrivacyToMeetings: Bool = false,
            advanced: AdvancedSettingsViewState = AdvancedSettingsViewState(),
            dictionary: DictionarySettingsViewState = dictionaryState,
            snippets: SnippetsSettingsViewState = snippetsState, opening: DictionarySettingsView.Opening? = nil,
            editor: SnippetEditorState? = nil, models: ModelsSettingsViewState? = nil,
            meetings: MeetingsSettingsViewState = meetingsState(installed: false),
            language: LanguageModelFacts? = nil, modelsOpening: ModelsSettingsView.Opening? = nil,
            scrollTo offset: CGFloat? = nil, selectedLanguageModel: ModelSpec.ID? = nil,
            added: AddedModelsPane? = nil, ask: AskSettingsView? = nil,
            showsSparkleNotice: Bool = false, updates: GeneralSettingsViewState.Updates? = nil,
            acknowledgementsRequest: Int = 0, calendar: CalendarSection? = nil,
            notes: NotesSettingsViewState = notesState, alsoAddToToday: Bool = true,
            openingStyle: WritingKind? = nil
        ) -> NSWindow {
            var dictationState = SettingsInputs.makeState(inputs, locale: Locale(identifier: "en_US"))
            dictationState.alsoAddToToday = alsoAddToToday
            let dictation = DictationSettingsView(
                state: dictationState,
                actions: DictationSettingsActions(),
                recorder: { shortcut in
                    let action = ShortcutAction(rawValue: shortcut.rawValue) ?? .toggleDictation
                    return AnyView(FixtureRecorder(text: SettingsInputs.shortcutText(action, lookup: shortcuts)))
                },
                appIcon: SettingsInputs.appIcon, scrollTarget: scrollsTo, openingStyle: openingStyle)
            let general = GeneralSettingsView(
                state: general ?? GeneralSettingsViewState(loginItem: loginItem, updates: updates),
                actions: GeneralSettingsActions())
            let dictionaryView = DictionarySettingsView(
                state: dictionary, actions: DictionarySettingsActions(), opening: opening)
            let snippetsView = SnippetsSettingsView(state: snippets, actions: SnippetsSettingsActions(), editor: editor)
            let meetingsPane = MeetingsSettingsView(
                state: meetings, actions: MeetingsSettingsActions(),
                recorder: {
                    AnyView(FixtureRecorder(text: SettingsInputs.shortcutText(.recordMeeting, lookup: shortcuts)))
                },
                markRecorder: {
                    AnyView(FixtureRecorder(text: SettingsInputs.shortcutText(.markMoment, lookup: shortcuts)))
                })
            // A check's track is drawn frozen at its first frame (add-model-self-test D15).
            let notesPane = NotesSettingsView(
                state: notes, actions: NotesSettingsActions(), recorder: { AnyView(FixtureRecorder(text: nil)) })
            let models = ModelsSettingsView(
                state: models
                    ?? modelsState(
                        chip: LanguageModelFixtures.chip(language?.memoryBytes),
                        memoryBytes: language?.memoryBytes ?? LanguageModelFixtures.mac48),
                actions: ModelsSettingsActions(), languageModels: language?.input,
                selectedLanguageModel: selectedLanguageModel,
                // As the live pane: Add a Model... beside the language models while Halo offers it.
                addedModels: added
                    ?? language.map { _ in .init(input: .init(offersAdding: AddModelOffer.isEnabled)) },
                opening: modelsOpening
            )
            .environment(\.checkTrackFrozen, true)
            let privacy = PrivacySettingsView(
                state: privacy ?? privacyState, actions: PrivacySettingsActions(), offline: .constant(false),
                scrollToMeetings: scrollPrivacyToMeetings)
            let advanced = AdvancedSettingsView(state: advanced, actions: AdvancedSettingsActions())
            var aboutActions = AboutSettingsActions(openThirdPartyNotices: {})
            if showsSparkleNotice { aboutActions.openSparkleNotice = {} }
            let about = AboutSettingsView(
                state: aboutState, actions: aboutActions, acknowledgementsRequest: acknowledgementsRequest)
            var tabs: [SettingsWindowController.Tab] = [
                .init(label: "General", symbol: "gearshape", view: AnyView(general)),
                .init(label: "Dictation", symbol: "mic", view: AnyView(dictation)),
                .init(label: "Dictionary", symbol: "character.book.closed", view: AnyView(dictionaryView)),
                .init(label: "Snippets", symbol: "text.badge.plus", view: AnyView(snippetsView)),
                .init(label: "Meetings", symbol: "video", view: AnyView(meetingsPane)),
                .init(label: "Notes", symbol: "note.text", view: AnyView(notesPane)),
                .init(label: "Models", symbol: "square.stack.3d.up", view: AnyView(models)),
                .init(label: "Privacy", symbol: "hand.raised", view: AnyView(privacy)),
                .init(label: "Advanced", symbol: "slider.horizontal.3", view: AnyView(advanced)),
                .init(label: "About", symbol: "info.circle", view: AnyView(about)),
            ]
            if let ask { tabs.insert(.init(label: "Ask", symbol: "bubble.left", view: AnyView(ask)), at: 4) }
            // The Calendar pane sits after Dictation, as the live window puts it (add-calendar-views D21).
            if let calendar {
                tabs.insert(
                    .init(
                        label: "Calendar", symbol: "calendar", view: AnyView(CalendarSettingsPane(section: calendar))),
                    at: 2)
            }
            let selectedIndex = calendar != nil ? 2 : ask != nil ? 4 : 1
            let window = SettingsWindowController.makeWindow(tabs: tabs, selectedIndex: selectedIndex)
            if startsAtBottom { scrollToEnd(window) }
            if let offset { scroll(window, to: offset) }
            return window
        }

        /// Scrolls the form so `offset` points of its content sit above the visible area.
        private static func scroll(_ window: NSWindow, to offset: CGFloat) {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(600))
                guard let content = window.contentView, let scroll = firstScrollView(in: content) else { return }
                let clip = scroll.contentView
                clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + offset))
                scroll.reflectScrolledClipView(clip)
            }
        }

        /// Scrolls the form to its end, or `down` points from its top, once SwiftUI has measured every row (the
        /// snapshot settles for 1.5 s), because a grouped form's estimated row heights stop a bottom scroll anchor
        /// short of the last footer.
        static func scrollToEnd(_ window: NSWindow, down: CGFloat? = nil) {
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

        /// The Writing style section, or one kind's sheet over it (add-writing-styles-and-languages D6).
        static func stylesWindow(_ inputs: SettingsInputs, editing kind: WritingKind? = nil) -> NSWindow {
            window(inputs, scrollsTo: WritingStyleRowsState.sectionID, openingStyle: kind)
        }

        /// The Language sections (add-writing-styles-and-languages D7).
        static func languagesWindow(_ inputs: SettingsInputs) -> NSWindow {
            window(inputs, scrollsTo: DictationSettingsViewState.languageSectionID)
        }

        /// The window on its General tab.
        static func generalWindow() -> NSWindow { paneWindow(0) }

        /// macOS refused the last login item change (add-startup-setting D4).
        static func generalLoginRefusedWindow() -> NSWindow {
            let window = SettingsFixtures.window(
                dictation, general: GeneralSettingsViewState(loginItem: .notRegistered, loginItemFailed: true))
            (window.contentViewController as? NSTabViewController)?.selectedTabViewItemIndex = 0
            return window
        }

        /// Settings › Meetings scrolled to its model ledger, with the silence footnote above it.
        /// The Meetings pane at its model rows, or with `atTop` at its first rows (detection and auto-stop).
        static func meetingsWindow(
            installed: Bool, atTop: Bool = false, summaryNote: String? = nil
        ) -> NSWindow {
            var state = meetingsState(installed: installed)
            state.summaryNote = summaryNote
            let window = SettingsFixtures.window(dictation, startsAtBottom: !atTop, meetings: state)
            (window.contentViewController as? NSTabViewController)?.selectedTabViewItemIndex = 4
            return window
        }

        /// General with no language model for Write short titles (add-notes-ai D19).
        static func generalTitlesWithoutModelWindow() -> NSWindow {
            let general = GeneralSettingsViewState(loginItem: .enabled, hasLanguageModel: false)
            let window = SettingsFixtures.window(dictation, general: general)
            (window.contentViewController as? NSTabViewController)?.selectedTabViewItemIndex = 0
            scrollToEnd(window)
            return window
        }

        /// General in a Distribution build with feed settings: the Updates rows, online or Offline (D6).
        static func generalUpdatesWindow(offline: Bool) -> NSWindow {
            let window = SettingsFixtures.window(dictation, updates: .init(automatic: !offline, offline: offline))
            (window.contentViewController as? NSTabViewController)?.selectedTabViewItemIndex = 0
            scrollToEnd(window)
            return window
        }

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
        static func dictionaryWindow() -> NSWindow { paneWindow(2) }
        static func notesWindow() -> NSWindow { paneWindow(5) }

        /// Every pane the live window shows when Calendar, Ask, Meetings and Notes all ship (twelve tabs), opened on Calendar.
        static func calendarAndAskWindow(calendar: CalendarSection) -> NSWindow {
            window(dictation, ask: askPane(choices: [], web: .none), calendar: calendar)
        }

        /// Settings › Ask with no language model yet: Get Model…, defaults, web search None.
        static func askDefaultsWindow() -> NSWindow {
            window(dictation, ask: askPane(choices: [], web: .none))
        }

        /// Settings › Ask with models to choose from and the shortcut row.
        static func askModelsWindow() -> NSWindow {
            let choices: [AskSettingsView.ModelChoice] = [
                .init(id: nil, title: "Same as main model (Qwen3.5 9B)"),
                .init(id: "qwen35-4b", title: "Qwen3.5 4B"), .init(id: "qwen35-9b", title: "Qwen3.5 9B"),
            ]
            return window(dictation, ask: askPane(choices: choices, web: .none, shortcut: true))
        }

        /// Settings › Ask with SearXNG or Exa chosen, the leaves-this-Mac footer under them.
        static func askWebWindow(_ provider: AskWebProviderSettings.Provider) -> NSWindow {
            let window = window(dictation, ask: askPane(choices: [], web: provider))
            scrollToEnd(window)
            return window
        }

        /// macOS refused the Quick Ask chord: the sentence names it under the open recorder (add-ask D12).
        static func askChordRefusedWindow() -> NSWindow {
            window(dictation, ask: askPane(choices: [], web: .none, shortcut: true, refused: true))
        }

        /// Shortening Keep chats asks first with the count.
        static func askRetentionWindow() -> NSWindow {
            window(
                dictation,
                ask: askPane(
                    choices: [], web: .none, keep: .ninetyDays,
                    question: .init(choice: .ninetyDays, count: 12)))
        }

        static func askDeleteAllWindow() -> NSWindow {
            window(dictation, ask: askPane(choices: [], web: .none, confirmsDeleteAll: true))
        }

        /// Use memory, as it looks once Memory is offered (add-agent-memory D7). `going` opens Delete All Chats with the
        /// memories that would go too.
        static func askMemoryWindow(going: Bool = false) -> NSWindow {
            window(
                dictation,
                ask: askPane(
                    choices: [], web: .none, confirmsDeleteAll: going, usesMemory: .constant(true),
                    memories: going
                        ? DeletionExtra(
                            load: {
                                .init(
                                    text: "2 memories came only from your chats, and 3 answers used them.",
                                    box: "Delete them too")
                            }, keep: { true }) : nil))
        }

        /// Let Ask change your library, off (add-agent-tools D17). Drawn as it will look once Ask has tools.
        static func askChangesOffWindow() -> NSWindow {
            window(dictation, ask: askPane(choices: [], web: .none, changesLibrary: .constant(false)))
        }

        private final class FixtureCredentials: AskWebCredentialStore {
            let saved: Bool
            init(saved: Bool) { self.saved = saved }
            func hasExaKey() throws -> Bool { saved }
            func readExaKey() throws -> String? { saved ? "fixture" : nil }
            func saveExaKey(_ key: String) throws {}
            func removeExaKey() throws -> Bool { saved }
        }

        private static func askPane(
            choices: [AskSettingsView.ModelChoice], web: AskWebProviderSettings.Provider, shortcut: Bool = false,
            refused: Bool = false, keep: AskSettingsView.KeepChats = .forever,
            question: AskSettingsView.RetentionQuestion? = nil, confirmsDeleteAll: Bool = false,
            usesMemory: Binding<Bool>? = nil, memories: DeletionExtra? = nil, changesLibrary: Binding<Bool>? = nil
        ) -> AskSettingsView {
            let suite = "halo-fixture-ask-web-\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite) ?? .standard
            defaults.removePersistentDomain(forName: suite)
            let provider = AskWebProviderSettings(
                defaults: defaults, credentials: FixtureCredentials(saved: web == .exa))
            provider.select(web)
            if web == .searxng { try? provider.saveInstance("https://search.example.org") }
            let shortcutRows: AnyView? =
                shortcut
                ? AnyView(
                    Group {
                        Toggle("Ask from any app", isOn: .constant(true))
                        LabeledContent("Quick Ask shortcut") { FixtureRecorder(text: refused ? "" : "⌃⌘K") }
                        if refused {
                            Text(AskSettingsHost.refusedLine("⌃⌘K")).font(.footnote)
                        }
                    }) : nil
            return AskSettingsView(
                modelChoices: choices, model: .constant(nil), idleTimeout: .constant(AskSettings.defaultIdleTimeout),
                keepChats: .constant(keep), retentionQuestion: question,
                storage: AskSettingsHost.storageLine(312_000_000), shortcut: shortcutRows,
                webSearchSection: AnyView(AskWebProviderSettingsSection(settings: provider)), getModel: {},
                deleteAll: { _ in }, confirmsDeleteAll: confirmsDeleteAll, usesMemory: usesMemory, memories: memories,
                changesLibrary: changesLibrary)
        }
        static func modelsWindow(language: LanguageModelFacts? = nil, scrollTo offset: CGFloat? = nil) -> NSWindow {
            paneWindow(6, language: language, scrollTo: offset)
        }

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

        static func askGetModelWindow() -> NSWindow {
            var facts = LanguageModelFixtures.none
            facts.offerEnabled = false
            let window = SettingsFixtures.window(dictation, language: facts, selectedLanguageModel: facts.tierDefaultID)
            (window.contentViewController as? NSTabViewController)?.selectedTabViewItemIndex = 4
            return window
        }

        /// Models in a check state (add-model-self-test D8), scrolled `down` points when the row is below the fold.
        static func modelsWindow(_ state: ModelsSettingsViewState, down: CGFloat? = nil) -> NSWindow {
            paneWindow(6, models: state, down: down)
        }
        static func privacyWindow() -> NSWindow { paneWindow(7) }
        static func advancedWindow() -> NSWindow { paneWindow(8) }
        static func aboutWindow() -> NSWindow { paneWindow(9) }
        /// About scrolled to its end, so the acknowledgements (swift-markdown and cmark-gfm among them, with their
        /// License buttons, add-notes-editor D21) are in frame (add-license D8).
        static func aboutCreditsWindow() -> NSWindow { paneWindow(9, startsAtBottom: true) }
        /// About scrolled so the License section and both of its buttons are in frame (add-license D8).
        static func aboutLicenseWindow() -> NSWindow { paneWindow(9, down: 300) }
        /// About as Help › Acknowledgements opens it: scrolled to the Acknowledgements section by the pane itself.
        static func aboutAcknowledgementsWindow() -> NSWindow { paneWindow(9, acknowledgementsRequest: 1) }

        static func aboutSparkleNoticeWindow() -> NSWindow {
            let window = SettingsFixtures.window(dictation, startsAtBottom: true, showsSparkleNotice: true)
            (window.contentViewController as? NSTabViewController)?.selectedTabViewItemIndex = 9
            return window
        }

        /// Dictation scrolled to Voice commands (add-voice-commands D13).
        static func commandsWindow(needModel: Bool = false) -> NSWindow {
            var inputs = dictation
            inputs.commandsNeedModel = needModel
            return window(inputs, scrollsTo: DictationSettingsViewState.commandsRowID)
        }

        /// Dictation scrolled to No text field and its "Also add to Today" row (add-notes-editor D17).
        static func dictationTodayWindow() -> NSWindow {
            window(dictation, scrollsTo: DictationSettingsViewState.noFieldSectionID)
        }

        /// Privacy with a shorter dictation window chosen: 7 days, audio for 24 hours (add-dictation-history D5).
        static func privacyHistoryWindow() -> NSWindow {
            var state = privacyState
            state.history = PrivacySettingsViewState.History(
                keep: DictationKeep.sevenDays.rawValue, audio: DictationAudioKeep.oneDay.rawValue,
                audioChoices: DictationKeep.sevenDays.audioChoices.map(\.rawValue))
            return paneWindow(7, privacy: state)
        }

        /// Privacy's Meetings rows at their default retention windows, or the separate Shorten confirmation.
        static func privacyMeetingsWindow(shortening: Bool) -> NSWindow {
            var state = privacyState
            if shortening {
                state.meetings = PrivacySettingsViewState.Meetings(
                    keepAudio: MeetingAudioRetention.sevenDays.rawValue,
                    confirmation: PrivacySettingsViewState.shortenMeetingAudio(
                        count: 3, window: MeetingAudioRetention.sevenDays.title))
            } else {
                state.meetings = .defaults
            }
            let window = SettingsFixtures.window(dictation, privacy: state, scrollPrivacyToMeetings: !shortening)
            (window.contentViewController as? NSTabViewController)?.selectedTabViewItemIndex = 7
            return window
        }

        /// Advanced just after Copy Report: the button reads "Copied" (issue #181).
        static func advancedCopiedWindow() -> NSWindow {
            paneWindow(8, advanced: AdvancedSettingsViewState(reportCopied: true))
        }

        /// Privacy after Delete All Dictations moved 12 dictations to Trash, with Undo (add-trash-everywhere D8).
        static func privacyTrashedWindow() -> NSWindow {
            var state = privacyState
            state.history.movedToTrash = 12
            return paneWindow(6, privacy: state)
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
            down: CGFloat? = nil, language: LanguageModelFacts? = nil,
            modelsOpening: ModelsSettingsView.Opening? = nil, scrollTo offset: CGFloat? = nil,
            added: AddedModelsPane? = nil, acknowledgementsRequest: Int = 0
        ) -> NSWindow {
            let window = SettingsFixtures.window(
                dictation, privacy: privacy, advanced: advanced, dictionary: dictionary, snippets: snippets,
                opening: opening, editor: editor, models: models, meetings: meetingsState(installed: false),
                language: language, modelsOpening: modelsOpening, scrollTo: offset, added: added,
                acknowledgementsRequest: acknowledgementsRequest)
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

        /// Models scrolled to the Search section: the model not downloaded, or its index partly built and paused.
        static func modelsSearchWindow(_ index: SearchIndexStatus?) -> NSWindow {
            let spec = ModelRegistry.qwen3Embedding
            var input = modelsInput(boosting: boostingModel(phase: .ready))
            input.searchIndex = index
            input.models.append(
                ModelsSettingsInput.Model(
                    id: spec.id, name: spec.displayName, kind: .search, role: ModelsSettingsViewState.searchRole,
                    bytes: spec.totalBytes, revision: spec.revision, hallmark: LedgerRow.hallmark(for: spec),
                    requiredReason: nil, inUse: false, phase: index == nil ? .missing : .ready, checked: false))
            return paneWindow(6, models: ModelsSettingsViewState.make(input), down: 760)
        }

        /// Remove on the installed word-boosting model, the pane's confirmation for a speech or cleanup model.
        static func modelsRemoveSpeechWindow() -> NSWindow {
            let state = ModelsSettingsViewState.make(modelsInput(boosting: boostingModel(phase: .ready)))
            return paneWindow(6, models: state, modelsOpening: .remove(ModelRegistry.parakeetCtc110m.id))
        }

        /// Remove… or Discard on a language model.
        static func modelsWindow(
            language: LanguageModelFacts, opening: ModelsSettingsView.Opening
        ) -> NSWindow {
            paneWindow(6, language: language, modelsOpening: opening)
        }

        /// Models with the rows of models someone added under Halo's own (add-model-browser D7).
        static func modelsAddedWindow(opening: ModelsSettingsView.Opening? = nil) -> NSWindow {
            paneWindow(
                6, language: LanguageModelFixtures.addedHalo, modelsOpening: opening,
                scrollTo: opening == nil ? 240 : nil, added: LanguageModelFixtures.addedPane)
        }

        /// Models with Parakeet Ultra failing its check and the English fallback paused on a nearly full disk, each
        /// row saying what happened with its repair buttons (QA MODELS-2).
        static func modelsRepairWindow() -> NSWindow {
            var input = modelsInput(boosting: boostingModel(phase: .missing))
            input.freeBytes = 200_000_000
            input.models[0].phase = .failed(ModelStoreFailure.integrity(.checksumMismatch(path: "model")).sentence)
            input.models[1].phase = .partial(stagedBytes: 300_000_000)
            input.models[1].checked = true
            return paneWindow(6, models: ModelsSettingsViewState.make(input), down: 120)
        }

        /// Privacy at its end: the personalization line and the text services row under What leaves this Mac
        /// (add-notes-editor D19).
        static func privacyBottomWindow() -> NSWindow { paneWindow(7, startsAtBottom: true) }
        static func aboutBottomWindow() -> NSWindow { paneWindow(9, startsAtBottom: true) }

        static var modelsState: ModelsSettingsViewState {
            ModelsSettingsViewState.make(modelsInput(boosting: boostingModel(phase: .missing)))
        }

        /// Parakeet Ultra's check runs (since 7 s ago); S1-mini waits for its turn.
        static var modelsChecking: ModelsSettingsViewState {
            checkedModels(ultra: .checking(since: Date() - 7), s1Mini: .queued)
        }

        /// Parakeet Ultra couldn't start and nothing later passed: the sentence, Check Again and "Use Apple Speech".
        /// A failed load leaves Ultra out of the routing table, so Automatic's English line names Apple Speech.
        static var modelsCheckFailed: ModelsSettingsViewState {
            checkedModels(ultra: ultraFailed(.loadFailed, route: .offer(.appleSpeech)), routedName: "Apple Speech")
        }

        /// S1-mini waits for its check while Parakeet Ultra's runs; scrolled to the Cleanup section.
        static var modelsCleanupQueued: ModelsSettingsViewState {
            checkedModels(ultra: .checking(since: Date() - 7), s1Mini: .queued)
        }

        /// S1-mini didn't pass its check: the sentence, Check Again, and dictation on Halo's rules.
        static var modelsCleanupCheckFailed: ModelsSettingsViewState {
            let spec = ModelRegistry.s1MiniQ4KM
            let sentence = LedgerRow.checkSentence(
                name: spec.displayName, failure: .cleanupFailed, cleanup: true, route: .none)
            return checkedModels(s1Mini: .failed(sentence, fallbackTitle: nil, fallbackChecking: nil))
        }

        /// How far down the Models pane its Cleanup section starts, past This Mac and the four Speech rows.
        static let cleanupSectionOffset: CGFloat = 620

        /// "Use Apple Speech" was pressed and its check runs on Ultra's failed row.
        static var modelsFallbackChecking: ModelsSettingsViewState {
            checkedModels(
                ultra: ultraFailed(
                    .transcriptMismatch, route: .fallbackChecking(engine: .appleSpeech, since: Date() - 7)))
        }

        /// Parakeet Ultra didn't pass and Parakeet v2 did, so Automatic routes English to v2 (D9).
        static var modelsFallbackPassed: ModelsSettingsViewState {
            checkedModels(
                ultra: ultraFailed(.transcriptMismatch, route: .routed(engine: .parakeetV2, seconds: 0.09)),
                v2: (.ready, .passed(seconds: 0.09)), routedAround: true)
        }

        /// A failed Ultra check as `ModelsPaneBuilder.check` maps it: the ledger's sentence and the route's button.
        private static func ultraFailed(_ failure: ModelSelfTestFailure, route: CheckRoute) -> ModelsSettingsInput.Check
        {
            let spec = ModelRegistry.parakeetUltra
            return .failed(
                LedgerRow.checkSentence(name: spec.displayName, failure: failure, cleanup: false, route: route),
                fallbackTitle: route.offerTitle, fallbackChecking: route.fallbackSince)
        }

        /// The Models pane on a Mac with `memoryBytes` (add-llm-service D16), the word-boosting model not downloaded.
        static func modelsState(chip: String, memoryBytes: UInt64) -> ModelsSettingsViewState {
            ModelsSettingsViewState.make(
                modelsInput(boosting: boostingModel(phase: .missing), chip: chip, memoryBytes: memoryBytes))
        }

        /// Every model ready and checked on this Mac (add-model-self-test D8), with `ultra`, `v2` and `s1Mini` changed.
        private static func checkedModels(
            ultra: ModelsSettingsInput.Check = .passed(seconds: 0.07),
            v2: (phase: ModelsSettingsInput.Phase, check: ModelsSettingsInput.Check) = (.missing, .none),
            s1Mini: ModelsSettingsInput.Check = .passed(seconds: 0.19), routedAround: Bool = false,
            routedName: String? = nil
        ) -> ModelsSettingsViewState {
            ModelsSettingsViewState.make(
                modelsInput(
                    boosting: boostingModel(phase: .missing), ultra: ultra, v2: v2, s1Mini: s1Mini,
                    routedAround: routedAround, routedName: routedName))
        }

        /// The Models pane on this M4 Max with Automatic and English. `routedAround` sends English to Parakeet v2
        /// around a failed Parakeet Ultra.
        private static func modelsInput(
            boosting: ModelsSettingsInput.Model, chip: String = "Apple M4 Max", memoryBytes: UInt64 = 51_539_607_552,
            ultra: ModelsSettingsInput.Check = .passed(seconds: 0.07),
            v2: (phase: ModelsSettingsInput.Phase, check: ModelsSettingsInput.Check) = (.missing, .none),
            s1Mini: ModelsSettingsInput.Check = .passed(seconds: 0.19), routedAround: Bool = false,
            routedName: String? = nil
        ) -> ModelsSettingsInput {
            func model(
                _ spec: ModelSpec, kind: ModelsSettingsInput.Kind, role: String, required: String?, inUse: Bool,
                phase: ModelsSettingsInput.Phase, checked: Bool = true, check: ModelsSettingsInput.Check
            ) -> ModelsSettingsInput.Model {
                ModelsSettingsInput.Model(
                    id: spec.id, name: spec.displayName, kind: kind, role: role, bytes: spec.totalBytes,
                    revision: spec.revision, hallmark: LedgerRow.hallmark(for: spec), requiredReason: required,
                    inUse: inUse, phase: phase, checked: checked, check: check)
            }
            func failed(_ check: ModelsSettingsInput.Check) -> Bool {
                if case .failed = check { return true }
                return false
            }
            let ultraName = ModelRegistry.parakeetUltra.displayName
            let v2Name = ModelRegistry.parakeetV2.displayName
            let routed = routedName ?? (routedAround ? v2Name : ultraName)
            let ultraID = ModelRegistry.parakeetUltra.id
            let s1ID = ModelRegistry.s1MiniQ4KM.id
            return ModelsSettingsInput(
                chip: chip, memoryBytes: memoryBytes, freeBytes: 120_400_000_000,
                choice: .automatic, pinApplied: false, languageName: "English", languageIsEnglish: true,
                routedName: routed, appleLanguageNames: ["English", "French", "German"],
                models: [
                    model(
                        ModelRegistry.parakeetUltra, kind: .speech, role: "Dictation",
                        required: ModelsPaneBuilder.requiredReason(ultraID, checkFailed: failed(ultra)),
                        inUse: routed == ultraName, phase: .ready, check: ultra),
                    model(
                        ModelRegistry.parakeetV2, kind: .speech, role: "English fallback", required: nil,
                        inUse: routed == v2Name, phase: v2.phase, checked: v2.phase == .ready, check: v2.check),
                    model(
                        ModelRegistry.s1MiniQ4KM, kind: .cleanup, role: "Cleanup",
                        required: ModelsPaneBuilder.requiredReason(s1ID, checkFailed: failed(s1Mini)), inUse: false,
                        phase: .ready, check: s1Mini),
                    boosting,
                ],
                routedAroundName: routedAround ? ultraName : nil)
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
                dictionaryRow("1", "Jon Miller", aliases: ["John Miller"], starred: true, uses: 31),
                dictionaryRow("2", "pgvector", aliases: ["PG vector"], uses: 24),
                dictionaryRow("3", "Kubernetes", source: .imported, uses: 18),
                dictionaryRow(
                    "4", "Joaquín", source: .learned,
                    learned: .init(date: personalNow.addingTimeInterval(-86_400), path: .field), uses: 6),
                dictionaryRow("5", "Calendly", source: .imported, uses: 5),
                dictionaryRow(
                    "6", "Cameron", aliases: ["Camron"], source: .learned,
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
                .init(id: "s1", wrong: "Kameron", right: "Cameron", searchKeys: [TermFold.key("Cameron")]),
                .init(id: "s2", wrong: "Eefa", right: "Aoife", count: 2),
            ]
            return state
        }

        /// No entry yet, one suggestion from a first sighting: All points to Learned.
        static var dictionarySuggestionsOnlyState: DictionarySettingsViewState {
            DictionarySettingsViewState(
                suggestions: [.init(id: "s1", wrong: "Kameron", right: "Cameron")], boosting: .ready, now: personalNow)
        }

        /// The search "jon": Jon Miller by name.
        static var dictionarySearchState: DictionarySettingsViewState {
            var state = dictionaryState
            state.search = "jon"
            state.searchKey = TermFold.key("jon")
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

        /// The sheet editing a snippet with a variable, its preview on the fixed day.
        static var snippetEditor: SnippetEditorState {
            snippetEditor(id: "4", trigger: "booked", expansion: "Booked for {date} at {time}. Reply here: {clipboard}")
        }

        /// A new snippet whose trigger another snippet uses.
        static var snippetDuplicateEditor: SnippetEditorState {
            snippetEditor(id: nil, trigger: "My Address", expansion: "1 Harbour Street")
        }

        /// A new snippet whose trigger is a typed shortcut, refused because its punctuation is not spoken.
        static var snippetTypedShortcutEditor: SnippetEditorState {
            snippetEditor(id: nil, trigger: ";email", expansion: "sam@example.com")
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
                row("3", "sign off", "Thanks,\nJon", uses: 9),
                row("4", "booked", "Booked for {date} at {time}.", uses: 3),
                // Wider than the column: it ends at a word, with the whole text on hover.
                row(
                    "5", "follow up",
                    "Thanks for your time today. I'll send the notes and the action items we agreed on by the end "
                        + "of the week.", uses: 1),
            ])
        }

        /// Notes with the default title format on 7 December 2026 and a daily template chosen (add-notes-editor D21).
        static var notesState: NotesSettingsViewState {
            NotesSettingsViewState(
                dailyTitleFormat: "YYYY-MM-DD", dailyTitlePreview: "2026-12-07", dailyTemplateID: "daily",
                templates: [.init(id: "daily", title: "Daily"), .init(id: "meeting", title: "Meeting")],
                keepsFormatting: true)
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
            .markMoment: MenuKeyEquivalent(keyEquivalent: "b", modifierMask: [.option, .command]),
        ])

        /// The defaults with Show Halo Controls (⌃⇧⌘N) and Hide While Presenting (⌃⇧⌘H) bound, as they ship.
        static let notchShortcuts = ShortcutLookup.fixed(menuKeys: [
            .pauseDictation: MenuKeyEquivalent(keyEquivalent: " ", modifierMask: [.control, .shift]),
            .pasteLastTranscript: MenuKeyEquivalent(keyEquivalent: "v", modifierMask: [.control, .command]),
            .copyLastTranscript: MenuKeyEquivalent(keyEquivalent: "c", modifierMask: [.control, .command]),
            .showHaloControls: MenuKeyEquivalent(keyEquivalent: "n", modifierMask: [.control, .shift, .command]),
            .hideWhilePresenting: MenuKeyEquivalent(keyEquivalent: "h", modifierMask: [.control, .shift, .command]),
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

        /// Control and Option as the dictation key (add-onboarding-shortcuts D2): the fallback toggle is hidden and
        /// the behavior picker names the keys.
        static var dictationControlOption: SettingsInputs {
            SettingsInputs(
                settings: settings { $0.key = .controlOption }, report: OnboardingFixtures.granted,
                environment: environment, backgroundDelivery: .seen, speech: readySpeech, level: -24, apps: apps,
                cleanupModel: s1Ready)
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

        // MARK: Writing style and languages (add-writing-styles-and-languages D6, D7)

        /// The apps of each kind the fixtures see installed, beside `apps`.
        static let writingApps: [InstalledApp] = [
            InstalledApp(id: "com.apple.mail", name: "Mail", path: "/System/Applications/Mail.app"),
            InstalledApp(id: "com.tinyspeck.slackmacgap", name: "Slack", path: "/Applications/Slack.app"),
            InstalledApp(id: "us.zoom.xos", name: "Zoom", path: "/Applications/zoom.us.app"),
            InstalledApp(id: "com.apple.MobileSMS", name: "Messages", path: "/System/Applications/Messages.app"),
            InstalledApp(id: "net.whatsapp.WhatsApp", name: "WhatsApp", path: "/Applications/WhatsApp.app"),
            InstalledApp(id: "com.apple.Notes", name: "Notes", path: "/System/Applications/Notes.app"),
        ]

        static func stylesInputs(
            languages: [DictationLanguage] = [], _ change: (CleanupSettings) -> Void = { _ in }
        ) -> SettingsInputs {
            SettingsInputs(
                settings: settings { settings in for language in languages { settings.addLanguage(language) } },
                report: OnboardingFixtures.granted, environment: environment, backgroundDelivery: .seen,
                speech: readySpeech, level: -24, cleanup: cleanup(change), apps: .fixed(writingApps),
                cleanupModel: s1Ready)
        }

        /// Work chat with a learned final period: 4 of the last 5 signs, on three days (D8).
        static var stylesLearned: SettingsInputs {
            stylesInputs { $0.habits = learnedHabits }
        }

        private static var learnedHabits: StyleHabits {
            let signs: [(value: StyleSignValue, day: String)] = [
                (.keep, "3"), (.keep, "3"), (.longer, "2"), (.keep, "2"), (.keep, "1"),
            ]
            return StyleHabits(
                signs: signs.map {
                    RecordedStyleSign(kind: .workChat, trait: .finalPeriod, value: $0.value, day: $0.day)
                })
        }

        /// The notice of that habit, from the real `StyleNotice` over throwaway settings.
        static func styleToast() -> NoticeCenter.FeatureToast? {
            final class Posted { var toast: NoticeCenter.FeatureToast? }
            let posted = Posted()
            let notice = StyleNotice(
                StyleNotice.Dependencies(
                    cleanup: cleanup(), store: { nil }, post: { posted.toast = $0 }, retire: { _ in }, show: { _ in },
                    log: { _ in }))
            notice.publish(learnedHabits, announces: true)
            return posted.toast
        }

        /// English with Spanish and German added; Halo remembers two apps.
        static var languages: SettingsInputs {
            SettingsInputs(
                settings: settings {
                    $0.addLanguage(.es)
                    $0.addLanguage(.de)
                    $0.choose(.es, for: "net.whatsapp.WhatsApp")
                    $0.choose(.de, for: "com.apple.mail")
                },
                report: OnboardingFixtures.granted, environment: environment, backgroundDelivery: .seen,
                speech: readySpeech, level: -24, apps: .fixed(writingApps), cleanupModel: s1Ready)
        }

        /// Spanish chosen for WhatsApp while a dictation runs, from the real switch over throwaway settings.
        static func languageToast() -> NoticeCenter.FeatureToast? {
            final class Posted { var toast: NoticeCenter.FeatureToast? }
            let posted = Posted()
            let app = FrontmostApp(pid: 0, bundleID: "net.whatsapp.WhatsApp", name: "WhatsApp", bundleURL: nil)
            let languages = LanguageSwitch(
                LanguageSwitch.Dependencies(
                    settings: settings { $0.addLanguage(.es) }, front: { app }, ownBundleID: nil,
                    dictating: { true }, post: { posted.toast = $0 }, openLanguages: {}))
            languages.choose(.es, for: app)
            return posted.toast
        }

        /// Added languages that cannot run yet: German needs Parakeet Ultra, Japanese Apple's model.
        static var languagesUnavailable: SettingsInputs {
            SettingsInputs(
                settings: settings {
                    $0.addLanguage(.de)
                    $0.addLanguage(.ja)
                },
                report: OnboardingFixtures.granted, environment: environment, backgroundDelivery: .seen,
                speech: SpeechServiceStatus(
                    engines: [.ultra: .notInstalled, .parakeetV2: .ready], appleLanguages: [.en]),
                level: -24, apps: .fixed(writingApps), cleanupModel: s1Ready)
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

    /// Language model fixtures for Settings › Models (add-llm-service D16): the facts pass through the real mapping
    /// (`LanguageModelFacts.input`, then `LanguageModelsViewState.make`), with the offer injected on for the gated
    /// views. Two fixture-only catalog builds (`Qwen3-8B-4bit`, `Qwen3.5-2B-MLX-4bit`) fill the stacked states;
    /// their revisions are placeholders and they never ship.
    @MainActor
    enum LanguageModelFixtures {
        typealias Facts = LanguageModelFacts

        static let mac48: UInt64 = 51_539_607_552
        static let mac16: UInt64 = 17_179_869_184
        static let mac8: UInt64 = 8_589_934_592
        /// 48 GB: min(40,201,000,000, 40 GiB) - 2 GiB, shown "38.1 GB" (D5).
        static let budget48: Int64 = 38_053_516_352
        /// 16 GB: min(working set, 8 GiB) - 2 GiB.
        static let budget16: Int64 = 6_442_450_944
        static let labDate = Date(timeIntervalSince1970: 1_796_515_200)
        static let now = Date(timeIntervalSince1970: 1_796_601_600)

        static let small = ModelRegistry.qwen35_4B
        static let mid = ModelRegistry.qwen35_9B
        static let large = ModelRegistry.qwen4_35BA3B
        static let eight = build("mlx-community/Qwen3-8B-4bit", bytes: 4_610_000_000)
        static let two = build("mlx-community/Qwen3.5-2B-MLX-4bit", bytes: 1_230_000_000)

        static func chip(_ memory: UInt64?) -> String {
            switch memory {
            case mac8?: "Apple M2"
            case mac16?: "Apple M4"
            default: "Apple M4 Max"
            }
        }

        private static func build(_ repo: String, bytes: Int64) -> ModelSpec {
            ModelSpec(
                id: repo, repo: repo, revision: "0f1e2d3c4b5a69788796a5b4c3d2e1f00f1e2d3c",
                files: [
                    ModelFile(
                        path: "model.safetensors", size: bytes,
                        sha256: "9c2e4f6a8b0d1e3f5a7c9e1b3d5f7a9c2e4f6a8b0d1e3f5a7c9e1b3d5f7a9c2e")
                ],
                license: "Apache-2.0", attribution: "Fixture.")
        }

        private static func entry(
            _ spec: ModelSpec, text: Int64, decode: Int64, moe: Bool = false, ask: Int, f1: Double
        ) -> CatalogEntry {
            func result(_ job: GateJob, _ score: Score) -> LabResult {
                LabResult(
                    job: job, promptVersion: 1, gateVersion: 1, chip: "Apple M4 Max", runDate: labDate,
                    build: "Debug SWIFT_OPTIMIZATION_LEVEL=-O GCC_OPTIMIZATION_LEVEL=s", passed: true,
                    deviceProbe: score, referenceSet: score, referenceSetID: "reference-1", speed: nil)
            }
            return CatalogEntry(
                base: spec.name, displayName: spec.displayName, spec: spec, license: spec.license, openSource: true,
                modelType: moe ? "qwen3_5_moe" : "qwen3_5",
                geometry: ModelGeometry(
                    textWeightBytes: text, decodeBytesPerToken: decode, kvBytesPerToken: 36_864,
                    fixedStateBytes: 50_000_000, maxContext: 262_144),
                results: [
                    result(.ask, Score(passed: ask, total: 11)),
                    result(.notes, Score(passed: 5, total: 6, f1: f1)),
                ])
        }

        static let catalog = ModelCatalog(
            sequence: 1, generatedAt: labDate, promptVersion: 1, gateVersion: 1,
            selectionRule: "Fixture.",
            entries: [
                entry(small, text: 2_370_000_000, decode: 3_030_000_000, ask: 8, f1: 0.78),
                entry(mid, text: 5_000_000_000, decode: 5_950_000_000, ask: 9, f1: 0.83),
                entry(large, text: 19_000_000_000, decode: 1_640_000_000, moe: true, ask: 10, f1: 0.91),
                entry(eight, text: 4_300_000_000, decode: 4_610_000_000, ask: 7, f1: 0.74),
                entry(two, text: 1_000_000_000, decode: 1_230_000_000, ask: 7, f1: 0.70),
            ])

        private static func ready(_ spec: ModelSpec) -> ModelReadiness {
            .ready(URL(filePath: "/fixture/\(spec.name)"))
        }

        private static let passed = QuickCheckResult(passed: true, stages: ["B": 1, "B0": 1, "C": 1])

        private static func measured(_ spec: ModelSpec, decode: Double, prefill: Double) -> SpeedMeasurement {
            SpeedMeasurement(
                modelID: spec.id, chip: "Apple M4 Max", memoryGB: 48, onCharger: true, lowPower: false,
                loadSeconds: 9, loadBytesPerSecond: 2_100_000_000, prefillTokPerSec: prefill, decodeTokPerSec: decode,
                spreadPercent: 2, peakBytes: 22_000_000_000, date: labDate)
        }

        private static func base(memory: UInt64, budget: Int64?, offer: Bool, specs: [ModelSpec]) -> Facts {
            var facts = Facts()
            facts.offerEnabled = offer
            facts.specs = specs
            facts.memoryBytes = memory
            facts.budgetBytes = budget
            facts.chip = LanguageModelCoordinator.chipProfile(chip(memory))
            facts.now = now
            for spec in specs { facts.readiness[spec.id] = .missing }
            facts.tierDefaultID = HardwareModelTiers.recommend(memoryBytes: memory).assistantModelID
            return facts
        }

        /// The Release state today: the budget line and one installed row, offer off.
        static var offerOff: Facts {
            var facts = base(memory: mac48, budget: budget48, offer: false, specs: ModelRegistry.languageModels)
            facts.readiness[large.id] = ready(large)
            facts.selectedID = large.id
            facts.mainID = large.id
            facts.quickChecks[large.id] = passed
            facts.speeds[large.id] = measured(large, decode: 104, prefill: 1_480)
            return facts
        }

        /// 48 GB, offer on, three installed rows, the tier default as the main model on disk, Best collapsed.
        static var installed: Facts {
            var facts = offerOff
            facts.offerEnabled = true
            facts.catalog = catalog
            facts.readiness[small.id] = ready(small)
            facts.readiness[mid.id] = ready(mid)
            facts.quickChecks[small.id] = passed
            facts.quickChecks[mid.id] = passed
            facts.pick = MainModelPick(
                best: large.id, alternatives: [mid.id, small.id], moreCount: 0, slowerThanTarget: false, ties: [])
            facts.ownerLoadRate = 2_100_000_000
            return facts
        }

        /// Queued, downloading, paused, checking the SHA-256 and checking that it runs.
        static var downloading: Facts {
            var facts = base(
                memory: mac48, budget: budget48, offer: true, specs: ModelRegistry.languageModels + [eight, two])
            facts.catalog = catalog
            facts.readiness[large.id] = ready(large)
            facts.selectedID = large.id
            facts.mainID = large.id
            facts.runningCheck = .quick(large.id)
            facts.backgroundLoadRate = 2_100_000_000
            facts.readiness[small.id] = .downloading(completedBytes: 1_300_000_000, totalBytes: small.totalBytes)
            facts.readiness[mid.id] = .queued(position: 0)
            facts.readiness[eight.id] = .paused(completedBytes: 1_300_000_000, totalBytes: eight.totalBytes)
            facts.readiness[two.id] = .verifying
            facts.pick = MainModelPick(
                best: large.id, alternatives: [mid.id], moreCount: 0, slowerThanTarget: false, ties: [])
            return facts
        }

        /// 48 GB, offer on, no language model yet: the pick as a checkbox row.
        static var none: Facts {
            var facts = base(memory: mac48, budget: budget48, offer: true, specs: ModelRegistry.languageModels)
            facts.catalog = catalog
            facts.pick = MainModelPick(
                best: large.id, alternatives: [mid.id, small.id], moreCount: 0, slowerThanTarget: false, ties: [])
            return facts
        }

        /// 16 GB: Best on disk but not the main model, with an alternative and See All.
        static var sixteen: Facts {
            var facts = base(memory: mac16, budget: budget16, offer: true, specs: [small, two, mid, eight, large])
            facts.catalog = catalog
            facts.readiness[small.id] = ready(small)
            facts.readiness[two.id] = ready(two)
            facts.quickChecks[small.id] = passed
            facts.quickChecks[two.id] = passed
            facts.selectedID = two.id
            facts.mainID = two.id
            facts.pick = MainModelPick(
                best: small.id, alternatives: [two.id], moreCount: 1, slowerThanTarget: false, ties: [])
            return facts
        }

        /// 8 GB with 3 GB free: the live sentence and no Best.
        static var eightGB: Facts {
            var facts = base(memory: mac8, budget: nil, offer: true, specs: ModelRegistry.languageModels)
            facts.catalog = catalog
            facts.freeMemoryBytes = 3_000_000_000
            facts.readiness[small.id] = ready(small)
            facts.quickChecks[small.id] = passed
            facts.selectedID = small.id
            facts.mainID = small.id
            return facts
        }

        /// Stacked: unloaded to free memory, a failed quick check, a queued switch, an unavailable assigned model and
        /// a failed download.
        static var states: Facts {
            var facts = base(
                memory: mac48, budget: budget48, offer: true, specs: ModelRegistry.languageModels + [eight, two])
            facts.catalog = catalog
            facts.status = LLMServiceStatus(
                memoryBytes: mac48, workingSetBytes: 40_201_000_000, freeBytes: 3_900_000_000,
                lastExit: .memoryPressure)
            facts.readiness[large.id] = ready(large)
            facts.readiness[mid.id] = ready(mid)
            facts.readiness[eight.id] = ready(eight)
            facts.readiness[two.id] = .failed(.integrity(.checksumMismatch(path: "model.safetensors")))
            facts.installedOnDisk = [two.id]
            facts.readiness[small.id] = .failed(.download(description: "offline"))
            facts.stagedBytes[small.id] = 1_300_000_000
            facts.quickChecks[large.id] = passed
            facts.quickChecks[eight.id] = passed
            facts.quickChecks[mid.id] = QuickCheckResult(
                passed: false, failure: "it answered with extra text", stages: ["B": 1, "B0": 1, "C": 0])
            facts.selectedID = two.id
            facts.mainID = large.id
            facts.queuedSwitch = LanguageModelCoordinator.QueuedSwitch(
                modelID: eight.id, neededBytes: 6_400_000_000, freeBytes: 3_900_000_000)
            facts.speeds[large.id] = measured(large, decode: 104, prefill: 1_480)
            return facts
        }

        /// A download refused for disk and the main model's speed check (review finding: states no other fixture
        /// renders).
        static var checks: Facts {
            var facts = base(memory: mac48, budget: budget48, offer: true, specs: ModelRegistry.languageModels)
            facts.catalog = catalog
            facts.readiness[large.id] = ready(large)
            facts.selectedID = large.id
            facts.mainID = large.id
            facts.quickChecks[large.id] = passed
            facts.runningCheck = .speed(large.id)
            facts.backgroundLoadRate = 2_100_000_000
            facts.diskRefusals[mid.id] = LanguageModelCoordinator.DiskRefusal(
                neededBytes: mid.totalBytes, freeBytes: 2_400_000_000)
            facts.pick = MainModelPick(
                best: large.id, alternatives: [mid.id], moreCount: 0, slowerThanTarget: false, ties: [])
            return facts
        }

        /// The main model after the service restarted for a reason other than memory pressure.
        static var restarted: Facts {
            var facts = offerOff
            facts.status = LLMServiceStatus(
                memoryBytes: mac48, workingSetBytes: 40_201_000_000, freeBytes: 30_000_000_000, lastExit: .crash)
            return facts
        }

        // MARK: Windows

        /// A window at `size` holding content that is a popover, a sheet or a confirmation in the live pane.
        static func contentWindow(_ view: some View, size: CGSize, title: String) -> NSWindow {
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .fullSizeContentView],
                backing: .buffered, defer: false)
            window.title = title
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.contentViewController = NSHostingController(rootView: view)
            window.setContentSize(size)
            return window
        }

        /// The Use as Main Model... popover's content: the 9B with the 35B-A3B in memory and a measured load rate.
        static func switchWindow() -> NSWindow {
            var facts = installed
            facts.status = LLMServiceStatus(
                memoryBytes: mac48, workingSetBytes: 40_201_000_000, freeBytes: 30_000_000_000,
                residency: [LLMResidency(modelID: large.id, slot: .main, state: .resident(bytes: 21_900_000_000))])
            let state = LanguageModelsViewState.make(facts.input)
            guard let popover = state.rows.first(where: { $0.id == mid.id })?.popover else { return NSWindow() }
            let view = SwitchConfirmView(popover: popover, cancel: {}, confirm: {})
            let height = NSHostingView(rootView: view).fittingSize.height
            return contentWindow(
                view.frame(maxWidth: CGFloat.infinity, maxHeight: CGFloat.infinity, alignment: Alignment.topLeading)
                    .background(HaloTokens.Color.surface.color, ignoresSafeAreaEdges: Edge.Set.all),
                size: CGSize(width: SwitchConfirmView.width, height: height + 28), title: "Use as Main Model")
        }

        /// The See All sheet's content on the 16 GB Mac.
        static func catalogWindow() -> NSWindow {
            var facts = sixteen
            facts.specs = [small, mid, large, eight, two]
            let state = LanguageModelsViewState.make(facts.input)
            let view = CatalogListView(
                rows: state.catalogRows, labLine: state.best?.labLine, download: { _ in }, done: {})
            return contentWindow(view, size: CatalogListView.size, title: LanguageModelsViewState.catalogTitle)
        }

        /// Remove… on the main model.
        static func removeWindow() -> NSWindow {
            var facts = installed
            facts.specs = ModelRegistry.languageModels
            return SettingsFixtures.modelsWindow(language: facts, opening: .removeLanguageModel(large.id))
        }

        /// Discard on the paused Qwen3-8B download.
        static func discardWindow() -> NSWindow {
            SettingsFixtures.modelsWindow(language: downloading, opening: .discard(eight.id))
        }

        // MARK: Added models (add-model-browser D4 to D7)

        /// A made-up model, read from a made-up configuration as a review reads a real one.
        private static func example(_ name: String, bytes: Int64, experts: Bool = false) -> AddedModel {
            let commit = "4b1d9c7e2f3a5068b7c6d5e4f3a2b1c0d9e8f7a6"
            let repository = "example-labs/\(name)"
            let spec = ModelSpec(
                id: HubRepository.modelID(repository: repository, revision: commit), repo: repository, revision: commit,
                files: [
                    ModelFile(
                        path: "model.safetensors", size: bytes,
                        sha256: "7f3a5c1e9b2d4f6a8c0e1b3d5f7a9c2e4f6a8b0d1e3f5a7c9e1b3d5f7a9c2e4f")
                ], license: "apache-2.0", attribution: "Published by example-labs on Hugging Face.")
            let geometry = ModelGeometry(
                textWeightBytes: bytes, decodeBytesPerToken: experts ? 0 : bytes, kvBytesPerToken: 36_864,
                fixedStateBytes: 0, maxContext: 131_072)
            return AddedModel(
                spec: spec, modelType: "qwen3", geometry: geometry, isMixtureOfExperts: experts,
                memoryIsUpperBound: false, addedAt: labDate)
        }

        private static let passedExample = example("Example-9B-4bit", bytes: 5_120_000_000)
        private static let pausedExample = example("Example-14B-4bit", bytes: 8_310_000_000)
        private static let cancelledExample = example("Example-Coder-7B-4bit", bytes: 4_280_000_000)
        private static let failedExample = example("Example-Writer-3B-8bit", bytes: 3_420_000_000)

        /// Halo's own main model, above the added rows.
        static var addedHalo: Facts {
            var facts = installed
            facts.readiness[small.id] = .missing
            facts.readiness[mid.id] = .missing
            return facts
        }

        /// One that passed with its speed, one paused, one cancelled and one that failed its check.
        static var addedPane: AddedModelsPane {
            let models = [passedExample, pausedExample, cancelledExample, failedExample]
            var facts = base(memory: mac48, budget: budget48, offer: true, specs: models.map(\.spec))
            facts.readiness[passedExample.id] = ready(passedExample.spec)
            facts.quickChecks[passedExample.id] = passed
            facts.speeds[passedExample.id] = measured(passedExample.spec, decode: 71, prefill: 1_020)
            facts.readiness[pausedExample.id] = .paused(
                completedBytes: 1_300_000_000, totalBytes: pausedExample.spec.totalBytes)
            facts.readiness[failedExample.id] = ready(failedExample.spec)
            facts.quickChecks[failedExample.id] = QuickCheckResult(passed: false, failure: AddedModels.crashReason)
            return AddedModelsPane(input: AddedModels.input(facts, models: models, offersAdding: true))
        }

        static func removeAddedWindow() -> NSWindow {
            SettingsFixtures.modelsAddedWindow(opening: .removeLanguageModel(passedExample.id))
        }

        private static let foundRows: [AddModelInput.Result] = [
            .init(repository: "example-labs/Example-9B-4bit", downloads: 48_200, isListed: true),
            .init(repository: "example-labs/Example-14B-4bit", downloads: 21_640),
            .init(repository: "another-lab/Example-9B-Instruct-MLX-8bit", downloads: 9_318),
            .init(repository: "example-labs/Example-Coder-7B-4bit", downloads: 4_072),
            .init(repository: "third-lab/Example-30B-A3B-MLX-4bit-with-a-very-long-name", downloads: 1),
            .init(repository: "another-lab/Example-1B-4bit", downloads: 0),
        ]

        private static func exampleReview(
            _ model: AddedModel, fit: AddModelInput.Fit = .fits, seconds: Double? = 5.1
        ) -> AddModelInput.Review {
            .init(
                repository: model.spec.repo, revision: model.spec.revision, license: model.spec.license,
                downloadBytes: model.spec.totalBytes, memoryBytes: model.residentBytes, fit: fit,
                speed: seconds.map(LanguageModelsInput.Speed.estimate))
        }

        /// Every page of the Add a Model sheet, by snapshot name.
        static let addSheets: [(name: String, input: AddModelInput)] = {
            let us = Locale(identifier: "en_US")
            let found = AddModelInput.Results(query: "example", rows: foundRows, hasMore: true)
            return [
                ("settings-models-add", .init(locale: us)),
                ("settings-models-add-searching", .init(typed: "example", activity: .searching, locale: us)),
                ("settings-models-add-results", .init(typed: "example", results: found, locale: us)),
                (
                    "settings-models-add-popular",
                    .init(results: .init(query: nil, rows: foundRows, hasMore: true), locale: us)
                ),
                (
                    "settings-models-add-no-results",
                    .init(typed: "exmaple", results: .init(query: "exmaple", rows: []), locale: us)
                ),
                (
                    "settings-models-add-page-failed",
                    .init(typed: "example", problem: .rateLimited, results: found, locale: us)
                ),
                (
                    "settings-models-add-reviewing",
                    .init(
                        typed: "example-labs/Example-9B-4bit", activity: .reviewing("example-labs/Example-9B-4bit"),
                        locale: us)
                ),
                ("settings-models-add-ready", .init(review: exampleReview(passedExample), locale: us)),
                (
                    "settings-models-add-ready-experts",
                    .init(
                        review: exampleReview(
                            example("Example-30B-A3B-4bit", bytes: 17_200_000_000, experts: true), seconds: nil),
                        locale: us)
                ),
                (
                    "settings-models-add-refused",
                    .init(typed: "example-labs/Exmaple-9B", problem: .notFound, locale: us)
                ),
                (
                    "settings-models-add-listed",
                    .init(
                        typed: "example-labs/Example-9B-4bit", problem: .alreadyAdded(name: "Example-9B-4bit"),
                        canShowListed: true, locale: us)
                ),
                (
                    "settings-models-add-too-large",
                    .init(
                        review: exampleReview(
                            example("Example-120B-4bit", bytes: 67_000_000_000), fit: .tooLarge(budgetBytes: budget48)),
                        locale: us)
                ),
                ("settings-models-add-offline", .init(typed: "example", problem: .offline, locale: us)),
            ]
        }()

        static func addSheetWindow(_ name: String) -> NSWindow {
            guard let input = addSheets.first(where: { $0.name == name })?.input else { return NSWindow() }
            return contentWindow(
                AddModelSheet(state: AddModelViewState.make(input), actions: AddModelActions()),
                size: AddModelSheet.size, title: AddModelViewState.title)
        }
    }
#endif
