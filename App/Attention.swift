import HaloCore
import HaloModels
import HaloPlatform
import HaloUI

/// One cause that makes the status item lead with "Halo Needs Attention" (design.md D11, add-home-dashboard D5):
/// its sentence, its one button, and what that button does. The status menu shows the single row; Home's Overview
/// lists every cause. Both read this one list, so the two surfaces can never disagree, and the words come from
/// `NoticeCatalog`, so a cause reads the same in a toast and on Home.
struct AttentionItem: Equatable, Sendable, Identifiable {
    enum Cause: String, Sendable, CaseIterable {
        case microphone, typing, hotkey, listener, modelCheck, model
    }

    /// What the row's button does. Each is already an effect the App carries out for a notice, and it is read from
    /// the cause's own notice, so the button never leads somewhere else than the toast's.
    enum Fix: Equatable, Sendable {
        case openPane(SystemSettingsPane)
        case allowMicrophone
        case openModels
        case quitAndReopen
    }

    var cause: Cause
    /// The model a model row is about; nil for the others, so two models give two rows.
    var modelID: ModelSpec.ID?
    var title: String
    var detail: String?
    var status: HealthStatus
    var fix: Fix
    var fixTitle: String

    var id: String { modelID.map { "\(cause.rawValue):\($0)" } ?? cause.rawValue }

    var row: HomeOverviewState.AttentionRow {
        HomeOverviewState.AttentionRow(id: id, title: title, detail: detail, status: status, actionTitle: fixTitle)
    }

    /// From a notice whose home is "Halo Needs Attention", so Home never words a cause its own way.
    private init(_ cause: Cause, _ notice: HaloNotice, modelID: ModelSpec.ID? = nil) {
        self.cause = cause
        self.modelID = modelID
        title = notice.title
        detail = notice.detail
        status = notice.role == .error ? .problem : .attention
        // A row on Home leads where the notice's own action leads. A notice whose action downloads one model again
        // becomes Open Models in Settings, where the download and its repair live: Home never runs a download.
        switch notice.action?.effect {
        case .openPrivacy:
            fix = .openPane(NoticeCenter.pane(for: notice.row))
            fixTitle = notice.action?.verb ?? Self.openModelsTitle
        case .allowMicrophone:
            fix = .allowMicrophone
            fixTitle = notice.action?.verb ?? Self.openModelsTitle
        case .quitAndReopen:
            fix = .quitAndReopen
            fixTitle = notice.action?.verb ?? Self.openModelsTitle
        default:
            fix = .openModels
            fixTitle = Self.openModelsTitle
        }
    }

    private init(
        _ cause: Cause, title: String, detail: String?, status: HealthStatus, fix: Fix, fixTitle: String,
        modelID: ModelSpec.ID? = nil
    ) {
        self.cause = cause
        self.modelID = modelID
        self.title = title
        self.detail = detail
        self.status = status
        self.fix = fix
        self.fixTitle = fixTitle
    }

    /// "Open Models in Settings", as every model notice names it.
    static let openModelsTitle =
        NoticeCatalog.b4(modelName: "", percent: nil).action?.verb ?? "Open Models in Settings"

    static let microphone = AttentionItem(.microphone, NoticeCatalog.h1())
    /// Not Now in setup: macOS never asked, so nothing was lost, and its pane does not list Halo yet.
    static let microphoneNeverAsked = AttentionItem(.microphone, NoticeCatalog.h1(neverAsked: true))
    static let typing = AttentionItem(.typing, NoticeCatalog.h3())
    static let hotkey = AttentionItem(.hotkey, NoticeCatalog.h2())
    static let listener = AttentionItem(.listener, NoticeCatalog.h4())

    /// A selected model that did not pass its check on this Mac (add-model-self-test D11).
    static func failedCheck(id: ModelSpec.ID, name: String) -> AttentionItem {
        AttentionItem(
            .modelCheck, title: "\(name) didn't pass its check on this Mac.", detail: nil, status: .attention,
            fix: .openModels, fixTitle: openModelsTitle, modelID: id)
    }

