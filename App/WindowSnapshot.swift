#if DEBUG
    import AppKit
    import HaloCore
    import HaloUI
    import ScreenCaptureKit
    import SwiftUI

    /// Debug-only whole-window snapshots: renders each registered window in light and dark to PNG as the window
    /// server composites it, through ScreenCaptureKit's no-consent path for the app's own windows, then exits
    /// (fix-main-window-chrome D5, D6).
    @MainActor
    enum WindowSnapshot {
        // Later UI changes add their windows here, one line each, with a lowercase hyphenated name. Windows show
        // fixed content only, never the user's data, since the PNGs are attached to reviews.
        typealias Entry = (name: String, make: @MainActor () -> NSWindow)

        static let windows: [Entry] = fixed + notch + AskFixtures.entries

        /// The notch states (improve-notch-island task 15.1), one entry each, named `notch-<state>`.
        private static let notch = NotchFixtures.names.map { name -> Entry in
            (name: "notch-\(name)", make: { NotchFixtures.window(name) })
        }

        private static let fixed: [Entry] = [
            (
                "ask-quit-alert",
                {
                    let alert = AskQuit.makeAlert()
                    alert.layout()
                    return alert.window
                }
            ),
            (
                "ask-quit-save-failed",
                {
                    let alert = AskQuit.makeSaveFailedAlert()
                    alert.layout()
                    return alert.window
                }
            ),
            ("main-window", { MainWindowController.makeWindow() }),
            ("ask-model-check-failed", { askModelCheckFailedWindow() }),
            ("ask-not-enough-memory", { askMemoryRefusalWindow() }),
            ("ask-citation-play", { askCitationPlayWindow() }),
            ("ask-all-chats", { askAllChatsWindow() }),
            ("ask-landing", { askLandingWindow(chats: true) }),
            ("ask-landing-first-chat", { askLandingWindow(chats: false) }),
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
            ("library-alert-empty-trash", { L.window(L.emptyingTrash) }),
            ("library-trash-mixed", { L.window(L.trashMixed) }),
            ("library-trash-dictations", { L.window(L.trashDictations) }),
            ("library-delete-immediately", { L.alert(.deleteImmediately(rowIDs: ["dictation:dictation-1"])) }),
            ("library-rail-now", { L.window(L.railNow) }),
            ("library-rail-past", { L.window(L.railPast) }),
            ("library-rail-gap", { L.window(L.railGap) }),
            ("library-rail-single", { L.window(L.railSingle) }),
            ("library-rail-today-empty", { L.window(L.railTodayEmpty) }),
            ("library-rail-listening", { L.window(L.railListening) }),
            ("library-rail-kinds", { L.window(L.railKinds) }),
            ("library-rail-selected", { L.window(L.railSelected) }),
            ("library-rail-past-range", { L.window(L.railPastRange) }),
            ("library-calendar-week-span", { L.window(L.calendarWeekSpan) }),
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
            ("onboarding-ledger-checking", { F.window(F.ledger(F.checking)) }),
            ("onboarding-ledger-ready", { F.window(F.ledger(F.ready)) }),
            ("onboarding-ledger-failed", { F.window(F.ledger(F.failed)) }),
            ("onboarding-ledger-check-failed-fallback-passed", { F.window(F.ledger(F.checkFailedFallbackPassed)) }),
            ("onboarding-ledger-check-failed-apple", { F.window(F.ledger(F.checkFailedApple)) }),
            ("onboarding-ledger-check-failed-no-fallback", { F.window(F.ledger(F.checkFailedNoFallback)) }),
            ("onboarding-ledger-fallback-checking", { F.window(F.ledger(F.fallbackChecking)) }),
            ("onboarding-ledger-fallback-failed", { F.window(F.ledger(F.fallbackFailed)) }),
            ("onboarding-ledger-cleanup-check-failed", { F.window(F.ledger(F.cleanupCheckFailed)) }),
            ("onboarding-try-checking", { F.window(F.tryChecking) }),
            ("onboarding-try-waiting-v2", { F.window(F.tryWaitingV2) }),
            ("onboarding-try-check-failed-fallback", { F.window(F.tryCheckFailedFallback) }),
            ("onboarding-complete", { F.window(F.complete) }),
            ("onboarding-complete-check-pending", { F.window(F.completeCheckPending) }),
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
            ("diagnostics-copied", { F.diagnosticsWindow(F.diagnosticsCopied) }),
            ("diagnostics-hidden-icon", { F.tallDiagnosticsWindow(F.diagnosticsHiddenIcon) }),
            ("settings-general", { S.generalWindow() }),
            ("settings-general-updates", { S.generalUpdatesWindow(offline: false) }),
            ("settings-general-updates-offline", { S.generalUpdatesWindow(offline: true) }),
            ("settings-general-notices", { S.generalNoticesWindow() }),
            ("settings-general-notices-hidden-icon", { S.generalNoticesWindow(iconHidden: true) }),
            ("settings-dictation-notch", { S.notchWindow() }),
            ("settings-dictation-notch-history-off", { S.notchWindow(historyOn: false) }),
            ("settings-dictation-shortcuts-notch", { S.notchShortcutsWindow() }),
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
            ("ask-settings-defaults", { S.askDefaultsWindow() }),
            ("ask-settings-models", { S.askModelsWindow() }),
            ("ask-settings-web-searxng", { S.askWebWindow(.searxng) }),
            ("ask-settings-web-exa", { S.askWebWindow(.exa) }),
            ("ask-settings-keep-question", { S.askRetentionWindow() }),
            ("ask-settings-delete-all", { S.askDeleteAllWindow() }),
            ("ask-settings-chord-refused", { S.askChordRefusedWindow() }),
            ("settings-models", { S.modelsWindow() }),
            ("settings-models-llm-offer-off", { S.modelsWindow(language: LM.offerOff) }),
            ("settings-models-llm", { S.modelsWindow(language: LM.installed) }),
            ("settings-models-llm-downloading", { S.modelsWindow(language: LM.downloading) }),
            // Scrolled to the paused and SHA-256 rows below the first fold.
            ("settings-models-llm-downloading-lower", { S.modelsWindow(language: LM.downloading, scrollTo: 300) }),
            ("settings-models-llm-checks", { S.modelsWindow(language: LM.checks) }),
            ("settings-models-llm-none", { S.modelsWindow(language: LM.none) }),
            ("settings-models-ask-get-model", { S.askGetModelWindow() }),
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
            ("settings-models-remove-speech", { S.modelsRemoveSpeechWindow() }),
            ("settings-models-discard", { LM.discardWindow() }),
            ("settings-privacy", { S.privacyWindow() }),
            ("settings-advanced", { S.advancedWindow() }),
            ("settings-advanced-copied", { S.advancedCopiedWindow() }),
            ("settings-privacy-history", { S.privacyHistoryWindow() }),
            ("settings-privacy-trashed", { S.privacyTrashedWindow() }),
            ("settings-advanced-fineness", { S.advancedFinenessWindow() }),
            ("settings-about", { S.aboutWindow() }),
            ("settings-about-license", { S.aboutLicenseWindow() }),
            ("settings-about-credits", { S.aboutCreditsWindow() }),
            ("settings-about-acknowledgements", { S.aboutAcknowledgementsWindow() }),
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
            ("floating-bar-listening-hour", { FloatingBarFixtures.window(.listeningHour) }),
            ("floating-bar-writing", { FloatingBarFixtures.window(.writing) }),
            ("floating-bar-ready", { FloatingBarFixtures.window(.ready) }),
            ("floating-bar-paused", { FloatingBarFixtures.window(.paused) }),
            ("floating-bar-notice", { FloatingBarFixtures.window(.notice) }),
            ("floating-bar-saved-to-dictations", { FloatingBarFixtures.window(.savedToDictations) }),
            ("floating-bar-recovered", { FloatingBarFixtures.window(.recovered) }),
            ("floating-bar-getting-ready", { FloatingBarFixtures.window(.gettingReady) }),
            ("floating-bar-notice-d12", { FloatingBarFixtures.window(.noticeD12) }),
            ("floating-bar-notice-b2-long", { FloatingBarFixtures.window(.noticeB2Long) }),
            ("floating-bar-notice-d5-word", { FloatingBarFixtures.window(.noticeD5Word) }),
            ("floating-bar-notice-m4", { FloatingBarFixtures.window(.noticeM4) }),
            ("floating-bar-ptt-hidden-indicator", { FloatingBarFixtures.window(.pttHiddenIndicator) }),
            ("live-mark-family", { LiveMarkFixtures.familyWindow() }),
            ("floating-bar-secure-field", { FloatingBarFixtures.window(.secureField) }),
            ("dictations-empty", { D.window(.empty) }),
            ("dictations-history-off", { D.window(.historyOff) }),
            ("dictations-history-off-recovered", { D.window(.historyOffRecovered) }),
            ("dictations-locked", { D.window(.locked) }),
            ("dictations-out-of-space", { D.window(.outOfSpace) }),
            ("dictations-loading", { D.window(.loading) }),
            ("dictations-unavailable", { D.window(.unavailable) }),
            ("dictations-list", { D.window(.list) }),
            ("dictations-list-table", { D.window(.list, mode: .list) }),
            ("dictations-list-delete", { D.window(.list, deleting: true) }),
            ("dictations-moved-to-trash", { D.movedToTrashWindow() }),
            ("dictations-detail", { D.window(.detail) }),
            ("dictations-detail-delete", { D.window(.detail, deleting: true) }),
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
            // Every meeting notice but the offer is a toast (#116).
            (
                "notification-toast-meeting-stopped-call-ended",
                { meetingToast(.stopped(.callEnded, nobodySpoke: false)) }
            ),
            (
                "notification-toast-meeting-stopped-calendar-ended",
                { meetingToast(.stopped(.calendarEnded, nobodySpoke: false)) }
            ),
            ("notification-toast-meeting-stopped-silence", { meetingToast(.stopped(.silence, nobodySpoke: false)) }),
            (
                "notification-toast-meeting-stopped-no-one-spoke",
                { meetingToast(.stopped(.silence, nobodySpoke: true)) }
            ),
            ("notification-toast-meeting-stopped-sleep", { meetingToast(.stopped(.sleep, nobodySpoke: false)) }),
            ("notification-toast-meeting-stopped-disk-full", { meetingToast(.stopped(.diskFull, nobodySpoke: false)) }),
            (
                "notification-toast-meeting-stopped-save-failed",
                { meetingToast(.stopped(.saveFailed, nobodySpoke: false)) }
            ),
            ("notification-toast-meeting-others-silent", { meetingToast(.othersSilent) }),
            ("notification-toast-meeting-others-unavailable", { meetingToast(.othersUnavailable) }),
            ("notification-toast-meeting-consent-reminder", { meetingToast(.consentReminder) }),
            ("notification-toast-meeting-recovered", { meetingToast(.recovered(count: 1)) }),
            ("notification-toast-meeting-disk-low", { meetingToast(.diskLow(freeBytes: 1_540_000_000)) }),
            ("notification-toast-meeting-disk-too-low", { meetingToast(.diskTooLow) }),
            ("notification-toast-meeting-microphone-unavailable", { meetingToast(.microphoneUnavailable) }),
            ("notification-toast-meeting-presenting-hint", { meetingToast(.presentingHint(chord: nil)) }),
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
            ("settings-dictionary-import-refused", { dictionaryRefusalWindow() }),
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
            ("settings-models-repair", { S.modelsRepairWindow() }),
            ("settings-models-checking", { S.modelsWindow(S.modelsChecking) }),
            ("settings-models-check-failed", { S.modelsWindow(S.modelsCheckFailed) }),
            ("settings-models-fallback-checking", { S.modelsWindow(S.modelsFallbackChecking) }),
            ("settings-models-fallback-passed", { S.modelsWindow(S.modelsFallbackPassed) }),
            ("settings-models-cleanup-queued", { S.modelsWindow(S.modelsCleanupQueued, down: S.cleanupSectionOffset) }),
            (
                "settings-models-cleanup-check-failed",
                { S.modelsWindow(S.modelsCleanupCheckFailed, down: S.cleanupSectionOffset) }
            ),
            ("settings-about-attribution", { S.aboutBottomWindow() }),
            (
                "legal-third-party-notices",
                { LegalWindowController.makeThirdPartyNoticesWindow(thirdPartyNotices) }
            ),
            ("settings-about-sparkle-notice", { S.aboutSparkleNoticeWindow() }),
            (
                "legal-sparkle-notice",
                {
                    LegalWindowController.makeSparkleNoticeWindow(
                        "Copyright (c) 2006-2013 Andy Matuschak.\nCopyright (c) 2009-2013 Elgato Systems GmbH.\n\n"
                            + "[Notice excerpt for this snapshot]")
                }
            ),
            ("dictations-replacements", { D.window(.replacements) }),
            ("dictations-changes", { D.window(.changes) }),
            ("dictations-replacement-popover", { D.window(.replacementPopover) }),
            ("dictations-clipboard-missing", { D.window(.clipboardMissing) }),
            ("dictations-correct", { D.window(.correct) }),
            ("dictations-learned", { D.window(.learned) }),
            ("dictations-corrected", { D.window(.corrected) }),
            ("dictations-player-idle", { D.window(.playerIdle) }),
            ("dictations-player-loading", { D.window(.playerLoading) }),
            ("dictations-player-paused", { D.window(.playerPaused) }),
            ("dictations-player-short", { D.window(.playerShort) }),
            ("dictations-player-long", { D.window(.playerLong) }),
            ("dictations-player-triple", { D.window(.playerTriple) }),
            ("dictations-player-speed", { D.window(.playerSpeed) }),
            ("dictations-player-chapters", { D.window(.playerChapters) }),
            ("dictations-player-sticky", { D.window(.playerSticky) }),
            ("dictations-player-untimed", { D.window(.playerUntimed) }),
            ("dictations-player-contrast", { D.window(.playerContrast) }),
            ("dictations-player-hover", { D.window(.playerHover) }),
            ("dictations-player-jump", { D.window(.playerJump) }),
            ("notification-toast-learned", { personalToastWindow(.learned(term: "Siobhan", alias: "Shivon")) }),
            ("notification-toast-teach-confirm", { personalToastWindow(.teachHaloConfirm(text: "Mairéad")) }),
            ("notification-toast-teach-needs-selection", { personalToastWindow(.teachHaloNeedsSelection) }),
            ("notification-toast-teach-needs-copy", { personalToastWindow(.teachHaloNeedsCopy) }),
            ("notification-toast-teach-too-long", { personalToastWindow(.teachHaloTooLong) }),
            ("notification-toast-two-actions", { twoActionToastWindow() }),
            ("notification-toast-not-saved", { notSavedToastWindow() }),
            ("notification-toast-ask-answer-ready", { askToastWindow(.ready) }),
            ("notification-toast-ask-failed", { askToastWindow(.failed) }),
            ("notification-toast-ask-chats-trashed", { askChatsTrashedToastWindow() }),
            ("island-ask-working-ring", { AskFixtures.ringWindow(count: 2, writing: true) }),
            ("island-ask-waiting-ring", { AskFixtures.ringWindow(count: 1, writing: false) }),
            ("island-ask-working-ring-reduce-motion", { AskFixtures.ringWindow(count: 3, writing: false) }),
            ("notification-toast-model-damaged", { featureToastWindow(damagedToast(offline: false)) }),
            ("notification-toast-model-damaged-offline", { featureToastWindow(damagedToast(offline: true)) }),
            (
                "notification-toast-model-check-failed",
                { featureToastWindow(FailedChecks.toast(for: [ModelRegistry.parakeetUltra.id])) }
            ),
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
            ("notification-toast-no-field-both", { noFieldToastWindow([.dictations, .today]) }),
            ("notification-toast-no-field-today", { noFieldToastWindow(.today) }),
        ]

        private static func notice(_ notice: MeetingNotice) -> NSWindow {
            FloatingBarFixtures.window(.meetingNotice(notice))
        }

        /// A meeting outcome's toast, from the same builder the coordinator posts through (#116).
        private static func meetingToast(_ notice: MeetingNotice) -> NSWindow {
            featureToastWindow(MeetingToasts.toast(for: notice) { _ in true })
        }

        private static func dictionaryRefusalWindow() -> NSWindow {
            let window = SettingsFixtures.dictionaryWindow()
            let notice = SettingsPaneOutcome.refused(.words, .unsupportedFormat).notice
            let toast = NotificationToast(
                message: notice.title, detail: notice.detail, actionTitle: nil, onAction: {}, onDismiss: {})
            precondition(WindowNotificationToast().show(toast, id: UUID(), in: window))
            return window
        }

        /// The no-field toast that names today's note (add-notes-editor D17), with its Open Today.
        private static func noFieldToastWindow(_ savedTo: NoFieldDestinations) -> NSWindow {
            let window = MainWindowController.makeWindow()
            let notice = NoticeCatalog.noField(savedTo: savedTo)
            let toast = NotificationToast(
                message: notice.accessibilityTitle, detail: notice.accessibilityDetail,
                actionTitle: notice.action?.verb, onAction: {}, onDismiss: {})
            let host = WindowNotificationToast()
            precondition(host.show(toast, id: UUID(), in: window), "The snapshot toast did not mount.")
            return window
        }

        private static func personalToastWindow(_ notice: PersonalNotice.Kind) -> NSWindow {
            let window = MainWindowController.makeWindow()
            let toast = NotificationToast(
                message: notice.message, actionTitle: notice.actionTitle, actionHint: notice.actionHint,
                onAction: {}, onDismiss: {})
            let host = WindowNotificationToast()
            precondition(host.show(toast, id: UUID(), in: window), "The snapshot toast did not mount.")
            return window
        }

        /// The presenter API's two-action layout (`NoticeCenter.FeatureToast` with a secondary action), with fixture
        /// copy of the kind a stopped meeting will post.
        private static func twoActionToastWindow() -> NSWindow {
            let window = MainWindowController.makeWindow()
            let toast = NotificationToast(
                message: "Recording stopped", detail: "Your Mac went to sleep.", actionTitle: "Resume",
                onAction: {}, secondaryAction: .init(title: "Delete", hint: "Move this meeting to Trash.") {},
                onDismiss: {})
            let host = WindowNotificationToast()
            precondition(host.show(toast, id: UUID(), in: window), "The snapshot toast did not mount.")
            return window
        }

        /// The toast a dictation whose words could not be written posts (QA RES-2), on a nearly full disk.
        private static func notSavedToastWindow() -> NSWindow {
            let window = MainWindowController.makeWindow()
            let notice = AppDelegate.notSavedToast(id: "fixture", outOfSpace: true)
            let toast = NotificationToast(
                message: notice.title, detail: notice.detail, actionTitle: nil, onAction: {}, onDismiss: {})
            let host = WindowNotificationToast()
            precondition(host.show(toast, id: UUID(), in: window), "The snapshot toast did not mount.")
            return window
        }

        /// Ask's out-of-sight reply toast (add-ask D25): fixed words and Open, never the chat's title.
        private static func askToastWindow(_ outcome: AskNotices.Outcome) -> NSWindow {
            askToastWindow(outcome.title, action: "Open", hint: "Opens the chat.")
        }

        private static func askChatsTrashedToastWindow() -> NSWindow {
            askToastWindow("12 chats moved to Trash", action: "Undo", hint: "Puts the chats back.")
        }

        private static func askToastWindow(_ message: String, action: String, hint: String) -> NSWindow {
            let window = MainWindowController.makeWindow()
            let toast = NotificationToast(
                message: message, actionTitle: action, actionHint: hint, onAction: {}, onDismiss: {})
            let host = WindowNotificationToast()
            precondition(host.show(toast, id: UUID(), in: window), "The snapshot toast did not mount.")
            return window
        }

        /// Parakeet Ultra failed its SHA-256 at launch, with and without Offline (add-model-self-test D17).
        private static func damagedToast(offline: Bool) -> NoticeCenter.FeatureToast? {
            DamagedModels.toast(for: [ModelRegistry.parakeetUltra.id], offline: offline)
        }

        private static func featureToastWindow(_ feature: NoticeCenter.FeatureToast?) -> NSWindow {
            let window = MainWindowController.makeWindow()
            let toast = NotificationToast(
                message: feature?.title ?? "", detail: feature?.detail, actionTitle: feature?.primary?.title,
                actionHint: feature?.primary?.hint, onAction: {},
                secondaryAction: feature?.secondary.map { .init(title: $0.title, hint: $0.hint) {} }, onDismiss: {})
            let host = WindowNotificationToast()
            precondition(host.show(toast, id: UUID(), in: window), "The snapshot toast did not mount.")
            return window
        }

        private static func askModelCheckFailedWindow() -> NSWindow {
            askFailureWindow(AskViewInputs.modelCheckFailure(modelID: HardwareModelTiers.qwen9B, recovery: .openModels))
        }

        private static func askMemoryRefusalWindow() -> NSWindow {
            askFailureWindow(
                AskViewInputs.memoryFailure(
                    modelID: HardwareModelTiers.qwen9B,
                    refusal: .init(neededBytes: 12_000_000_000, freeBytes: 4_000_000_000), recovery: .tryAgain))
        }

        private static func askFailureWindow(_ result: AskReplyResult) -> NSWindow {
            var state = LibraryWindowState(registry: .shipping, ownedSections: [.ask])
            state.select(.section(.ask))

            let reply = AskReplyInput(
                versionID: "fixture", completed: [], open: nil, sources: [], result: result,
                workLine: "Looked in your dictations · 1 passage in 1 dictation", evidence: [],
                time: "2:02 PM", timeTooltip: "",
                spokenText: "Halo", spokenValue: result.notice?.message ?? "", last: true, readAloudAvailable: false,
                retryAvailable: false, copyAvailable: false)
            return MainWindowController.makeWindow(
                state: state,
                ownerView: { item in
                    guard item == .section(.ask) else { return nil }
                    return AnyView(
                        ScrollView {
                            AskReplyView(
                                reply: reply, appearance: .init(), recover: { _ in }, perform: { _ in },
                                selectVersion: { _ in }, citation: { _, _ in }
                            ).padding(24)
                        }.background(HaloTokens.Color.ground.color.ignoresSafeArea()))
                })
        }

        private static func askCitationPlayWindow() -> NSWindow {
            let source = AskSourceInput(
                id: 1, sourceID: "orchard", title: "Orchard plan", symbol: "waveform", time: "2:02 PM")
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 320, height: 150), styleMask: [.titled, .closable],
                backing: .buffered, defer: false)
            window.title = "Halo"
            window.contentView = NSHostingView(
                rootView: AskCitationPopover(
                    input: .available(
                        source: source, words: .init(cited: "The orchard plan was approved."), recordingDuration: "0:14"
                    ),
                    play: {}, openInHalo: {}, dismiss: {}
                ).background(HaloTokens.Color.ground.color.ignoresSafeArea()))
            return window
        }

        /// The Ask section's landing: greeting, starters, the composer and Recent (or the first-chat state).
        private static func askLandingWindow(chats: Bool) -> NSWindow {
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            var state = LibraryWindowState(registry: .shipping, ownedSections: [.ask])
            state.select(.section(.ask))
            let recent =
                chats
                ? [
                    "What did I dictate about the orchard?", "Summarize the greenhouse plan",
                    "What changed in the planting schedule?",
                ].enumerated().map { index, title in
                    AskChatRowInput(
                        id: String(index), title: title, updatedAt: now.addingTimeInterval(Double(-index) * 5_400))
                } : []
            let landing = AskLandingState(
                kinds: [.dictations], hasLibraryItems: true, dictationKey: "Fn",
                starters: chats ? ["Summarize yesterday's dictations", "What did I dictate this morning?"] : [],
                chats: recent)
            let composer = AskComposerState(
                placeholder: "Ask anything", shortPlaceholder: "Ask anything",
                lookIn: .init(
                    label: "Everything", symbol: "square.stack", narrowed: false, menu: LookInMenuInput(sections: [])),
                model: .init(label: "Qwen3.5 9B", family: "Qwen3.5", tooltip: "Model (⇧⌘M)", items: []),
                micTooltip: "Dictate (hold Fn)",
                web: .init(
                    enabled: false, expanded: false, review: nil, canReview: false, invalidQuery: false,
                    needsSetup: true))
            return MainWindowController.makeWindow(
                state: state,
                ownerView: { item in
                    guard item == .section(.ask) else { return nil }
                    return AnyView(
                        AskLandingView(
                            state: landing, appearance: .init(), now: now, fillStarter: { _ in }, openChat: { _ in },
                            showAll: chats ? {} : nil
                        ) {
                            AskComposerView(
                                text: .constant(""), state: composer, actions: AskComposerActions(),
                                isLongPaste: { _ in false })
                        })
                })
        }

        private static func askAllChatsWindow() -> NSWindow {
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            var state = LibraryWindowState(registry: .shipping, ownedSections: [.ask])
            state.select(.section(.ask))
            state.open(.askChatList)
            let titles = [
                "What did I dictate about the orchard?", "Summarize the greenhouse plan",
                "What changed in the planting schedule?", "Find my notes about pruning",
                "When did we discuss the irrigation plan?", "What did I say about the harvest?",
            ]
            let chats = titles.enumerated().map { index, title in
                AskChatRowInput(
                    id: String(index), title: title, updatedAt: now.addingTimeInterval(Double(-index) * 3600))
            }
            return MainWindowController.makeWindow(
                state: state,
                ownerView: { item in
                    guard item == .section(.ask) else { return nil }
                    return AnyView(
                        AskChatListView(chats: chats, now: now, open: { _ in }, moveToTrash: { _ in })
                            .toolbar {
                                ToolbarItem(placement: .navigation) { Button("Back", systemImage: "chevron.left") {} }
                            })
                })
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

        private static var thirdPartyNotices: String {
            Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt")
                .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "This file isn't in this copy of Halo."
        }

        private typealias F = OnboardingFixtures
        private typealias S = SettingsFixtures
        private typealias L = LibraryFixtures
        private typealias D = DictationsFixtures
        private typealias M = MeetingFixtures
        private typealias LM = LanguageModelFixtures
        private typealias N = NoteFixtures

        enum SnapshotError: String, Error {
            case relativeFolder
            case missingScreen
            case missingWindow
            case missingDisplay
            case missingPNG
            case emptyFilter
            case noMatchingEntry
            case attachedWindowClosed
        }

        /// One appearance of one entry whose capture still failed after every retry (issue #170).
        struct CaptureFailure: Error {
            let file: String
            let attempts: Int
            let underlying: any Error
        }

        /// The waits before the second and third capture of one appearance. ScreenCaptureKit's screenshot fails now
        /// and then with `SCStreamErrorDomain` -3811 (`SCStreamErrorInternalError`) when the window server returns no
        /// image, most often while other apps are capturing or taking focus in the same session; a capture moments
        /// later succeeds (issue #170).
        static let captureRetryDelays: [Duration] = [.milliseconds(500), .seconds(1)]

        /// The prefixes from `-HaloSnapshotOnly <prefix>[,<prefix>...]`, or nil when the argument is absent. Empty
        /// items are dropped; a filter with no prefix left throws, so a typo never renders every window.
        static func onlyPrefixes(in arguments: [String]) throws -> [String]? {
            guard let index = arguments.firstIndex(of: "-HaloSnapshotOnly") else { return nil }
            let value = arguments.indices.contains(index + 1) ? arguments[index + 1] : ""
            let prefixes = value.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard !prefixes.isEmpty else { throw SnapshotError.emptyFilter }
            return prefixes
        }

        /// The entries whose name starts with one of the prefixes, in registry order; every entry for nil. Throws
        /// when a filter matches nothing, so the run never reports done with no file written.
        static func select(_ entries: [Entry], only prefixes: [String]?) throws -> [Entry] {
            guard let prefixes else { return entries }
            let selected = entries.filter { entry in prefixes.contains { entry.name.hasPrefix($0) } }
            guard !selected.isEmpty else { throw SnapshotError.noMatchingEntry }
            return selected
        }

        /// Runs `attempt`; after a failure calls `beforeRetry` with the number of the attempt about to run and the
        /// error, waits the next delay and tries again. Throws the last error once the delays are used up, or at once
        /// for an error `isFinal` accepts.
        static func retrying<Value>(
            delays: [Duration],
            sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
            isFinal: (any Error) -> Bool = { _ in false },
            beforeRetry: (_ attempt: Int, _ error: any Error) -> Void,
            attempt: () async throws -> Value
        ) async throws -> Value {
            var retries = delays.makeIterator()
            var number = 1
            while true {
                do {
                    return try await attempt()
                } catch {
                    guard !isFinal(error), let delay = retries.next() else { throw error }
                    number += 1
                    beforeRetry(number, error)
                    try await sleep(delay)
                }
            }
        }

        /// Starts the snapshot run when launched with `-HaloSnapshotWindows <absolute folder>`, limited to the
        /// entries named by `-HaloSnapshotOnly <prefix>[,<prefix>...]` when given; launch arguments only, so a
        /// stored preference with the same name never starts it. The run ends the process.
        static func runIfRequested() -> Bool {
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: "-HaloSnapshotWindows") else { return false }
            let folder = arguments.indices.contains(index + 1) ? arguments[index + 1] : ""
            let entries: [Entry]
            do {
                entries = try select(windows, only: onlyPrefixes(in: arguments))
            } catch {
                fail(describe(error))
            }
            Task {
                do {
                    try await run(folder: folder, entries: entries)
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

        private static func run(folder: String, entries: [Entry]) async throws {
            // `open` launches with `/` as the working directory, so a relative folder is refused.
            guard folder.hasPrefix("/") else { throw SnapshotError.relativeFolder }
            let directory = URL(filePath: folder, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for entry in entries {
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
                    // A child panel (the production bar host) follows the app, not its parent, so it is set too.
                    for child in window.childWindows ?? [] { child.appearance = window.appearance }
                    // Opens on the active Space even when it is another app's full-screen Space; otherwise macOS
                    // places the window on a Space that is not showing and the capture fails.
                    // AppKit asserts when canJoinAllSpaces meets moveToActiveSpace (Quick Ask's panel), and that
                    // exception, caught by the run loop inside this task, left the process crashing at a later
                    // main-actor isolation check.
                    window.collectionBehavior.remove(.moveToActiveSpace)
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
                    // The Settings guide never becomes key by design (D15).
                    if !isGuide(window) {
                        // With a sheet or a popover open, that window is key in place of its parent.
                        var isKey = related(window).contains(where: \.isKeyWindow)
                        // Another app can take activation mid-run; ask again for up to 15 s, and let the glass settle
                        // once the window is key again. While a person works in another app it stays theirs, so
                        // after one window stays inactive the later ones ask once: the run ends and fails on
                        // key=false.
                        if !isKey {
                            for _ in 0..<(keyRefused ? 1 : 30) where !isKey {
                                window.makeKeyAndOrderFront(nil)
                                takeActivation()
                                try await Task.sleep(for: .milliseconds(500))
                                isKey = related(window).contains(where: \.isKeyWindow)
                            }
                            keyRefused = !isKey
                            if isKey { try await Task.sleep(for: .seconds(1)) }
                        }
                    }
                    let file = "\(entry.name)-\(label).png"
                    let (key, image) = try await captureAppearance(window, file: file)
                    guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
                    else { throw SnapshotError.missingPNG }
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

        /// Captures one appearance, retrying a failed capture after `captureRetryDelays`. The sheet, popover and
        /// child windows open at the first attempt are what the entry shows: a retry that finds one of them gone (a
        /// transient popover closes when Halo loses focus) fails the entry instead of capturing the window without it.
        static func captureAppearance(
            _ window: NSWindow,
            file: String,
            capture: @MainActor (NSWindow) async throws -> CGImage = WindowSnapshot.capture,
            reshow: @MainActor (NSWindow) -> Void = WindowSnapshot.reshow,
            sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
        ) async throws -> (key: String, image: CGImage) {
            let expected = attachedWindows(window)
            let wasVisible = expected.filter(\.isVisible)
            var attempts = 0
            do {
                return try await retrying(
                    delays: captureRetryDelays,
                    sleep: sleep,
                    isFinal: { ($0 as? SnapshotError) == .attachedWindowClosed },
                    beforeRetry: { attempt, error in
                        let line = "snapshot retry \(file) attempt=\(attempt) error=\(describe(error))"
                        HaloLog.ui.notice("\(line, privacy: .public)")
                        print(line)
                        reshow(window)
                    },
                    attempt: {
                        attempts += 1
                        let current = attachedWindows(window)
                        let lost =
                            expected.contains { old in !current.contains { $0 === old } }
                            || wasVisible.contains { !$0.isVisible }
                        guard !lost else { throw SnapshotError.attachedWindowClosed }
                        return (keyState(window), try await capture(window))
                    }
                )
            } catch {
                throw CaptureFailure(file: file, attempts: attempts, underlying: error)
            }
        }

        /// The window's `key=` value for its line, read just before each capture.
        private static func keyState(_ window: NSWindow) -> String {
            // The Settings guide never becomes key by design (D15), so its line says so instead.
            if isGuide(window) { return "panel" }
            // With a sheet or a popover open, that window is key in place of its parent.
            return "\(window.isKeyWindow || attachedWindows(window).contains(where: \.isKeyWindow))"
        }

        private static func isGuide(_ window: NSWindow) -> Bool {
            (window as? NSPanel)?.styleMask.contains(.nonactivatingPanel) == true
        }

        /// Its sheet and child windows, each with theirs (`related` without the window itself).
        private static func attachedWindows(_ window: NSWindow) -> [NSWindow] {
            Array(related(window).dropFirst())
        }

        /// Before a retry: brings Halo and the window back to the front, re-keying the window only when neither it
        /// nor its sheet or popover is key, so an open popover or sheet stays as it is.
        static func reshow(_ window: NSWindow) {
            if !NSApp.isActive { NSApp.activate() }
            let isKey = window.isKeyWindow || attachedWindows(window).contains(where: \.isKeyWindow)
            if !window.isVisible || (!isKey && !isGuide(window)) {
                window.makeKeyAndOrderFront(nil)
            }
            window.displayIfNeeded()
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
            if let failure = error as? CaptureFailure {
                return "\(failure.file): \(describe(failure.underlying)) after \(failure.attempts) attempts"
            }
            let nsError = error as NSError
            return "\(type(of: error)) \(nsError.domain) \(nsError.code)"
        }
    }
#endif
