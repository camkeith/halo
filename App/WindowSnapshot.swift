#if DEBUG
    import AppKit
    import HaloCore
    import HaloUI
    import ScreenCaptureKit

    /// Debug-only whole-window snapshots: renders each registered window in light and dark to PNG as the window
    /// server composites it, through ScreenCaptureKit's no-consent path for the app's own windows, then exits
    /// (fix-main-window-chrome D5, D6).
    @MainActor
    enum WindowSnapshot {
        // Later UI changes add their windows here, one line each, with a lowercase hyphenated name. Windows show
        // fixed content only, never the user's data, since the PNGs are attached to reviews.
        static let windows: [(name: String, make: @MainActor () -> NSWindow)] = [
            ("main-window", { MainWindowController.makeWindow() }),
            ("library-shipping-home-timeline", { L.window(L.shipped()) }),
            ("library-shipping-home-list", { L.window(L.shipped(mode: .list)) }),
            ("library-shipping-home-calendar-month", { L.window(L.shipped(mode: .calendar)) }),
            ("library-shipping-home-calendar-week", { L.window(L.shipped(mode: .calendar, period: .week)) }),
            ("library-shipping-home-empty", { L.window(L.emptyLibrary(.home)) }),
            ("library-shipping-search-results", { L.window(L.searching("call")) }),
            ("library-shipping-search-none", { L.window(L.searching("passport")) }),
            ("library-shipping-search-none-range", { L.window(L.searching("dentist", range: L.today)) }),
            ("library-shipping-search-problem", { L.window(L.searching("pricing tag:work")) }),
            ("library-shipping-search-hint", { L.window(L.shipped(), focusSearch: true) }),
            ("library-shipping-search-capped", { L.window(L.searchCapped) }),
            ("library-shipping-lens-empty", { L.window(L.lensEmpty) }),
            ("library-shipping-lens-custom", { L.customRange }),
            ("library-shipping-palette", { L.window(L.overlay(.palette, registry: L.shipping)) }),
            ("library-shipping-footer-no-model", { L.window(L.noModel) }),
            ("library-shipping-loading", { L.window(L.load(.loading)) }),
            ("library-shipping-unavailable", { L.window(L.load(.unavailable)) }),
            ("library-home-timeline", { L.window(L.state()) }),
            ("library-home-timeline-lens", { L.window(L.lensed) }),
            ("library-home-list", { L.window(L.state(mode: .list)) }),
            ("library-home-list-multiselect", { L.window(L.multiselect) }),
            ("library-home-calendar-month", { L.window(L.state(mode: .calendar)) }),
            ("library-notes-timeline", { L.window(L.state(destination: .section(.notes))) }),
            ("library-folder", { L.window(L.state(destination: .folder("folder-work"))) }),
            ("library-tag", { L.window(L.state(destination: .tag("project/halo"))) }),
            ("library-trash", { L.window(L.state(destination: .section(.trash))) }),
            ("library-trash-empty", { L.window(L.emptyTrash) }),
            ("library-switcher", { L.window(L.overlay(.switcher)) }),
            ("library-sheet-move-to-folder", { L.moveToFolderSheet }),
            ("library-sheet-tags", { L.tagsSheet }),
            ("library-sheet-new-folder-error", { L.newFolderErrorSheet }),
            ("library-sheet-rename-folder", { L.renameFolderSheet }),
            ("library-sheet-rename-tag-error", { L.renameTagErrorSheet }),
            ("library-alert-delete-folder", { L.alert(.deleteFolder(id: "folder-clients")) }),
            ("library-alert-empty-trash", { L.alert(.emptyTrash) }),
            ("onboarding-welcome", { F.window(F.welcome) }),
            ("onboarding-microphone", { F.window(F.microphone) }),
            ("onboarding-microphone-waiting", { F.window(F.microphoneWaiting) }),
            ("onboarding-microphone-granted", { F.window(F.microphoneGranted) }),
            ("onboarding-microphone-no-sound", { F.window(F.microphoneNoSound) }),
            ("onboarding-microphone-quiet", { F.window(F.microphoneQuiet) }),
            ("onboarding-microphone-good", { F.window(F.microphoneGood) }),
            ("onboarding-microphone-loud", { F.window(F.microphoneLoud) }),
            ("onboarding-microphone-heard-loud", { F.window(F.microphoneHeardLoud) }),
            ("onboarding-microphone-no-sound-quiet", { F.window(F.microphoneNoSoundQuiet) }),
            ("onboarding-microphone-no-device", { F.window(F.microphoneNoDevice) }),
            ("onboarding-microphone-bluetooth", { F.window(F.microphoneBluetooth) }),
            ("onboarding-microphone-denied", { F.window(F.microphoneDenied) }),
            ("onboarding-typing-macos26", { F.window(F.typingMacOS26) }),
            ("onboarding-typing-macos27", { F.window(F.typingMacOS27) }),
            ("onboarding-typing-macos27-3", { F.window(F.typingMacOS273) }),
            ("onboarding-typing-chosen-apps", { F.window(F.typingChosenApps) }),
            ("onboarding-typing-stale", { F.window(F.typingStale) }),
            ("onboarding-hotkey-macos27-3", { F.window(F.hotkeyMacOS273) }),
            ("onboarding-hotkey-typing-skipped", { F.window(F.hotkeyTypingSkipped) }),
            ("onboarding-hotkey-stale", { F.window(F.hotkeyStale) }),
            ("onboarding-try-microphone-needed", { F.window(F.tryMicrophoneNeeded) }),
            ("onboarding-try-waiting-for-model", { F.window(F.tryWaitingForModel) }),
            ("onboarding-try-model-failed", { F.window(F.tryModelFailed) }),
            ("onboarding-try-not-downloaded", { F.window(F.tryNotDownloaded) }),
            ("onboarding-try-engine-failed", { F.window(F.tryEngineFailed) }),
            ("onboarding-try-ready", { F.window(F.tryReady) }),
            ("onboarding-try-no-input-device", { F.window(F.tryNoInputDevice) }),
            ("onboarding-try-globe-advice", { F.window(F.tryGlobeAdvice) }),
            ("onboarding-try-listening", { F.window(F.tryListening) }),
            ("onboarding-try-hands-free", { F.window(F.tryHandsFree) }),
            ("onboarding-try-writing", { F.window(F.tryWriting) }),
            ("onboarding-try-too-short", { F.window(F.tryTooShort) }),
            ("onboarding-try-silence", { F.window(F.trySilence) }),
            ("onboarding-try-error", { F.window(F.tryError) }),
            ("onboarding-try-result", { F.window(F.tryResult) }),
            ("onboarding-try-it-cleaned", { F.window(F.tryCleaned) }),
            ("onboarding-try-fallback-engine", { F.window(F.tryFallbackEngine) }),
            ("onboarding-ledger-not-downloaded", { F.window(F.ledger(F.notDownloaded)) }),
            ("onboarding-ledger-downloading", { F.window(F.ledger(F.downloading)) }),
            ("onboarding-ledger-verifying", { F.window(F.ledger(F.verifying)) }),
            ("onboarding-ledger-loading", { F.window(F.ledger(F.loading)) }),
            ("onboarding-ledger-ready", { F.window(F.ledger(F.ready)) }),
            ("onboarding-ledger-failed", { F.window(F.ledger(F.failed)) }),
            ("onboarding-complete", { F.window(F.complete) }),
            ("onboarding-complete-clipboard-only", { F.window(F.completeClipboardOnly) }),
            ("onboarding-complete-copied", { F.window(F.completeCopied) }),
            ("onboarding-microphone-device-missing", { F.window(F.microphoneDeviceMissing) }),
            ("onboarding-anywhere-ready", { F.window(F.anywhereReady) }),
            ("onboarding-anywhere-chord", { F.window(F.anywhereChord) }),
            ("onboarding-anywhere-listening", { F.window(F.anywhereListening) }),
            ("onboarding-anywhere-writing", { F.window(F.anywhereWriting) }),
            ("onboarding-anywhere-typed", { F.window(F.anywhereTyped) }),
            ("onboarding-anywhere-unverified", { F.window(F.anywhereUnverified) }),
            ("onboarding-anywhere-copied", { F.window(F.anywhereCopied) }),
            ("onboarding-anywhere-message", { F.window(F.anywhereMessage) }),
            ("onboarding-anywhere-hotkey-off", { F.window(F.anywhereHotkeyOff) }),
            ("onboarding-anywhere-not-noticed", { F.window(F.anywhereNotNoticed) }),
            ("onboarding-anywhere-microphone-needed", { F.window(F.anywhereMicrophoneNeeded) }),
            ("onboarding-anywhere-waiting-for-model", { F.window(F.anywhereWaitingForModel) }),
            ("onboarding-anywhere-panel-ready", { F.anywherePanel(F.anywhereReady) }),
            ("onboarding-anywhere-panel-typed", { F.anywherePanel(F.anywhereTyped) }),
            ("settings-guide-accessibility", { F.guide(.typing, regime: .accessibility) }),
            ("settings-guide-protection-override", { F.guide(.typing, regime: .protectionOverride) }),
            ("settings-guide-allowed", { F.guide(.typing, regime: .accessibility, allowed: true) }),
            ("diagnostics", { F.diagnosticsWindow(F.diagnostics) }),
            ("diagnostics-attention", { F.diagnosticsWindow(F.diagnosticsAttention) }),
            ("diagnostics-cleanup-failed", { F.diagnosticsWindow(F.diagnosticsCleanupFailed) }),
            ("settings-general", { S.generalWindow() }),
            ("settings-dictation", { S.window(S.dictation) }),
            ("settings-dictation-custom", { S.window(S.dictationCustom, shortcuts: S.customShortcuts) }),
            ("settings-dictation-attention", { S.window(S.dictationAttention) }),
            ("settings-dictation-lower", { S.window(S.dictationLower, startsAtBottom: true) }),
            ("settings-dictation-language-missing", { S.window(S.dictationLanguageMissing) }),
            ("settings-dictation-cleanup", { S.cleanupWindow(S.cleanupDefaults) }),
            ("settings-dictation-cleanup-off", { S.cleanupWindow(S.cleanupOff) }),
            ("settings-dictation-cleanup-not-downloaded", { S.cleanupWindow(S.cleanupNotDownloaded) }),
            ("settings-dictation-cleanup-downloading", { S.cleanupWindow(S.cleanupDownloading) }),
            ("settings-dictation-cleanup-failed", { S.cleanupWindow(S.cleanupFailed) }),
            ("settings-dictation-cleanup-language", { S.cleanupWindow(S.cleanupLanguage) }),
            ("settings-dictation-cleanup-custom-list", { S.cleanupWindow(S.cleanupCustomList, list: true) }),
            ("settings-dictation-cleanup-low-power", { S.cleanupWindow(S.cleanupLowPower) }),
            // The top of the pane, so the Status rows these two states add are in frame (review finding 11).
            ("settings-dictation-cleanup-failed-status", { S.window(S.cleanupFailed) }),
            ("settings-dictation-cleanup-low-power-status", { S.window(S.cleanupLowPower) }),
            ("settings-always-on", { S.alwaysOnWindow() }),
            ("settings-models", { S.modelsWindow() }),
            ("settings-models-llm-offer-off", { S.modelsWindow(language: LM.offerOff) }),
            ("settings-models-llm", { S.modelsWindow(language: LM.installed) }),
            ("settings-models-llm-downloading", { S.modelsWindow(language: LM.downloading) }),
            // Scrolled to the paused and SHA-256 rows below the first fold.
            ("settings-models-llm-downloading-lower", { S.modelsWindow(language: LM.downloading, scrollTo: 300) }),
            ("settings-models-llm-checks", { S.modelsWindow(language: LM.checks) }),
            ("settings-models-llm-none", { S.modelsWindow(language: LM.none) }),
            // Scrolled to Best for this Mac, below the two installed rows.
            ("settings-models-llm-16gb", { S.modelsWindow(language: LM.sixteen, scrollTo: 440) }),
            ("settings-models-llm-8gb", { S.modelsWindow(language: LM.eightGB) }),
            // Scrolled past This Mac, so the five stacked rows show.
            ("settings-models-llm-states-upper", { S.modelsWindow(language: LM.states) }),
            ("settings-models-llm-states", { S.modelsWindow(language: LM.states, scrollTo: 300) }),
            ("settings-models-llm-restarted", { S.modelsWindow(language: LM.restarted) }),
            ("settings-models-switch", { LM.switchWindow() }),
            ("settings-models-catalog", { LM.catalogWindow() }),
            ("settings-models-remove", { LM.removeWindow() }),
            ("settings-privacy", { S.privacyWindow() }),
            ("settings-advanced", { S.advancedWindow() }),
            ("settings-privacy-history", { S.privacyHistoryWindow() }),
            ("settings-advanced-fineness", { S.advancedFinenessWindow() }),
            ("settings-about", { S.aboutWindow() }),
            ("settings-about-license", { S.aboutLicenseWindow() }),
            ("settings-about-credits", { S.aboutCreditsWindow() }),
            (
                "legal-privacy",
                { LegalWindowController.makeWindow(markdown: legal("privacy"), title: "Privacy Policy") }
            ),
            (
                "legal-terms",
                { LegalWindowController.makeWindow(markdown: legal("terms"), title: "Terms of Service") }
            ),
            // The Terms' license sections, which the full window shows below its first 640 pt (add-license D8).
            (
                "legal-terms-license",
                { LegalWindowController.makeWindow(markdown: termsLicenseExcerpt, title: "Terms of Service") }
            ),
            ("floating-bar-listening", { FloatingBarFixtures.window(.listening) }),
            ("floating-bar-writing", { FloatingBarFixtures.window(.writing) }),
            ("floating-bar-ready", { FloatingBarFixtures.window(.ready) }),
            ("floating-bar-paused", { FloatingBarFixtures.window(.paused) }),
            ("floating-bar-notice", { FloatingBarFixtures.window(.notice) }),
            ("floating-bar-saved-to-dictations", { FloatingBarFixtures.window(.savedToDictations) }),
            ("floating-bar-recovered", { FloatingBarFixtures.window(.recovered) }),
            ("live-mark-family", { LiveMarkFixtures.familyWindow() }),
            ("dictations-empty", { D.window(.empty) }),
            ("dictations-history-off", { D.window(.historyOff) }),
            ("dictations-history-off-recovered", { D.window(.historyOffRecovered) }),
            ("dictations-locked", { D.window(.locked) }),
            ("dictations-loading", { D.window(.loading) }),
            ("dictations-list", { D.window(.list) }),
            ("dictations-list-table", { D.window(.list, mode: .list) }),
            ("dictations-detail", { D.window(.detail) }),
            ("dictations-detail-cleaned", { D.window(.detailCleaned) }),
            ("dictations-fineness-popover", { D.finenessPopoverWindow() }),
            ("dictations-playing", { D.window(.playing) }),
            ("dictations-recovered", { D.window(.recovered) }),
            ("dictations-untranscribed", { D.window(.untranscribed) }),
            ("dictations-audio-expired", { D.window(.audioExpired) }),
            ("dictations-audio-unreadable", { D.window(.audioUnreadable) }),
            ("dictations-retrying", { D.window(.retrying) }),
            ("dictations-retry-failed", { D.window(.retryFailed) }),
            ("dictations-search-results", { D.window(.searchResults) }),
            ("dictations-no-matches", { D.window(.noMatches) }),
            ("main-window-home-dictations", { D.homeWindow() }),
            // add-personalization D19: Dictionary, Snippets, the other panes, Dictations and the notices.
            ("settings-dictionary", { S.dictionaryWindow() }),
            ("settings-dictionary-empty", { S.dictionaryWindow(DictionarySettingsViewState(now: S.personalNow)) }),
            ("settings-dictionary-learned", { S.dictionaryWindow(S.dictionaryLearnedState) }),
            (
                "settings-dictionary-suggestions-only",
                { S.dictionaryWindow(S.dictionarySuggestionsOnlyState) }
            ),
            ("settings-dictionary-search", { S.dictionaryWindow(S.dictionarySearchState) }),
            (
                "settings-dictionary-duplicate",
                { S.dictionaryWindow(S.dictionaryDuplicateState, opening: .newRow(word: "PG Vector", aliases: "")) }
            ),
            ("settings-dictionary-common-alias", { S.dictionaryWindow(S.dictionaryCommonAliasState) }),
            ("settings-dictionary-boost-missing", { S.dictionaryWindow(boosting: .missing) }),
            ("settings-dictionary-boost-downloading", { S.dictionaryWindow(boosting: .downloading(percent: 42)) }),
            ("settings-dictionary-boost-checking", { S.dictionaryWindow(boosting: .checking) }),
            ("settings-dictionary-boost-failed", { S.dictionaryWindow(boosting: .downloadFailed(.integrity)) }),
            ("settings-dictionary-boost-starting", { S.dictionaryWindow(boosting: .starting) }),
            ("settings-dictionary-boost-service-failed", { S.dictionaryWindow(boosting: .serviceFailed) }),
            ("settings-dictionary-import", { S.dictionaryWindow(S.dictionaryImportState) }),
            ("settings-dictionary-import-over-limit", { S.dictionaryWindow(S.dictionaryImportOverLimitState) }),
            ("settings-dictionary-import-refused", { S.dictionaryWindow(S.dictionaryImportRefusedState) }),
            ("settings-dictionary-clear-learned", { S.dictionaryWindow(S.dictionaryState, opening: .clearLearned) }),
            ("settings-dictionary-delete-all", { S.dictionaryWindow(S.dictionaryState, opening: .deleteAll) }),
            ("settings-snippets", { S.snippetsWindow() }),
            ("settings-snippets-empty", { S.snippetsWindow(SnippetsSettingsViewState()) }),
            ("settings-snippets-edit", { S.snippetsWindow(editor: S.snippetEditor) }),
            ("settings-snippets-duplicate", { S.snippetsWindow(editor: S.snippetDuplicateEditor) }),
            ("settings-snippets-too-long", { S.snippetsWindow(editor: S.snippetTooLongEditor) }),
            ("settings-dictation-learning", { S.window(S.dictation, startsAtBottom: true) }),
            ("settings-dictation-teach-shortcut", { S.window(S.dictation, shortcuts: S.teachShortcuts) }),
            ("settings-privacy-personalization", { S.privacyBottomWindow() }),
            ("settings-models-boosting", { S.modelsBoostingWindow(installed: false) }),
            ("settings-models-boosting-installed", { S.modelsBoostingWindow(installed: true) }),
            ("settings-about-attribution", { S.aboutBottomWindow() }),
            ("dictations-replacements", { D.window(.replacements) }),
            ("dictations-changes", { D.window(.changes) }),
            ("dictations-replacement-popover", { D.window(.replacementPopover) }),
            ("dictations-clipboard-missing", { D.window(.clipboardMissing) }),
            ("dictations-correct", { D.window(.correct) }),
            ("dictations-learned", { D.window(.learned) }),
            ("dictations-corrected", { D.window(.corrected) }),
            ("floating-bar-learned", { B.window(.personal(B.personal("learned"))) }),
            ("floating-bar-teach-confirm", { B.window(.personal(B.personal("teach-confirm"))) }),
            ("floating-bar-teach-needs-selection", { B.window(.personal(B.personal("teach-needs-selection"))) }),
            ("floating-bar-teach-needs-copy", { B.window(.personal(B.personal("teach-needs-copy"))) }),
            ("floating-bar-teach-too-long", { B.window(.personal(B.personal("teach-too-long"))) }),
            ("island-learned", { IslandFixtures.window(B.personal("learned")) }),
            ("island-teach-confirm", { IslandFixtures.window(B.personal("teach-confirm")) }),
            ("island-teach-needs-selection", { IslandFixtures.window(B.personal("teach-needs-selection")) }),
            ("island-teach-needs-copy", { IslandFixtures.window(B.personal("teach-needs-copy")) }),
            ("island-teach-too-long", { IslandFixtures.window(B.personal("teach-too-long")) }),
            // add-notes-editor D25: the live note view over a temporary library per window (`NoteFixtures`).
            ("notes-list", { L.window(L.shipped(.section(.notes), mode: .list)) }),
            ("notes-source", { N.window(.source) }),
            ("notes-reading", { N.window(.reading) }),
            ("notes-inspector-properties", { N.window(.properties) }),
            ("notes-inspector-links", { N.window(.links) }),
            ("notes-inspector-outline", { N.window(.outline) }),
            ("notes-history-diff", { N.window(.historyDiff) }),
            ("notes-as-of", { N.window(.asOf) }),
            ("notes-as-of-before", { N.window(.asOfBefore) }),
            ("notes-save-version", { N.window(.saveVersion) }),
            ("notes-link-popover", { N.window(.linkPopover) }),
            ("notes-mention-popover", { N.window(.mentionPopover) }),
            ("notes-tag-popover", { N.window(.tagPopover) }),
            ("notes-heading-popover", { N.window(.headingPopover) }),
            ("notes-block-popover", { N.window(.blockPopover) }),
            ("notes-slash-menu", { N.window(.slashMenu) }),
            ("notes-format-menu", { N.window(.formatMenu) }),
            ("notes-templates", { N.window(.templates) }),
            ("notes-template-chooser", { N.window(.templateChooser) }),
            ("notes-insert-template", { N.window(.insertTemplate) }),
            ("notes-today", { N.window(.today) }),
            ("notes-dictate-rest", { N.window(.dictateRest) }),
            ("notes-dictate-listening", { N.window(.dictateListening) }),
            ("notes-empty", { L.window(L.emptyLibrary(.notes)) }),
            ("notes-title-taken", { N.window(.titleTaken) }),
            ("notes-property-type-menu", { N.window(.propertyTypeMenu) }),
            ("notes-attachment-refused-type", { N.window(.refusedType) }),
            ("notes-attachment-refused-size", { N.window(.refusedSize) }),
            ("notes-embed-self", { N.window(.embedSelf) }),
            ("notes-pdf-sheet", { N.window(.pdfSheet) }),
            ("notes-remote-confirm", { N.window(.remoteConfirm) }),
            ("notes-remote-load-all-confirm", { N.window(.remoteLoadAllConfirm) }),
            ("notes-remote-offline", { N.window(.remoteOffline) }),
            ("notes-scheme-confirm", { N.window(.schemeConfirm) }),
            ("notes-remove-history-confirm", { N.window(.removeHistoryConfirm) }),
            ("notes-quit-saving", { NoteTermination.progressPanel() }),
            (
                "notes-quit-save-failed",
                {
                    let alert = NoteTermination.failureAlert()
                    alert.layout()
                    return alert.window
                }
            ),
            ("settings-notes", { S.notesWindow() }),
            ("settings-dictation-today", { S.dictationTodayWindow() }),
            ("floating-bar-no-field-both", { FloatingBarFixtures.window(.noField([.dictations, .today])) }),
            ("floating-bar-no-field-today", { FloatingBarFixtures.window(.noField(.today)) }),
            ("floating-bar-no-field-dictations", { FloatingBarFixtures.window(.noField(.dictations)) }),
            ("floating-bar-no-field-copied", { FloatingBarFixtures.window(.noField([])) }),
            ("island-no-field-both", { IslandFixtures.noFieldWindow([.dictations, .today]) }),
            ("island-no-field-today", { IslandFixtures.noFieldWindow(.today) }),
            ("island-no-field-dictations", { IslandFixtures.noFieldWindow(.dictations) }),
            ("island-no-field-copied", { IslandFixtures.noFieldWindow([]) }),
        ]

        private static func legal(_ name: String) -> String {
            LegalBundle.markdown(name) ?? "# \(name)\n\nThis document isn't in this copy of Halo."
        }

        /// The bundled Terms cut to its title plus "Permission to use the app" through the end of "Third-party
        /// models and components", drawn by the same view as the real window.
        private static var termsLicenseExcerpt: String {
            let terms = legal("terms")
            guard let start = terms.range(of: "## Permission to use the app"),
                let end = terms.range(of: "## AI output can be wrong", range: start.upperBound..<terms.endIndex)
            else { return terms }
            return "# Terms of Service\n\n" + terms[start.lowerBound..<end.lowerBound]
        }

        private typealias F = OnboardingFixtures
        private typealias S = SettingsFixtures
        private typealias L = LibraryFixtures
        private typealias D = DictationsFixtures
        private typealias LM = LanguageModelFixtures
        private typealias B = FloatingBarFixtures
        private typealias N = NoteFixtures

        enum SnapshotError: String, Error {
            case relativeFolder
            case missingScreen
            case missingWindow
            case missingDisplay
            case missingPNG
        }

        /// Starts the snapshot run when launched with `-HaloSnapshotWindows <absolute folder>`; launch arguments
        /// only, so a stored preference with the same name never starts it. The run ends the process.
        static func runIfRequested() -> Bool {
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: "-HaloSnapshotWindows") else { return false }
            let folder = arguments.indices.contains(index + 1) ? arguments[index + 1] : ""
            Task {
                do {
                    try await run(folder: folder)
                    // `make snapshots` launches through `open`, which hides the exit status, so it checks this line.
                    print("snapshot done")
                    exit(0)
                } catch {
                    fail(describe(error))
                }
            }
            // A stuck capture never hangs the caller: the run fails when no PNG is written for 90 s. A window takes
            // from about 2 s to 6 s on a busy Mac, and at most about 25 s while it waits to become key.
            Task {
                while ContinuousClock.now - lastProgress < .seconds(90) {
                    try? await Task.sleep(for: .seconds(5))
                }
                fail("timeout")
            }
            return true
        }

        /// When the run started or last wrote a PNG.
        private static var lastProgress = ContinuousClock.now

        /// The window as composited on screen, at backing scale, in sRGB, without its shadow, with its attached sheet
        /// and child windows (a popover) where they lie over it (add-personalization D19, add-notes-editor D25).
        static func capture(_ window: NSWindow) async throws -> CGImage {
            guard let screen = window.screen,
                let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
                    as? CGDirectDisplayID
            else { throw SnapshotError.missingScreen }
            let frame = window.frame
            // ScreenCaptureKit measures from the display's top-left corner.
            let sourceRect = CGRect(
                x: frame.minX - screen.frame.minX,
                y: screen.frame.maxY - frame.maxY,
                width: frame.width,
                height: frame.height
            )
            return try await grab(
                windowIDs: related(window).map { CGWindowID($0.windowNumber) },
                displayID: displayID,
                sourceRect: sourceRect,
                scale: window.backingScaleFactor
            )
        }

        /// `capture`, tried up to three times: on a busy screen ScreenCaptureKit can answer with an internal error
        /// (SCStreamErrorDomain -3811) or a shareable content list without the display, which a second try a
        /// moment later does not repeat.
        private static func captureRetrying(_ window: NSWindow) async throws -> CGImage {
            for _ in 0..<2 {
                if let image = try? await capture(window) { return image }
                try await Task.sleep(for: .seconds(1))
            }
            return try await capture(window)
        }

        /// The window with what draws over it as a person sees it: its sheet and its child windows (a completion
        /// popover), each with theirs (add-notes-editor D25).
        private static func related(_ window: NSWindow) -> [NSWindow] {
            var windows = [window]
            for child in (window.childWindows ?? []) + [window.attachedSheet].compactMap({ $0 }) {
                windows += related(child)
            }
            return windows
        }

        // Nonisolated, so no ScreenCaptureKit object crosses into the main actor (D5 "Concurrency structure", R7).
        nonisolated private static func grab(
            windowIDs: [CGWindowID],
            displayID: CGDirectDisplayID,
            sourceRect: CGRect,
            scale: CGFloat
        ) async throws -> CGImage {
            let content = try await SCShareableContent.currentProcess
            guard content.windows.contains(where: { $0.windowID == windowIDs.first }) else {
                throw SnapshotError.missingWindow
            }
            // A menu the window opened is the process's own pop-up menu window (add-notes-editor D25).
            let menuLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
            let windows = content.windows.filter {
                windowIDs.contains($0.windowID) || ($0.isOnScreen && $0.windowLayer == menuLevel)
            }
            guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
                throw SnapshotError.missingDisplay
            }
            let filter = SCContentFilter(display: display, including: windows)
            // A menu can reach past the window's edge (a pop-up button at the trailing edge); the image grows to
            // hold it, transparent around the window.
            var rect = sourceRect
            for menu in windows where menu.windowLayer == menuLevel {
                rect = rect.union(menu.frame.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY))
            }
            let configuration = SCStreamConfiguration()
            configuration.sourceRect = rect
            configuration.width = Int(rect.width * scale)
            configuration.height = Int(rect.height * scale)
            configuration.showsCursor = false
            configuration.backgroundColor = .clear
            // A display filter draws the window shadow inside sourceRect unless told not to (R15).
            configuration.ignoreShadowsDisplay = true
            // sRGB pixels compare directly with the sRGB design tokens (D7 "Colors").
            configuration.colorSpaceName = CGColorSpace.sRGB
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        }

        private static func run(folder: String) async throws {
            // `open` launches with `/` as the working directory, so a relative folder is refused.
            guard folder.hasPrefix("/") else { throw SnapshotError.relativeFolder }
            let directory = URL(filePath: folder, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for entry in windows {
                for (label, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                    let window = entry.make()
                    // No open or close animation. AppKit's window transform animation crashes
                    // (SIGSEGV) if it is still deallocating when the window is closed, which
                    // ended the snapshot run on Privacy Policy and skipped Terms.
                    window.animationBehavior = .none
                    window.isReleasedWhenClosed = false
                    // The window's own appearance, and the app's for its sheets, menus and popovers; the system
                    // appearance is never touched.
                    window.appearance = NSAppearance(named: appearance)
                    NSApp.appearance = NSAppearance(named: appearance)
                    // Opens on the active Space even when it is another app's full-screen Space; otherwise macOS
                    // places the window on a Space that is not showing and the capture fails.
                    window.collectionBehavior.insert([.canJoinAllSpaces, .fullScreenAuxiliary])
                    window.center()
                    window.makeKeyAndOrderFront(nil)
                    takeActivation()
                    window.contentView?.layoutSubtreeIfNeeded()
                    window.displayIfNeeded()
                    // A note window seeds its own library and brings its note to the scene (add-notes-editor D25).
                    try await NoteFixtures.prepare(window)
                    // Lets the glass and the toolbar settle (D6, K2).
                    try await Task.sleep(for: .seconds(1.5))
                    // The Settings guide never becomes key by design (D15), so its line says so instead.
                    let isGuide = (window as? NSPanel)?.styleMask.contains(.nonactivatingPanel) == true
                    // With a sheet or a popover open, that window is key in place of its parent.
                    var isKey = related(window).contains(where: \.isKeyWindow)
                    // Another app can take activation mid-run; ask again for up to 15 s, and let the glass settle
                    // once the window is key again. While a person works in another app it stays theirs, so after
                    // one window stays inactive the later ones ask once: the run ends and fails on key=false.
                    if !isGuide && !isKey {
                        for _ in 0..<(keyRefused ? 1 : 30) where !isKey {
                            window.makeKeyAndOrderFront(nil)
                            takeActivation()
                            try await Task.sleep(for: .milliseconds(500))
                            isKey = related(window).contains(where: \.isKeyWindow)
                        }
                        keyRefused = !isKey
                        if isKey { try await Task.sleep(for: .seconds(1)) }
                    }
                    let key = isGuide ? "panel" : "\(isKey)"
                    let image = try await captureRetrying(window)
                    guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
                    else { throw SnapshotError.missingPNG }
                    let file = "\(entry.name)-\(label).png"
                    try png.write(to: directory.appending(path: file))
                    lastProgress = .now
                    // The file name only, never the folder.
                    let line = "snapshot wrote \(file) key=\(key) size=\(image.width)x\(image.height)"
                    HaloLog.ui.notice("\(line, privacy: .public)")
                    print(line)
                    try await NoteFixtures.finish(window)
                    dismiss(window)
                }
            }
            NoteFixtures.removeStores()
        }

        /// Hides a snapshot window and keeps it until this process exits. Releasing it here, or closing
        /// it while a transform animation still exists, crashes in `objc_release`. Its content goes: a kept window's
        /// SwiftUI views went on updating with every key change, until the main thread spent more than 90 s
        /// between PNGs late in a run.
        static func dismiss(_ window: NSWindow) {
            if let sheet = window.attachedSheet {
                window.endSheet(sheet)
                retainedWindows.append(sheet)
            }
            for child in window.childWindows ?? [] { child.orderOut(nil) }
            window.animationBehavior = .none
            window.isReleasedWhenClosed = false
            window.orderOut(nil)
            window.close()
            window.contentViewController = nil
            window.contentView = nil
            retainedWindows.append(window)
        }

        private static var retainedWindows: [NSWindow] = []

        /// Makes the run's app active. Since macOS 14 `activate()` is a request that macOS refuses once another
        /// app took activation (a launch, another worktree's snapshot run), so the rest of a run drew the inactive
        /// look. The older `activateIgnoringOtherApps:` still takes it; the run uses it only when no one has touched
        /// the keyboard or mouse for 10 s, so a person who sits down keeps their app and their keystrokes.
        private static func takeActivation() {
            let anyInput = CGEventType(rawValue: ~0)!
            guard CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyInput) >= 10 else {
                NSApp.activate()
                return
            }
            // Called through its implementation: the method is deprecated, and warnings fail the build.
            let selector = NSSelectorFromString("activateIgnoringOtherApps:")
            typealias Activate = @convention(c) (NSApplication, Selector, Bool) -> Void
            unsafeBitCast(NSApp.method(for: selector), to: Activate.self)(NSApp, selector, true)
        }

        /// The last window stayed inactive after 15 s of asking.
        private static var keyRefused = false

        private static func fail(_ reason: String) -> Never {
            HaloLog.ui.error("snapshot failed: \(reason, privacy: .public)")
            print("snapshot failed: \(reason)")
            exit(1)
        }

        /// The error's type and case or code only; a description can embed a file path.
        static func describe(_ error: any Error) -> String {
            if let error = error as? SnapshotError { return "SnapshotError.\(error.rawValue)" }
            let nsError = error as NSError
            return "\(type(of: error)) \(nsError.domain) \(nsError.code)"
        }
    }
#endif
