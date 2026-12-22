import AppKit
import HaloUI
import ServiceManagement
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

    /// Every status macOS reports has a row: `notFound` (Halo is not where macOS expects it) reads off with no line,
    /// so the toggle never claims a registration that does not exist.
    @Test func everyServiceStatusHasARow() {
        #expect(LoginItem.state(.enabled) == .enabled)
        #expect(LoginItem.state(.requiresApproval) == .requiresApproval)
        #expect(LoginItem.state(.notFound) == .notFound)
        #expect(LoginItem.state(.notRegistered) == .notRegistered)
        let notFound = GeneralSettingsViewState(loginItem: .notFound)
        #expect(!notFound.openAtLogin)
        #expect(notFound.loginItemLine == nil)
        let notRegistered = GeneralSettingsViewState(loginItem: .notRegistered)
        #expect(!notRegistered.openAtLogin)
        #expect(notRegistered.loginItemLine == nil)
    }

    // MARK: Settings › General

    /// A refused change says so and leaves the toggle on the status macOS reports; the line clears when the window
    /// becomes key again and the status is read again (D4).
    @Test func settingsReportsARefusalUntilTheWindowComesBack() {
        let service = FakeService()
        service.refuses = true
        var sources = SettingsWindowTests.sources(SettingsWindowTests.FakeWorld())
        sources.loginItem = service.loginItem
        let controller = SettingsWindowController(sources: sources)
        controller.show()
        defer { controller.window?.close() }
        #expect(controller.loginItemRow.item == .notRegistered)

        controller.setOpenAtLogin(true)
        #expect(controller.loginItemRow.failed)
        #expect(controller.loginItemRow.item == .notRegistered)
        #expect(
            GeneralSettingsViewState(loginItem: .notRegistered, loginItemFailed: true).loginItemLine
                == "macOS couldn't change this setting. Try it in Login Items.")

        // The user added Halo in Login Items meanwhile: the row follows what macOS reports now, not the last read.
        service.status = .requiresApproval
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        #expect(!controller.loginItemRow.failed)
        #expect(controller.loginItemRow.item == .requiresApproval)

        service.refuses = false
        controller.setOpenAtLogin(true)
        #expect(!controller.loginItemRow.failed)
        #expect(controller.loginItemRow.item == .enabled)
    }

    /// macOS refused the checkbox on Complete, which closes at once, so General says why the toggle is off, each time it
    /// comes back, until the user settles it there or in Login Items (D4).
    @Test func aRefusalOnCompleteShowsInGeneral() {
        let service = FakeService()
        service.refuses = true
        // One seam, as `LoginItem.live` is one: Complete and Settings hold copies of it.
        let loginItem = service.loginItem
        var sources = SettingsWindowTests.sources(SettingsWindowTests.FakeWorld())
        sources.loginItem = loginItem
        let controller = SettingsWindowController(sources: sources)
        func comeBack() {
            controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        }

        // A checkbox left alone is no choice, so there is nothing to refuse.
        loginItem.finishSetup(choice: nil)
        comeBack()
        #expect(controller.loginItemRow == (.notRegistered, false))

        loginItem.finishSetup(choice: true)
        comeBack()
        #expect(controller.loginItemRow == (.notRegistered, true))
        comeBack()
        #expect(controller.loginItemRow == (.notRegistered, true))
        // Turned on in Login Items: what was asked for is there, so the line goes.
        service.status = .enabled
        comeBack()
        #expect(controller.loginItemRow == (.enabled, false))
        // Turned off there later: macOS refused nothing this time, so the line does not come back.
        service.status = .notRegistered
        comeBack()
        #expect(controller.loginItemRow == (.notRegistered, false))

        // Refused on Complete again, a change in General takes its place, refused or not.
        loginItem.finishSetup(choice: true)
        comeBack()
        #expect(controller.loginItemRow == (.notRegistered, true))
        controller.setOpenAtLogin(true)
        #expect(controller.loginItemRow == (.notRegistered, true))
        comeBack()
        #expect(controller.loginItemRow == (.notRegistered, false))

        // Accepted on Complete: nothing to say.
        service.refuses = false
        loginItem.finishSetup(choice: true)
        comeBack()
        #expect(controller.loginItemRow == (.enabled, false))
        // Nor when the user turns it off in Login Items later: macOS refused nothing.
        service.status = .notRegistered
        comeBack()
        #expect(controller.loginItemRow == (.notRegistered, false))
        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
    }

    /// A Mac that is already registered keeps its setting: the Complete checkbox starts checked and finishing setup
    /// again reports no choice, so no launch unregisters what the user chose before (D2).
    @Test func anAlreadyRegisteredMacKeepsItsSettingThroughSetupAgain() {
        let harness = OnboardingModelTests.Harness(step: .complete, openAtLogin: true)
        defer { harness.cleanUp() }
        #expect(harness.model.state.openAtLogin)
        #expect(harness.model.openAtLoginChoice == nil)
        harness.model.actions.setOpenAtLogin(false)
        #expect(harness.model.openAtLoginChoice == false)
        harness.model.actions.setOpenAtLogin(true)
        #expect(harness.model.openAtLoginChoice == nil)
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