    /// A model Halo needs that is missing, paused or failed. A failure keeps the words its own notice uses.
    static func model(id: ModelSpec.ID, name: String, readiness: ModelReadiness) -> AttentionItem? {
        switch readiness {
        case .missing:
            return AttentionItem(
                .model, title: "\(name) isn't on this Mac yet.", detail: "Not downloaded.", status: .attention,
                fix: .openModels, fixTitle: openModelsTitle, modelID: id)
        case .paused:
            return AttentionItem(
                .model, title: "\(name) isn't on this Mac yet.", detail: "The download is paused.",
                status: .attention, fix: .openModels, fixTitle: openModelsTitle, modelID: id)
        case .failed(let failure):
            let notice =
                switch failure {
                case .insufficientSpace(let required, let available):
                    NoticeCatalog.m4(
                        modelID: id, modelName: name, neededGB: Double(required) / 1_000_000_000,
                        freeGB: Double(available) / 1_000_000_000)
                case .integrity: NoticeCatalog.m5(modelID: id, modelName: name)
                case .download, .fileSystem, .offline:
                    NoticeCatalog.m3(modelID: id, modelName: name, failureSentence: failure.sentence)
                }
            return AttentionItem(.model, notice, modelID: id)
        case .queued, .downloading, .verifying, .ready:
            return nil
        }
    }
}

/// Every cause the status item leads with "Halo Needs Attention" for once onboarding is complete (design.md D11):
/// the Microphone is not granted (skipped or not), typing is not granted and its step was not skipped, Fn listening
/// is off where the flow needs it and its step was not skipped, the key listener failed to start although its
/// permission reads granted (add-dictation D13) and the hotkey step was not skipped, a selected model failed its
/// check on this Mac (`failedChecks`, add-model-self-test D11), or an onboarding model failed or is missing after
/// download consent. The app passes `DownloadChoice.attentionOrder`: the checked first-run models not removed.
///
/// The causes and the skip rules are exactly the ones the Bool rule had, so nobody starts seeing a warning they
/// dismissed in setup (add-home-dashboard D5).
func attentionItems(
    report: HealthReport, readiness: [ModelSpec.ID: ModelReadiness], skipped: Set<OnboardingStep>,
    downloadConsent: Bool, selectedModelIDs: [String] = ModelRegistry.onboarding.map(\.id),
    listener: ListenerState = .off, failedChecks: Set<ModelSpec.ID> = [],
    modelName: (ModelSpec.ID) -> String = { id in ModelRegistry.all.first { $0.id == id }?.displayName ?? id }
) -> [AttentionItem] {
    var items: [AttentionItem] = []
    switch report.microphone {
    case .granted: break
    case .notDetermined: items.append(.microphoneNeverAsked)
    case .denied, .restricted: items.append(.microphone)
    }
    // In the store edition pasting is optional, and Input Monitoring is always its own step.
    if !HaloEdition.isAppStore && report.scope == .notGranted && !skipped.contains(.typing) { items.append(.typing) }
    // The hotkey step is in the flow on 27.3, and before 27.3 only when typing is not fully granted (D4).
    let hotkeyNeeded = HaloEdition.isAppStore || report.regime == .protectionOverride || report.scope != .full
    if hotkeyNeeded && !report.hotkeyReady && !skipped.contains(.hotkey) { items.append(.hotkey) }
    // macOS refused the tap while the permission reads granted: the dictation key does nothing (QA DIAG-8).
    if report.hotkeyReady && listener == .failed && !skipped.contains(.hotkey) { items.append(.listener) }
    for id in selectedModelIDs where failedChecks.contains(id) {
        items.append(.failedCheck(id: id, name: modelName(id)))
    }
    guard downloadConsent else { return items }
    for id in selectedModelIDs {
        if let item = AttentionItem.model(id: id, name: modelName(id), readiness: readiness[id] ?? .missing) {
            items.append(item)
        }
    }
    return items
}

/// Whether the status item leads with "Halo Needs Attention": any cause at all.
func needsAttention(
    report: HealthReport, readiness: [ModelSpec.ID: ModelReadiness], skipped: Set<OnboardingStep>,
    downloadConsent: Bool, selectedModelIDs: [String] = ModelRegistry.onboarding.map(\.id),
    listener: ListenerState = .off, failedChecks: Set<ModelSpec.ID> = []
) -> Bool {
    !attentionItems(
        report: report, readiness: readiness, skipped: skipped, downloadConsent: downloadConsent,
        selectedModelIDs: selectedModelIDs, listener: listener, failedChecks: failedChecks
    ).isEmpty
}
