import Darwin
import Foundation
import HaloCore
import HaloModels
import HaloPlatform
import HaloUI

/// This Mac's chip, marketed memory and free disk, for the Models pane. Disk figures stay decimal bytes.
enum MacFacts {
    static func chipName() -> String {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        guard size > 1 else { return "This Mac" }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &bytes, &size, nil, 0) == 0 else { return "This Mac" }
        let units = bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        let name = String(decoding: units, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "This Mac" : name
    }

    static var memoryBytes: UInt64 { ProcessInfo.processInfo.physicalMemory }

    static func freeBytes() -> Int64 {
        var url = ModelStoreLocation.defaultRoot()
        while !FileManager.default.fileExists(atPath: url.path), url.pathComponents.count > 1 {
            url.deleteLastPathComponent()
        }
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }
}

enum SpeechChoiceMap {
    static func choice(_ pin: SpeechEngineID?) -> ModelsSettingsViewState.SpeechChoice {
        switch pin {
        case nil: .automatic
        case .ultra: .ultra
        case .parakeetV2: .parakeetV2
        case .appleSpeech: .appleSpeech
        }
    }

    static func pin(_ choice: ModelsSettingsViewState.SpeechChoice) -> SpeechEngineID? {
        switch choice {
        case .automatic: nil
        case .ultra: .ultra
        case .parakeetV2: .parakeetV2
        case .appleSpeech: .appleSpeech
        }
    }
}

/// Builds the Models pane from the registry and, when present, the live store and the self-tests. A nil coordinator
/// reads every model as not downloaded, which is what a test host shows; nil self-tests show no check.
enum ModelsPaneBuilder {
    static func state(
        settings: DictationSettings, speech: SpeechServiceStatus?, coordinator: ResourceCoordinator?,
        selfTests: ModelSelfTests? = nil,
        locale: Locale = .current, chip: String = MacFacts.chipName(),
        memoryBytes: UInt64 = MacFacts.memoryBytes, freeBytes: Int64 = MacFacts.freeBytes(),
        choice: DownloadChoice, modelDownloadsOffline: Bool = false, searchIndex: SearchIndexStatus? = nil
    ) -> ModelsSettingsViewState {
        let pin = settings.speechPin
        // The engine dictation uses, around a speech model that failed its check (add-model-self-test D9).
        let route = SpeechRoute(
            language: settings.mainLanguage, choice: pin, status: speech, checks: selfTests?.speechChecks ?? [:])
        let routed = route.engine
        let around = pin == nil && routed == route.preferred ? route.around?.displayName : nil
        let names = (speech?.appleLanguages ?? []).map { languageName($0, locale: locale) }.sorted()
        let input = ModelsSettingsInput(
            chip: chip,
            memoryBytes: memoryBytes,
            freeBytes: freeBytes,
            choice: SpeechChoiceMap.choice(pin),
            pinApplied: pin != nil && routed == pin,
            languageName: languageName(settings.mainLanguage, locale: locale),
            languageIsEnglish: settings.mainLanguage == .en,
            routedName: routed?.displayName,
            appleLanguageNames: names,
            models: ModelRegistry.all.map {
                model(
                    $0, routed: routed, coordinator: coordinator, choice: choice,
                    check: check($0, selfTests: selfTests, pin: pin))
            },
            memoryKnown: choice.memoryKnown, modelDownloadsOffline: modelDownloadsOffline,
            routedAroundName: around, searchIndex: searchIndex
        )
        return ModelsSettingsViewState.make(input)
    }

    private static func languageName(_ language: DictationLanguage, locale: Locale) -> String {
        locale.localizedString(forLanguageCode: language.rawValue)?.capitalized ?? language.rawValue
    }

    /// A model's latest check as the Models row reads it, with the ledger's D8 sentence and D9 fallback.
    static func check(
        _ spec: ModelSpec, selfTests: ModelSelfTests?, pin: SpeechEngineID?
    ) -> ModelsSettingsInput.Check {
        switch selfTests?.checks[spec.id] {
        case nil: return .none
        case .queued?: return .queued
        case .checking(let since)?: return .checking(since: since)
        case .passed(let milliseconds, _)?: return .passed(seconds: milliseconds.map { Double($0) / 1000 })
        case .failed(let failure)?:
            let route = selfTests?.route(for: spec.id, pin: pin) ?? .none
            let sentence = LedgerRow.checkSentence(
                name: spec.displayName, failure: failure, cleanup: spec.id == ModelRegistry.s1MiniQ4KM.id,
                route: route)
            return .failed(sentence, fallbackTitle: route.offerTitle, fallbackChecking: route.fallbackSince)
        }
    }

