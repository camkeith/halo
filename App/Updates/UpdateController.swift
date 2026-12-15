import AppKit
import HaloCore
import HaloModels
import HaloUI
import Observation

/// The updater engine behind the policy. Distribution supplies the pinned Sparkle adapter; other builds have none.
@MainActor protocol UpdaterDriver: AnyObject {
    func start(automaticallyChecks: Bool) throws
    func setAutomaticallyChecks(_ automaticallyChecks: Bool)
    func checkForUpdates()
}

/// The app's one owner of update checks (add-release-pipeline D6, task 4.1). It reads the strict feed settings from
/// the built Info dictionary, keeps the owner's first-contact answer, consumes the shared Offline preference and
/// starts the driver only when the pure `UpdatePolicy` allows it. A build without feed settings has no update
/// controls and never creates a driver.
@MainActor @Observable final class UpdateController {
    static let choiceKey = "updates.checks"

    /// Answers the first-contact disclosure; nil leaves the choice undecided (the alert was dismissed).
    typealias Ask = @MainActor () -> UpdateChecksChoice?

    private(set) var policy: UpdatePolicy
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let makeDriver: @MainActor (UpdateController) -> (any UpdaterDriver)?
    @ObservationIgnored private let ask: Ask
    @ObservationIgnored private var driver: (any UpdaterDriver)?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var offlineObservation: ModelEgressPolicy.OfflineObservation?

    init(
        settings: UpdateFeedSettings?, defaults: UserDefaults, isOffline: Bool,
        makeDriver: @escaping @MainActor (UpdateController) -> (any UpdaterDriver)?, ask: @escaping Ask
    ) {
        self.defaults = defaults
        self.makeDriver = makeDriver
        self.ask = ask
        let saved = defaults.string(forKey: Self.choiceKey).flatMap(UpdateChecksChoice.init(rawValue:))
        policy = UpdatePolicy(settings: settings, choice: saved ?? .undecided, isOffline: isOffline)
    }

    /// Starts the driver if the owner has already answered. A launch never asks; `askIfNeeded` does, after setup.
    func launch() {
        startIfAllowed()
    }

    /// Shows the first-contact disclosure once the app is ready for it (after onboarding).
    func askIfNeeded() {
        guard policy.needsFirstContact, let answer = ask() else { return }
        choose(answer)
    }

    func choose(_ choice: UpdateChecksChoice) {
        guard policy.isAvailable, choice != .undecided else { return }
        defaults.set(choice.rawValue, forKey: Self.choiceKey)
        policy.choice = choice
        if started {
            driver?.setAutomaticallyChecks(policy.automaticallyChecks)
        } else {
            startIfAllowed()
        }
    }

    /// The shared Offline preference changed. It gates checks; Sparkle's own schedule preference is not touched (D6).
    func setOffline(_ offline: Bool) {
        policy.isOffline = offline
    }

    /// Check for Updates: asks the first-contact question first when it is still open.
    func checkNow() {
        guard policy.canCheckNow else { return }
        if policy.needsFirstContact {
            askIfNeeded()
            guard !policy.needsFirstContact else { return }
        }
        guard policy.allows(.userInitiated), let driver else { return }
        driver.checkForUpdates()
    }

    /// The driver's gate before each request, scheduled or chosen.
    func mayPerform(_ kind: UpdateCheckKind) -> Bool {
        policy.allows(kind)
    }

    /// The Settings › General rows; nil hides the section.
    var settingsState: GeneralSettingsViewState.Updates? {
        guard policy.isAvailable else { return nil }
        return GeneralSettingsViewState.Updates(automatic: policy.automaticallyChecks, offline: policy.isOffline)
    }

    private func startIfAllowed() {
        guard !started, policy.startsUpdater else { return }
        guard let driver = makeDriver(self) else { return }
        do {
            try driver.start(automaticallyChecks: policy.automaticallyChecks)
            self.driver = driver
            started = true
            HaloLog.app.notice("updater started automatic=\(self.policy.automaticallyChecks ? 1 : 0, privacy: .public)")
        } catch {
            HaloLog.app.error("updater start failed")
        }
    }
}

extension UpdateController {
    /// The live controller: strict settings from the built Info dictionary and the pinned Sparkle adapter in
    /// Distribution. Debug and ad hoc Release carry no feed keys, so they get a controller with no update controls.
    static func live(egress: ModelEgressSettings, defaults: UserDefaults) -> UpdateController {
        let controller = UpdateController(
            settings: UpdateFeedSettings(info: Bundle.main.infoDictionary ?? [:]), defaults: defaults,
            isOffline: egress.isOffline,
            makeDriver: { controller in
                #if HALO_DISTRIBUTION && canImport(Sparkle)
                    return SparkleUpdaterDriver(gate: controller)
                #else
                    return nil
                #endif
            },
            ask: firstContactAlert)
        controller.follow(egress.policy)
        return controller
    }

    /// Follows the one app-owned Offline preference; there is no updater-only switch (D6).
    func follow(_ egress: ModelEgressPolicy) {
        policy.isOffline = egress.isOffline
        offlineObservation = egress.observeOffline { [weak self] offline in self?.setOffline(offline) }
    }

    /// The first-contact disclosure (OD7 default): GitHub is named before anything is sent, and the answer is explicit.
    static func firstContactAlert() -> UpdateChecksChoice? {
        let alert = NSAlert()
        alert.messageText = UpdateCopy.disclosureTitle
        alert.informativeText = UpdateCopy.disclosureBody
        alert.addButton(withTitle: UpdateCopy.checkAutomatically)
        alert.addButton(withTitle: UpdateCopy.turnOff)
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .automatic
        case .alertSecondButtonReturn: return .manual
        default: return nil
        }
    }
}
