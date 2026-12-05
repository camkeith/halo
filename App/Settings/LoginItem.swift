import Foundation
import HaloCore
import HaloPlatform
import HaloUI
import ServiceManagement

/// Open Halo at login (add-dictation design.md D11 "General pane"; synthesis D2): a seam over `SMAppService.mainApp`,
/// so tests pass a fake service and never register the test host.
struct LoginItem {
    var status: @MainActor () -> GeneralSettingsViewState.LoginItem
    var register: @MainActor () throws -> Void
    var unregister: @MainActor () throws -> Void
    var openSystemSettingsLoginItems: @MainActor () -> Void

    static let live = LoginItem(
        status: { state(SMAppService.mainApp.status) },
        register: { try SMAppService.mainApp.register() },
        unregister: { try SMAppService.mainApp.unregister() },
        openSystemSettingsLoginItems: { SMAppService.openSystemSettingsLoginItems() })

    static func state(_ status: SMAppService.Status) -> GeneralSettingsViewState.LoginItem {
        switch status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notFound: .notFound
        case .notRegistered: .notRegistered
        @unknown default: .notRegistered
        }
    }

    /// When onboarding completes for the first time, registers once and records it, so the default is on and a later
    /// "off" sticks. The caller never runs it in a test host or a snapshot run.
    func offerOnce(_ settings: DictationSettings) {
        guard !settings.loginItemOffered else { return }
        settings.loginItemOffered = true
        do {
            try register()
            HaloLog.app.notice("login item registered")
        } catch {
            HaloLog.app.notice("login item register failed code=\((error as NSError).code, privacy: .public)")
        }
    }

    /// The General pane's toggle: registers or unregisters; a failure leaves the status as macOS reports it.
    func set(_ on: Bool) {
        do {
            if on { try register() } else { try unregister() }
        } catch {
            let action = on ? "register" : "unregister"
            HaloLog.app.notice(
                "login item \(action, privacy: .public) failed code=\((error as NSError).code, privacy: .public)")
        }
    }
}