    private static func model(
        _ spec: ModelSpec, routed: SpeechEngineID?, coordinator: ResourceCoordinator?, choice: DownloadChoice,
        check: ModelsSettingsInput.Check
    ) -> ModelsSettingsInput.Model {
        let phase = phase(spec.id, coordinator: coordinator)
        let engine: SpeechEngineID? =
            switch spec.id {
            case ModelRegistry.parakeetUltra.id: .ultra
            case ModelRegistry.parakeetV2.id: .parakeetV2
            default: nil
            }
        let checkFailed = if case .failed = check { true } else { false }
        let required = requiredReason(spec.id, checkFailed: checkFailed)
        let kind: ModelsSettingsInput.Kind =
            switch spec.id {
            case ModelRegistry.s1MiniQ4KM.id: .cleanup
            case ModelRegistry.qwen3Embedding.id: .search
            default: .speech
            }
        let role =
            switch spec.id {
            case ModelRegistry.parakeetV2.id: "English fallback"
            case ModelRegistry.s1MiniQ4KM.id: "Cleanup"
            case ModelRegistry.parakeetCtc110m.id: ModelsSettingsViewState.boostingRole
            case ModelRegistry.qwen3Embedding.id: ModelsSettingsViewState.searchRole
            default: "Dictation"
            }
        let name =
            spec.id == ModelRegistry.parakeetCtc110m.id ? ModelsSettingsViewState.boostingName : spec.displayName
        return ModelsSettingsInput.Model(
            id: spec.id, name: name, kind: kind, role: role, bytes: spec.totalBytes,
            revision: spec.revision, hallmark: LedgerRow.hallmark(for: spec), requiredReason: required,
            inUse: engine != nil && engine == routed, phase: phase, recommended: choice.recommended.contains(spec.id),
            checked: choice.contains(spec.id), check: check)
    }

    /// Why Remove is off for a model Halo keeps. Once its check failed, dictation may not use it, so the line says
    /// what keeping it is for instead (add-model-self-test D8).
    static func requiredReason(_ id: String, checkFailed: Bool) -> String? {
        switch id {
        case ModelRegistry.parakeetUltra.id:
            checkFailed
                ? "Halo keeps Parakeet Ultra so Check Again can try it." : "Halo needs Parakeet Ultra to dictate."
        case ModelRegistry.s1MiniQ4KM.id:
            checkFailed ? "Halo keeps S1-mini so Check Again can try it." : "Halo keeps S1-mini for cleanup."
        default: nil
        }
    }

    private static func phase(_ id: String, coordinator: ResourceCoordinator?) -> ModelsSettingsInput.Phase {
        let readiness: ModelReadiness? = coordinator.flatMap { $0.readiness[id] }
        switch readiness {
        case .downloading(let completed, let total):
            return .downloading(completed: completed, total: total)
        case .verifying:
            return .verifying
        case .ready:
            return .ready
        case .failed(let failure):
            return .failed(failure.sentence)
        case .paused(let completed, _):
            return .partial(stagedBytes: completed)
        case .missing, .queued, nil:
            let staged = coordinator?.stagedByteCount(id) ?? 0
            if staged > 0 { return .partial(stagedBytes: staged) }
            return .missing
        }
    }
}

/// The Notes pane from the notes preferences (add-notes-editor D21): today's title under the format as it is typed.
enum NotesPaneBuilder {
    @MainActor static func state(
        _ settings: NotesSettings, templates: [NotesSettingsViewState.Template],
        calendar: DailyNoteCalendar = .current, now: Date = .now
    ) -> NotesSettingsViewState {
        NotesSettingsViewState(
            dailyTitleFormat: settings.dailyTitleFormat,
            dailyTitlePreview: calendar.title(now, format: settings.effectiveDailyTitleFormat),
            dailyTemplateID: settings.dailyTemplateID, templates: templates, keepsFormatting: settings.keepsFormatting)
    }
}

