import AppKit
import HaloUI
import Testing

@testable import Halo

/// Open at login (add-startup-setting): only the user's choice registers Halo, a refusal is reported, and a login
/// launch starts without a window. The service is fake: no test registers the test host with `SMAppService`.
@Suite @MainActor struct LoginItemTests {
    @MainActor final class FakeService {
        var status = GeneralSettingsViewState.LoginItem.notRegistered
        var refuses = false

        var loginItem: LoginItem {
            LoginItem(
                status: { self.status },
                register: { try self.change(to: .enabled) },
                unregister: { try self.change(to: .notRegistered) },
                openSystemSettingsLoginItems: {})
        }

        private func change(to status: GeneralSettingsViewState.LoginItem) throws {
            if refuses { throw NSError(domain: "test", code: 1) }
            self.status = status
        }
    }

    @Test func theToggleRegistersAndUnregisters() {
        let service = FakeService()
        #expect(service.loginItem.set(true))
        #expect(service.status == .enabled)
        #expect(service.loginItem.set(false))
        #expect(service.status == .notRegistered)
    }

    @Test func aRefusalIsReportedAndKeepsTheStatus() {
        let service = FakeService()
        service.refuses = true
        #expect(!service.loginItem.set(true))
        #expect(service.status == .notRegistered)
    }

    @Test func requiresApprovalShowsTheApprovalLine() {
        let service = FakeService()
        service.status = .requiresApproval
        let state = GeneralSettingsViewState(loginItem: service.loginItem.status())
        #expect(state.openAtLogin)
        #expect(state.loginItemLine == "macOS needs your approval in Login Items.")
    }

    // MARK: Login launches

    private func launchEvent(
        id: Int = Int(kAEOpenApplication), reason: Int? = Int(keyAELaunchedAsLogInItem)
    ) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(id), targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        if let reason {
            event.setParam(
                NSAppleEventDescriptor(enumCode: OSType(reason)), forKeyword: AEKeyword(keyAEPropData))
        }
        return event
    }

    @Test func onlyALoginItemOpenEventIsALoginLaunch() {
        #expect(LaunchRoute.openedAtLogin(launchEvent()))
        #expect(!LaunchRoute.openedAtLogin(nil))
        #expect(!LaunchRoute.openedAtLogin(launchEvent(reason: nil)))
        #expect(!LaunchRoute.openedAtLogin(launchEvent(reason: Int(keyAELaunchedAsServiceItem))))
        #expect(!LaunchRoute.openedAtLogin(launchEvent(id: Int(kAEReopenApplication))))
    }

    @Test func aLoginLaunchIsQuietUnlessHaloNeedsTheUser() {
        #expect(!LaunchRoute.mainWindow.showsWindow(openedAtLogin: true, termsNeeded: false))
        #expect(LaunchRoute.mainWindow.showsWindow(openedAtLogin: false, termsNeeded: false))
        #expect(LaunchRoute.mainWindow.showsWindow(openedAtLogin: true, termsNeeded: true))
        #expect(LaunchRoute.onboarding(.typing).showsWindow(openedAtLogin: true, termsNeeded: false))
    }
}
