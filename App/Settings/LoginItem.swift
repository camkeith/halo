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
    /// Shared by the copies of one seam, because Complete and Settings each hold one.
    private let setup = Setup()

    private final class Setup {
        /// What the user chose on Complete and macOS refused.
        var refused: Bool?
    }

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
        setup.refused = nil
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

    /// Complete's checkbox when the user presses Open Halo; nil, a checkbox left alone, touches nothing (D2). Complete
    /// closes at once, so General says it when macOS refused (D4).
    func finishSetup(choice: Bool?) {
        guard let choice, !set(choice) else { return }
        setup.refused = choice
    }

    /// macOS refused the choice made on Complete, and neither a later change in General nor Login Items has settled it.
    /// `status` is what macOS reports now: once it is what was asked for, the refusal is over and forgotten, so turning
    /// Halo off again in Login Items is not taken for one.
    func setupRefused(status: GeneralSettingsViewState.LoginItem) -> Bool {
        guard let refused = setup.refused else { return false }
        if GeneralSettingsViewState(loginItem: status).openAtLogin == refused { setup.refused = nil }
        return setup.refused != nil
    }
}
