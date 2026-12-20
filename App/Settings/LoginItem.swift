import Foundation
import HaloCore
import HaloUI
import ServiceManagement

/// Open Halo at login (add-startup-setting): a seam over `SMAppService.mainApp`, so tests pass a fake service and
/// never register the test host. Only the user's own choice registers Halo.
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

    /// The toggle on Complete and in General: registers or unregisters. False when macOS refused; the status stays
    /// as macOS reports it.
    @discardableResult func set(_ on: Bool) -> Bool {
        do {
            if on { try register() } else { try unregister() }
            return true
        } catch {
            let action = on ? "register" : "unregister"
            HaloLog.app.notice(
                "login item \(action, privacy: .public) failed code=\((error as NSError).code, privacy: .public)")
            return false
        }
    }
}
