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

/// Builds the Models pane from the registry and, when present, the live store. A nil coordinator reads every model
/// as not downloaded, which is what a test host shows.
enum ModelsPaneBuilder {
    static func state(
        settings: DictationSettings, speech: SpeechServiceStatus?, coordinator: ResourceCoordinator?,
        locale: Locale = .current, chip: String = MacFacts.chipName(),
        memoryBytes: UInt64 = MacFacts.memoryBytes, freeBytes: Int64 = MacFacts.freeBytes(),
        choice: DownloadChoice, modelDownloadsOffline: Bool = false
    ) -> ModelsSettingsViewState {
        let pin = settings.speechPin
        let routed = speech?.engine(for: settings.language, preferred: pin)
        let names = (speech?.appleLanguages ?? []).map { languageName($0, locale: locale) }.sorted()
        let input = ModelsSettingsInput(
            chip: chip,
            memoryBytes: memoryBytes,
            freeBytes: freeBytes,
            choice: SpeechChoiceMap.choice(pin),
            pinApplied: pin != nil && routed == pin,
            languageName: languageName(settings.language, locale: locale),
            languageIsEnglish: settings.language == .en,
            routedName: routed?.displayName,
            appleLanguageNames: names,
            models: ModelRegistry.all.map { model($0, routed: routed, coordinator: coordinator, choice: choice) },
            memoryKnown: choice.memoryKnown, modelDownloadsOffline: modelDownloadsOffline
        )
        return ModelsSettingsViewState.make(input)
    }

    private static func languageName(_ language: DictationLanguage, locale: Locale) -> String {
        locale.localizedString(forLanguageCode: language.rawValue)?.capitalized ?? language.rawValue
    }

    private static func model(
        _ spec: ModelSpec, routed: SpeechEngineID?, coordinator: ResourceCoordinator?, choice: DownloadChoice
    ) -> ModelsSettingsInput.Model {
        let phase = phase(spec.id, coordinator: coordinator)
        let engine: SpeechEngineID? =
            switch spec.id {
            case ModelRegistry.parakeetUltra.id: .ultra
            case ModelRegistry.parakeetV2.id: .parakeetV2
            default: nil
            }
        let required: String? =
            switch spec.id {
            case ModelRegistry.parakeetUltra.id: "Halo needs Parakeet Ultra to dictate."
            case ModelRegistry.s1MiniQ4KM.id: "Halo keeps S1-mini for cleanup."
            default: nil
            }
        let kind: ModelsSettingsInput.Kind = spec.id == ModelRegistry.s1MiniQ4KM.id ? .cleanup : .speech
        let role =
            switch spec.id {
            case ModelRegistry.parakeetV2.id: "English fallback"
            case ModelRegistry.s1MiniQ4KM.id: "Cleanup"
            case ModelRegistry.parakeetCtc110m.id: ModelsSettingsViewState.boostingRole
            default: "Dictation"
            }
        let name =
            spec.id == ModelRegistry.parakeetCtc110m.id ? ModelsSettingsViewState.boostingName : spec.displayName
        return ModelsSettingsInput.Model(
            id: spec.id, name: name, kind: kind, role: role, bytes: spec.totalBytes,
            revision: spec.revision, hallmark: LedgerRow.hallmark(for: spec), requiredReason: required,
            inUse: engine != nil && engine == routed, phase: phase, recommended: choice.recommended.contains(spec.id),
            checked: choice.contains(spec.id))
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

enum PrivacyPaneBuilder {
    /// With no library (`meetings` nil) the meeting section shows the default window and no Delete All.
    static func state(
        _ report: HealthReport, history: PrivacySettingsViewState.History = .defaults,
        meetings: PrivacySettingsViewState.Meetings? = nil
    ) -> PrivacySettingsViewState {
        PrivacySettingsViewState.make(
            PrivacySettingsInput(
                microphoneWords: microphoneWords(report.microphone),
                microphoneStatus: microphoneStatus(report.microphone),
                typingName: report.regime.typingListName,
                typingWords: typingWords(report.scope),
                typingStatus: typingStatus(report.scope),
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
        case .chosenAppsOnly: .attention
        case .notGranted: .problem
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
                    id: $0.id, name: $0.displayName, detail: "\($0.license). \($0.attribution)")
            })
    }

    static func current(languageModels: [ModelSpec] = []) -> AboutSettingsViewState {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? ""
        let build = info?["CFBundleVersion"] as? String ?? ""
        return state(version: version, build: build, languageModels: languageModels)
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
        let isVoice = spec.id == ModelRegistry.sileroVad.id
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
        return MeetingModelRow(
            id: spec.id, name: spec.displayName,
            role: isVoice ? "Finds speech for auto-stop" : "Removes echo on speakers",
            size: "\(Int((Double(spec.totalBytes) / 1_000_000).rounded())) MB",
            waitsFor: isVoice ? "Stop after silence waits for it." : "Echo removal waits for it.", phase: phase)
    }

    /// The echo remover's state for a meeting page's note (D10).
    static func echo(coordinator: ResourceCoordinator?) -> MeetingEchoState {
        switch coordinator?.readiness[ModelRegistry.localVqe.id] {
        case .ready: .downloaded
        case .queued, .downloading, .verifying: .downloading
        case .paused, .missing, .failed, nil: .notDownloaded
        }
    }
}

/// Settings › Meetings from the stored meeting settings, the calendar's authorization and the models' rows.
enum MeetingsPaneBuilder {
    static func state(
        settings: MeetingSettings, calendar: CalendarAccess, models: [MeetingModelRow]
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
            consentReminder: settings.consentReminder, meetingAudio: audio, calendar: calendarRow, models: models)
    }
}