enum PrivacyPaneBuilder {
    /// With no library (`meetings` nil) the meeting section shows the default window and no Delete All.
    static func state(
        _ report: HealthReport, history: PrivacySettingsViewState.History = .defaults,
        meetings: PrivacySettingsViewState.Meetings? = nil
    ) -> PrivacySettingsViewState {
        let typingAction: String?
        if report.regime == .protectionOverride && report.scope != .full {
            typingAction = HaloEdition.isAppStore ? nil : "Choose an App…"
        } else {
            typingAction =
                HaloEdition.isAppStore ? "Open System Settings" : "Open \(report.regime.typingListName) Settings"
        }
        return PrivacySettingsViewState.make(
            PrivacySettingsInput(
                microphoneWords: microphoneWords(report.microphone),
                microphoneStatus: microphoneStatus(report.microphone),
                typingName: HaloEdition.isAppStore ? "Pasting" : report.regime.typingListName,
                typingWords: typingWords(report.scope),
                typingStatus: typingStatus(report.scope), typingActionTitle: typingAction,
                inputMonitoringWords: report.inputMonitoring ? "Allowed" : "Not allowed",
                inputMonitoringStatus: report.inputMonitoring ? .ready : .attention,
                hotkeyLine: !report.inputMonitoring && report.hotkeyReady
                    ? "Halo can still notice the Fn key through typing permission." : nil
            ), history: history,
            meetings: meetings ?? PrivacySettingsViewState.Meetings(keepAudio: "thirtyDays", canDeleteAll: false))
    }

    private static func microphoneWords(_ access: MicrophoneAccess) -> String {
        switch access {
        case .granted: "Allowed"
        case .denied: "Not allowed"
        case .restricted: "Restricted"
        case .notDetermined: "Not requested"
        }
    }

    private static func microphoneStatus(_ access: MicrophoneAccess) -> HealthStatus {
        switch access {
        case .granted: .ready
        case .denied, .restricted: .problem
        case .notDetermined: .info
        }
    }

    private static func typingWords(_ scope: ControlScope) -> String {
        switch scope {
        case .full: "Allowed"
        case .chosenAppsOnly: "Chosen apps only"
        case .notGranted: "Not allowed"
        }
    }

    private static func typingStatus(_ scope: ControlScope) -> HealthStatus {
        switch scope {
        case .full: .ready
        case .chosenAppsOnly: .ready
        case .notGranted: HaloEdition.isAppStore ? .info : .problem
        }
    }
}

enum AboutPaneBuilder {
    /// The speech and cleanup models, then each installed language model (add-llm-service D4).
    static func state(version: String, build: String, languageModels: [ModelSpec] = []) -> AboutSettingsViewState {
        AboutSettingsViewState(
            version: version, build: build,
            models: (ModelRegistry.all + ModelRegistry.meetings + languageModels).map {
                AboutSettingsViewState.Credit(
                    id: $0.id, name: $0.displayName,
                    detail: creditDetail(license: $0.license, attribution: $0.attribution))
            })
    }

    /// "<license>. <attribution>", or the attribution alone when it already names the license in either spelling
    /// ("CC-BY-4.0" and "CC BY 4.0"), so no credit states its license twice (QA DIAG-15). Whole words count, so the
    /// publisher mit-han-lab does not stand for the MIT license.
    static func creditDetail(license: String, attribution: String) -> String {
        func folded(_ text: some StringProtocol) -> String {
            text.lowercased().filter { $0.isLetter || $0.isNumber }
        }
        let name = folded(license)
        let words = attribution.split(whereSeparator: \.isWhitespace).map(folded)
        let isNamed = words.indices.contains { start in
            var run = ""
            return words[start...].contains { word in
                run += word
                return run == name
            }
        }
        return name.isEmpty || isNamed ? attribution : "\(license). \(attribution)"
    }

    static func current(languageModels: [ModelSpec] = []) -> AboutSettingsViewState {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? ""
        let build = info?["CFBundleVersion"] as? String ?? ""
        return state(version: version, build: build, languageModels: languageModels)
    }

    /// Shows a bundled plain-text notice (`ThirdPartyNotices` in every build, `Sparkle-LICENSE` in Distribution); nil
    /// when the build does not carry it.
    static func noticeAction(
        _ resource: String, in bundle: Bundle = .main,
        show: @escaping @MainActor @Sendable (String) -> Void
    ) -> (@MainActor @Sendable () -> Void)? {
        guard let url = bundle.url(forResource: resource, withExtension: "txt") else { return nil }
        return {
            show(
                (try? String(contentsOf: url, encoding: .utf8))
                    ?? "These licenses and notices couldn't be read from this copy of Halo.")
        }
    }
}

