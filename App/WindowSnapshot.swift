#if DEBUG
    import AppKit
    import Darwin
    import HaloCore
    import HaloUI
    import ScreenCaptureKit

    @MainActor
    protocol SnapshotPlacement {
        func place(on screen: NSScreen)
    }

    extension SnapshotGeometry {
        static func place(_ window: NSWindow, on screen: NSScreen?) {
            if let fixture = window as? SnapshotPlacement, let screen {
                fixture.place(on: screen)
            } else {
                window.center()
            }
        }
    }

    /// Debug-only whole-window snapshots: renders each registered window in light and dark to PNG as the window
    /// server composites it, through ScreenCaptureKit's no-consent path for the app's own windows, then exits
    /// (fix-main-window-chrome D5, D6).
    @MainActor
    enum WindowSnapshot {
        struct Entry {
            let name: String
            let make: @MainActor () -> NSWindow
            var afterShow: (@MainActor (NSWindow) throws -> (@MainActor () -> Void))?
        }

        static let windows =
            standaloneWindows.map { Entry(name: $0.name, make: $0.make) } + [
                Entry(
                    name: "calendar-popover-go-to-date-empty", make: { CalendarSnapshotFixture.makeWindow() },
                    afterShow: CalendarSnapshotFixture.openGoToDate),
                Entry(
                    name: "calendar-popover-go-to-date-typed",
                    make: { CalendarSnapshotFixture.makeWindow(typed: true) },
                    afterShow: CalendarSnapshotFixture.openGoToDate),
            ]

        // Later UI changes add their windows here, one line each, with a lowercase hyphenated name. Windows show
        // fixed content only, never the user's data, since the PNGs are attached to reviews.
        private static let standaloneWindows: [(name: String, make: @MainActor () -> NSWindow)] = [
            ("main-window", { MainWindowController.makeWindow() }),
            ("library-shipping-home-timeline", { L.window(L.shipped()) }),
            ("library-shipping-home-list", { L.window(L.shipped(mode: .list)) }),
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
            // add-date-picker D16
            ("date-picker-fields", { DatePickerFixtures.fields() }),
            ("date-picker-date", { DatePickerFixtures.single(mode: .date) }),
            ("date-picker-date-time", { DatePickerFixtures.single() }),
            ("date-picker-date-time-24h", { DatePickerFixtures.single(twentyFourHour: true) }),
            ("date-picker-date-time-remove", { DatePickerFixtures.single(optional: true) }),
            ("date-picker-empty-optional", { DatePickerFixtures.single(optional: true, empty: true) }),
            ("date-picker-typed", { DatePickerFixtures.single(sample: .typed) }),
            ("date-picker-typed-pending", { DatePickerFixtures.single(mode: .date, sample: .pending) }),
            ("date-picker-typed-unreadable", { DatePickerFixtures.single(sample: .unreadable) }),
            ("date-picker-typed-rolled", { DatePickerFixtures.single(optional: true, empty: true, sample: .rolled) }),
            ("date-picker-typed-time-only", { DatePickerFixtures.single(sample: .timeOnly) }),
            ("date-picker-time-zone", { DatePickerFixtures.single(sample: .timeZone) }),
            ("date-picker-time-error", { DatePickerFixtures.single(sample: .timeError) }),
            ("date-picker-month-four-rows", { DatePickerFixtures.grid(.fourRows) }),
            ("date-picker-month-six-rows", { DatePickerFixtures.grid(.sixRows) }),
            ("date-picker-hover", { DatePickerFixtures.grid(.hover) }),
            ("date-picker-focused-day", { DatePickerFixtures.grid(.focus) }),
            ("date-picker-flipped", { DatePickerFixtures.edge(.bottom) }),
            ("date-picker-edge-shifted", { DatePickerFixtures.edge(.right) }),
            ("date-picker-edge-left", { DatePickerFixtures.edge(.left) }),
            ("date-picker-nested", { DatePickerFixtures.nested() }),
            ("date-picker-contrast", { DatePickerFixtures.contrast() }),
            ("date-picker-range-contrast", { DatePickerFixtures.rangeContrast() }),
            ("date-picker-range-dragging", { DatePickerFixtures.range(.dragging) }),
            ("date-picker-range-across-months", { DatePickerFixtures.range(.acrossMonths) }),
            ("date-picker-range-typed", { DatePickerFixtures.range(.typed) }),
            ("date-picker-range-unreadable", { DatePickerFixtures.range(.unreadable) }),
            ("onboarding-welcome", { F.window(F.welcome) }),
            ("onboarding-microphone", { F.window(F.microphone) }),
            ("onboarding-microphone-waiting", { F.window(F.microphoneWaiting) }),
            ("onboarding-microphone-granted", { F.window(F.microphoneGranted) }),
            ("onboarding-microphone-no-sound", { F.window(F.microphoneNoSound) }),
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

        private enum SnapshotError: String, Error {
            case relativeFolder
            case missingScreen
            case missingWindow
            case missingDisplay
            case emptyCapture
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
            // A stuck capture never hangs the caller. Each window takes about 1.6 s per appearance, so the limit
            // grows with the registry.
            Task {
                try? await Task.sleep(for: .seconds(60 + windows.count * 2 * 4))
                fail("timeout")
            }
            return true
        }

        /// The window and its visible attachments as composited on its display, at backing scale in sRGB,
        /// clipped to the display and without shadows.
        static func capture(_ window: NSWindow, requiredChildCount: Int = 0) async throws -> CGImage {
            guard let screen = window.screen,
                let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
                    as? CGDirectDisplayID
            else { throw SnapshotError.missingScreen }
            let capture = SnapshotGeometry.capture(window, on: screen.frame)
            guard !capture.sourceRect.isEmpty else { throw SnapshotError.emptyCapture }
            return try await grab(
                windowIDs: capture.windows.map { CGWindowID($0.windowNumber) },
                requiredChildCount: requiredChildCount,
                displayID: displayID,
                sourceRect: capture.sourceRect,
                scale: window.backingScaleFactor
            )
        }

        // Nonisolated, so no ScreenCaptureKit object crosses into the main actor (D5 "Concurrency structure", R7).
        nonisolated private static func grab(
            windowIDs: [CGWindowID],
            requiredChildCount: Int,
            displayID: CGDirectDisplayID,
            sourceRect: CGRect,
            scale: CGFloat
        ) async throws -> CGImage {
            let content = try await SCShareableContent.currentProcess
            let scWindows = content.windows.filter { windowIDs.contains($0.windowID) }
            let hasRequiredWindows = SnapshotGeometry.hasRequiredWindows(
                windowIDs, available: Set(scWindows.map(\.windowID)), requiredChildCount: requiredChildCount
            )
            guard hasRequiredWindows else { throw SnapshotError.missingWindow }
            guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
                throw SnapshotError.missingDisplay
            }
            let filter = SCContentFilter(display: display, including: scWindows)
            let configuration = SCStreamConfiguration()
            configuration.sourceRect = sourceRect
            configuration.width = Int(sourceRect.width * scale)
            configuration.height = Int(sourceRect.height * scale)
            configuration.showsCursor = false
            configuration.backgroundColor = .clear
            // A display filter draws the window shadow inside sourceRect unless told not to (R15).
            configuration.ignoreShadowsDisplay = true
            // sRGB pixels compare directly with the sRGB design tokens (D7 "Colors").
            configuration.colorSpaceName = CGColorSpace.sRGB
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        }

        /// Show the parent first, then let the entry attach its native popover. The hook returns its cleanup.
        static func show(
            _ window: NSWindow, entry: Entry, appearance: NSAppearance.Name
        ) async throws -> (@MainActor () -> Void)? {
            // Closing a window with a transform animation still in flight can crash.
            window.animationBehavior = .none
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: appearance)
            // Join the active Space even if another app is full-screen.
            window.collectionBehavior.insert([.canJoinAllSpaces, .fullScreenAuxiliary])
            SnapshotGeometry.place(window, on: NSScreen.main)
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            // Lets the glass and the toolbar settle (D6, K2).
            try await Task.sleep(for: .seconds(1.5))
            guard let cleanup = try entry.afterShow?(window) else { return nil }
            do {
                try await Task.sleep(for: .milliseconds(350))
                return cleanup
            } catch {
                cleanup()
                throw error
            }
        }

        static func keyStatus(_ window: NSWindow) -> String {
            if (window as? NSPanel)?.styleMask.contains(.nonactivatingPanel) == true { return "panel" }
            let isKey = SnapshotGeometry.visibleTree(rootedAt: window).contains(where: \.isKeyWindow)
            return "\(isKey)"
        }

        static func prepareOutputDirectory(_ folder: String) throws -> URL {
            // `open` launches with `/` as the working directory, so a relative folder is refused.
            guard folder.hasPrefix("/") else { throw SnapshotError.relativeFolder }
            // A trailing slash can make mkdir follow a dangling final symlink on macOS.
            let path = folder.lastIndex(where: { $0 != "/" }).map { String(folder[...$0]) } ?? "/"
            // Claim the leaf in one operation. Foundation's intermediate-directory creation accepts an existing leaf.
            guard mkdir(path, 0o700) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            return URL(filePath: path, directoryHint: .isDirectory)
        }

        private static func run(folder: String) async throws {
            let directory = try prepareOutputDirectory(folder)
            for entry in windows {
                for (label, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                    let window = entry.make()
                    defer { dismiss(window) }
                    let closePopover = try await show(window, entry: entry, appearance: appearance)
                    defer { closePopover?() }
                    let key = keyStatus(window)
                    let childCount = entry.afterShow == nil ? requiredChildCount(for: entry.name) : 1
                    let image = try await capture(window, requiredChildCount: childCount)
                    guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
                    else { throw SnapshotError.missingPNG }
                    let file = "\(entry.name)-\(label).png"
                    try png.write(to: directory.appending(path: file), options: .withoutOverwriting)
                    // The file name only, never the folder.
                    var line = "snapshot wrote \(file) key=\(key) size=\(image.width)x\(image.height)"
                    if let child = window.childWindows?.first(where: \.isVisible) {
                        let size = child.frame.size
                        line += " popover=\(Int(size.width))x\(Int(size.height))"
                    }
                    HaloLog.ui.notice("\(line, privacy: .public)")
                    print(line)
                }
            }
        }

        private static func requiredChildCount(for name: String) -> Int {
            switch name {
            case "date-picker-fields": 0
            case "date-picker-nested": 2
            case "library-shipping-lens-custom": 1
            default: name.hasPrefix("date-picker-") ? 1 : 0
            }
        }

        /// Hides a snapshot window and keeps it until this process exits. Releasing it here, or closing
        /// it while a transform animation still exists, crashes in `objc_release`.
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
            retainedWindows.append(window)
        }

        private static var retainedWindows: [NSWindow] = []

        private static func fail(_ reason: String) -> Never {
            HaloLog.ui.error("snapshot failed: \(reason, privacy: .public)")
            print("snapshot failed: \(reason)")
            exit(1)
        }

        /// The error's type and case or code only; a description can embed a file path.
        private static func describe(_ error: any Error) -> String {
            if let error = error as? SnapshotError { return "SnapshotError.\(error.rawValue)" }
            let nsError = error as NSError
            return "\(type(of: error)) \(nsError.domain) \(nsError.code)"
        }
    }
#endif
