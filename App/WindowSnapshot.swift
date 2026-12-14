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
            ("library-shipping-meetings", { L.window(L.meetingsRecording) }),
            ("library-shipping-meetings-empty", { L.window(L.emptyLibrary(.meetings)) }),
            ("library-shipping-trash-meetings", { L.window(L.shipped(.section(.trash))) }),
            ("library-shipping-home-voiceover", { L.window(L.voiceOver(L.shipped())) }),
            ("library-shipping-home-empty-voiceover", { L.window(L.voiceOver(L.emptyLibrary(.home))) }),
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
            ("library-shipping-out-of-space", { L.window(L.outOfSpace) }),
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
            ("dictations-out-of-space", { D.window(.outOfSpace) }),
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
            (
                "floating-bar-meeting-recording",
                { FloatingBarFixtures.window(.meeting(.recording(elapsed: 754, level: -18))) }
            ),
            ("floating-bar-meeting-paused", { FloatingBarFixtures.window(.meeting(.paused(elapsed: 754))) }),
            ("floating-bar-meeting-offer", { notice(.offer(appName: "Zoom")) }),
            // The same three in the production `FloatingBarPanel` host (issue #118).
            (
                "floating-bar-meeting-panel-recording",
                { FloatingBarFixtures.panel(.meeting(.recording(elapsed: 754, level: -18))) }
            ),
            ("floating-bar-meeting-panel-paused", { FloatingBarFixtures.panel(.meeting(.paused(elapsed: 754))) }),
            (
                "floating-bar-meeting-panel-offer",
                { FloatingBarFixtures.panel(.meetingNotice(.offer(appName: "Zoom"))) }
            ),
            ("floating-bar-meeting-stopped-call-ended", { notice(.stopped(.callEnded, nobodySpoke: false)) }),
            ("floating-bar-meeting-stopped-calendar-ended", { notice(.stopped(.calendarEnded, nobodySpoke: false)) }),
            ("floating-bar-meeting-stopped-silence", { notice(.stopped(.silence, nobodySpoke: false)) }),
            ("floating-bar-meeting-stopped-no-one-spoke", { notice(.stopped(.silence, nobodySpoke: true)) }),
            ("floating-bar-meeting-stopped-sleep", { notice(.stopped(.sleep, nobodySpoke: false)) }),
            ("floating-bar-meeting-stopped-disk-full", { notice(.stopped(.diskFull, nobodySpoke: false)) }),
            ("floating-bar-meeting-stopped-save-failed", { notice(.stopped(.saveFailed, nobodySpoke: false)) }),
            ("floating-bar-meeting-others-silent", { notice(.othersSilent) }),
            ("floating-bar-meeting-others-unavailable", { notice(.othersUnavailable) }),
            ("floating-bar-meeting-consent-reminder", { notice(.consentReminder) }),
            ("floating-bar-meeting-recovered", { notice(.recovered(count: 1)) }),
            ("floating-bar-meeting-disk-low", { notice(.diskLow(freeBytes: 1_540_000_000)) }),
            ("floating-bar-meeting-disk-too-low", { notice(.diskTooLow) }),
            ("floating-bar-meeting-microphone-unavailable", { notice(.microphoneUnavailable) }),
            ("floating-bar-meeting-presenting-hint", { notice(.presentingHint(chord: nil)) }),
            ("meeting-recording", { M.window(.recording) }),
            ("meeting-paused", { M.window(.paused) }),
            ("meeting-empty", { M.window(.empty) }),
            ("meeting-final", { M.window(.final) }),
            ("meeting-my-side-only", { M.window(.mySideOnly) }),
            ("meeting-writing", { M.window(.writing) }),
            ("meeting-writing-long", { M.window(.writingLong) }),
            ("meeting-failed", { M.window(.failed) }),
            ("meeting-language-note", { M.window(.languageNote) }),
            ("meeting-echo-note", { M.window(.echoNote) }),
            ("meeting-delete-confirmation", { M.window(.final, dialog: .delete) }),
            ("meeting-rename-call-audio", { M.window(.final, dialog: .renameCallAudio) }),
            ("meeting-setup-consent", { M.window(.consent) }),
            ("meeting-setup-not-requested", { M.window(.notRequested) }),
            ("meeting-setup-waiting", { M.window(.waiting) }),
            ("meeting-setup-granted", { M.window(.granted) }),
            ("meeting-setup-skipped", { M.window(.skipped) }),
            ("meeting-setup-calendar", { M.window(.calendar) }),
            ("meeting-setup-models", { M.window(.models) }),
            ("settings-meetings", { S.meetingsWindow(installed: false) }),
            ("settings-meetings-installed", { S.meetingsWindow(installed: true) }),
            ("settings-meetings-top", { S.meetingsWindow(installed: false, atTop: true) }),
            ("settings-privacy-meetings", { S.privacyMeetingsWindow(shortening: false) }),
            ("settings-privacy-meetings-shorten", { S.privacyMeetingsWindow(shortening: true) }),
            // add-onboarding-shortcuts D15: the Shortcuts step, Complete, Try it, the Keyboard Shortcuts window,
            // Settings and Diagnostics with Control and Option.
            ("onboarding-shortcuts", { F.shortcutsWindow(F.shortcutsDefault) }),
            ("onboarding-shortcuts-pressed", { F.shortcutsWindow(F.shortcutsPressed) }),
            ("onboarding-shortcuts-writing", { F.shortcutsWindow(F.shortcutsWriting) }),
            ("onboarding-shortcuts-locked", { F.shortcutsWindow(F.shortcutsLocked) }),
            ("onboarding-shortcuts-practiced", { F.shortcutsWindow(F.shortcutsPracticed) }),
            ("onboarding-shortcuts-reduce-motion", { F.shortcutsWindow(F.shortcutsReduceMotion) }),
            ("onboarding-shortcuts-globe", { F.shortcutsWindow(F.shortcutsGlobe) }),
            ("onboarding-shortcuts-voiceover", { F.shortcutsWindow(F.shortcutsVoiceOver) }),
            ("onboarding-shortcuts-taken", { F.shortcutsWindow(F.shortcutsTaken) }),
            ("onboarding-shortcuts-other-app", { F.shortcutsWindow(F.shortcutsOtherApp) }),
            ("onboarding-shortcuts-recording", { F.shortcutsWindow(F.shortcutsRecording, focusRecorder: true) }),
            ("onboarding-shortcuts-refused", { F.shortcutsWindow(F.shortcutsRefused, refused: F.refusal) }),
            ("onboarding-shortcuts-right-option", { F.shortcutsWindow(F.shortcutsRightOption) }),
            ("onboarding-shortcuts-tap", { F.shortcutsWindow(F.shortcutsTap) }),
            ("onboarding-complete-shortcuts", { F.completeShortcutsWindow() }),
            ("onboarding-try-it-right-option", { F.window(F.tryRightOption) }),
            ("shortcut-sheet", { F.shortcutSheetWindow(F.sheet()) }),
            ("shortcut-sheet-custom", { F.shortcutSheetWindow(F.customSheet) }),
            ("shortcut-sheet-not-set", { F.shortcutSheetWindow(F.notSetSheet) }),
            ("shortcut-sheet-voiceover", { F.shortcutSheetWindow(F.voiceOverSheet) }),
            ("settings-dictation-control-option", { S.window(S.dictationControlOption) }),
            ("diagnostics-control-option", { F.diagnosticsWindow(F.diagnosticsControlOption) }),
            ("diagnostics-voiceover", { F.diagnosticsWindow(F.diagnosticsVoiceOver) }),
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
            ("settings-snippets-typed-shortcut", { S.snippetsWindow(editor: S.snippetTypedShortcutEditor) }),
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
            ("floating-bar-not-saved", { B.window(.personal(B.personal("not-saved-out-of-space"))) }),
            ("island-learned", { IslandFixtures.window(B.personal("learned")) }),
            ("island-teach-confirm", { IslandFixtures.window(B.personal("teach-confirm")) }),
            ("island-teach-needs-selection", { IslandFixtures.window(B.personal("teach-needs-selection")) }),
            ("island-teach-needs-copy", { IslandFixtures.window(B.personal("teach-needs-copy")) }),
            ("island-teach-too-long", { IslandFixtures.window(B.personal("teach-too-long")) }),
            ("island-not-saved", { IslandFixtures.window(B.personal("not-saved-out-of-space")) }),
            // Dictations held for Paste Last (add-notch-island "Held dictation ending").
            ("island-held-switched-apps", { IslandFixtures.window(IslandHold.focusChanged) }),
            ("island-held-paused-too-long", { IslandFixtures.window(IslandHold.pausedTooLong) }),
            ("island-held-interrupted", { IslandFixtures.window(IslandHold.interrupted) }),
            ("island-held-password-field", { IslandFixtures.window(IslandHold.secureField) }),
        ]

        private static func notice(_ notice: MeetingNotice) -> NSWindow {
            FloatingBarFixtures.window(.meetingNotice(notice))
        }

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
        private typealias M = MeetingFixtures
        private typealias LM = LanguageModelFixtures
        private typealias B = FloatingBarFixtures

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
            // A stuck capture never hangs the caller. Each window takes about 1.6 s per appearance, so the limit
            // grows with the registry.
            Task {
                try? await Task.sleep(for: .seconds(60 + windows.count * 2 * 4))
                fail("timeout")
            }
            return true
        }

        /// The window as composited on screen, at backing scale, in sRGB, without its shadow, with its attached sheet
        /// and child windows (a popover) where they lie over it (add-personalization D19).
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
            let attached = [window.attachedSheet].compactMap { $0 } + (window.childWindows ?? [])
            return try await grab(
                windowIDs: ([window] + attached).map { CGWindowID($0.windowNumber) },
                displayID: displayID,
                sourceRect: sourceRect,
                scale: window.backingScaleFactor
            )
        }

        // Nonisolated, so no ScreenCaptureKit object crosses into the main actor (D5 "Concurrency structure", R7).
        nonisolated private static func grab(
            windowIDs: [CGWindowID],
            displayID: CGDirectDisplayID,
            sourceRect: CGRect,
            scale: CGFloat
        ) async throws -> CGImage {
            let content = try await SCShareableContent.currentProcess
            let scWindows = content.windows.filter { windowIDs.contains($0.windowID) }
            guard scWindows.contains(where: { $0.windowID == windowIDs.first }) else {
                throw SnapshotError.missingWindow
            }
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

        /// `-HaloSnapshotOnly <prefix>[,<prefix>...]` limits a run to the entries whose names start with one of the
        /// prefixes, for re-checking one surface; `make snapshots` never passes it, so the full run stays the gate.
        static var selectedWindows: [(name: String, make: @MainActor () -> NSWindow)] {
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: "-HaloSnapshotOnly"), arguments.indices.contains(index + 1)
            else { return windows }
            let prefixes = arguments[index + 1].split(separator: ",").map(String.init)
            return windows.filter { entry in prefixes.contains { entry.name.hasPrefix($0) } }
        }

        private static func run(folder: String) async throws {
            // `open` launches with `/` as the working directory, so a relative folder is refused.
            guard folder.hasPrefix("/") else { throw SnapshotError.relativeFolder }
            let directory = URL(filePath: folder, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for entry in selectedWindows {
                for (label, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                    let window = entry.make()
                    // No open or close animation. AppKit's window transform animation crashes
                    // (SIGSEGV) if it is still deallocating when the window is closed, which
                    // ended the snapshot run on Privacy Policy and skipped Terms.
                    window.animationBehavior = .none
                    window.isReleasedWhenClosed = false
                    // The window's own appearance; the system appearance is never touched.
                    window.appearance = NSAppearance(named: appearance)
                    // A child panel (the production bar host) follows the app, not its parent, so it is set too.
                    for child in window.childWindows ?? [] { child.appearance = window.appearance }
                    // Opens on the active Space even when it is another app's full-screen Space; otherwise macOS
                    // places the window on a Space that is not showing and the capture fails.
                    window.collectionBehavior.insert([.canJoinAllSpaces, .fullScreenAuxiliary])
                    window.center()
                    window.makeKeyAndOrderFront(nil)
                    NSApp.activate()
                    window.contentView?.layoutSubtreeIfNeeded()
                    window.displayIfNeeded()
                    // Lets the glass and the toolbar settle (D6, K2).
                    try await Task.sleep(for: .seconds(1.5))
                    // The Settings guide never becomes key by design (D15), so its line says so instead.
                    let isGuide = (window as? NSPanel)?.styleMask.contains(.nonactivatingPanel) == true
                    // With a sheet or a popover open, that window is key in place of its parent.
                    let attached = [window.attachedSheet].compactMap { $0 } + (window.childWindows ?? [])
                    let isKey = window.isKeyWindow || attached.contains(where: \.isKeyWindow)
                    let key = isGuide ? "panel" : "\(isKey)"
                    let image = try await capture(window)
                    guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
                    else { throw SnapshotError.missingPNG }
                    let file = "\(entry.name)-\(label).png"
                    try png.write(to: directory.appending(path: file))
                    // The file name only, never the folder.
                    let line = "snapshot wrote \(file) key=\(key) size=\(image.width)x\(image.height)"
                    HaloLog.ui.notice("\(line, privacy: .public)")
                    print(line)
                    dismiss(window)
                }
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
        static func describe(_ error: any Error) -> String {
            if let error = error as? SnapshotError { return "SnapshotError.\(error.rawValue)" }
            let nsError = error as NSError
            return "\(type(of: error)) \(nsError.domain) \(nsError.code)"
        }
    }
#endif