/// The meeting models' ledger rows (add-meeting-capture D14, D17), shared by the first-use window and Settings ›
/// Meetings: name and role, size, what waits for the model, and its state from the coordinator. A nil coordinator
/// reads both as not downloaded.
enum MeetingModelRows {
    static func make(coordinator: ResourceCoordinator?) -> [MeetingModelRow] {
        ModelRegistry.meetings.map { row($0, readiness: coordinator?.readiness[$0.id]) }
    }

    static func row(_ spec: ModelSpec, readiness: ModelReadiness?) -> MeetingModelRow {
        let phase: MeetingModelPhase =
            switch readiness {
            case .ready: .ready(hallmark: LedgerRow.hallmark(for: spec))
            case .downloading(let completed, let total):
                .downloading(total > 0 ? Double(completed) / Double(total) : nil)
            case .verifying: .downloading(1)
            case .queued: .downloading(nil)
            case .failed(let failure): .failed(failure.sentence)
            // A paused queue entry keeps its staged bytes; Download (`install`) continues from them (add-llm-service
            // D12). The meeting ledger has no paused state of its own.
            case .paused, .missing, nil: .missing
            }
        let (role, waitsFor) =
            switch spec.id {
            case ModelRegistry.sileroVad.id: ("Finds speech for auto-stop", "Stop after silence waits for it.")
            case ModelRegistry.speakerSeparation.id: ("Tells speakers apart", "Speaker names wait for it.")
            default: ("Removes echo on speakers", "Echo removal waits for it.")
            }
        return MeetingModelRow(
            id: spec.id, name: spec.displayName, role: role,
            size: "\(Int((Double(spec.totalBytes) / 1_000_000).rounded())) MB", waitsFor: waitsFor, phase: phase)
    }

    /// The echo remover's state for a meeting page's note (D10).
    static func echo(coordinator: ResourceCoordinator?) -> MeetingEchoState {
        state(coordinator?.readiness[ModelRegistry.localVqe.id])
    }

    /// The speaker model's state for the Speakers sheet (add-meeting-speakers).
    static func speakers(coordinator: ResourceCoordinator?) -> MeetingEchoState {
        state(coordinator?.readiness[ModelRegistry.speakerSeparation.id])
    }

    private static func state(_ readiness: ModelReadiness?) -> MeetingEchoState {
        switch readiness {
        case .ready: .downloaded
        case .queued, .downloading, .verifying: .downloading
        case .paused, .missing, .failed, nil: .notDownloaded
        }
    }
}

/// Settings › Meetings from the stored meeting settings, the calendar's authorization and the models' rows.
enum MeetingsPaneBuilder {
    static func state(
        settings: MeetingSettings, calendar: CalendarAccess, models: [MeetingModelRow],
        summaryNote: String? = nil
    ) -> MeetingsSettingsViewState {
        let audio: MeetingsSettingsViewState.Permission =
            switch settings.lastProbe {
            case .granted: .init(words: "Allowed", status: .ready, action: nil)
            case .notGranted: .init(words: "Not allowed", status: .attention, action: .openSettings)
            case nil: .init(words: "Not set up", status: .info, action: .turnOn)
            }
        let calendarRow: MeetingsSettingsViewState.Permission =
            switch calendar {
            case .granted: .init(words: "Allowed", status: .ready, action: nil)
            case .denied: .init(words: "Not allowed", status: .attention, action: .openSettings)
            case .notDetermined: .init(words: "Not set up", status: .info, action: .allow)
            }
        return MeetingsSettingsViewState(
            askWhenCallStarts: settings.askWhenCallStarts, autoStopSilence: settings.autoStopSilence,
            consentReminder: settings.consentReminder, separateSpeakers: settings.separateSpeakers,
            showsLiveCaptions: settings.showLiveCaptions, summarizes: settings.summarizeAutomatically,
            summaryNote: summaryNote,
            template: settings.summaryTemplate.rawValue,
            templates: MeetingSummaryTemplate.allCases.map { .init(id: $0.rawValue, title: $0.title) },
            meetingAudio: audio, calendar: calendarRow, models: models,
            captureAllAppAudio: settings.captureAllAppAudio,
            recognizeCallsFromCalendar: settings.recognizeCallsFromCalendar)
    }
}
