import Foundation
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// Open at login (add-dictation design.md D11 "General pane"): registered once when onboarding first completes, an
/// "off" choice that sticks across relaunches, and the approval line, with a fake service and a settings suite. No
/// test registers the test host with `SMAppService`.
@Suite @MainActor struct LoginItemTests {
    @MainActor final class FakeService {
        var status = GeneralSettingsViewState.LoginItem.notRegistered
        var registers = 0
        var unregisters = 0

        var loginItem: LoginItem {
            LoginItem(
                status: { self.status },
                register: {
                    self.registers += 1
                    self.status = .enabled
                },
                unregister: {
                    self.unregisters += 1
                    self.status = .notRegistered
                },
                openSystemSettingsLoginItems: {})
        }
    }

    /// A settings store over its own suite; `relaunch` reads the same suite again, as a new process would.
    final class Store {
        let name = "io.github.camkeith.halo.tests.login.\(UUID().uuidString)"
        lazy var defaults = UserDefaults(suiteName: name)!

        @MainActor func relaunch() -> DictationSettings {
            DictationSettings(defaults: defaults, globe: { .doNothing })
        }

        deinit { UserDefaults().removePersistentDomain(forName: name) }
    }

    @Test func completingOnboardingRegistersOnce() {
        let store = Store()
        let service = FakeService()
        let settings = store.relaunch()
        service.loginItem.offerOnce(settings)
        #expect(service.registers == 1)
        #expect(settings.loginItemOffered)
        #expect(GeneralSettingsViewState(loginItem: service.loginItem.status()).openAtLogin)
    }

    @Test func aSecondCompletionOrARelaunchDoesNotRegisterAgain() {
        let store = Store()
        let service = FakeService()
        service.loginItem.offerOnce(store.relaunch())
        service.status = .notRegistered
        let settings = store.relaunch()
        service.loginItem.offerOnce(settings)
        service.loginItem.offerOnce(settings)
        #expect(service.registers == 1)
    }

    @Test func offSticksAcrossARelaunch() {
        let store = Store()
        let service = FakeService()
        service.loginItem.offerOnce(store.relaunch())
        service.loginItem.set(false)
        #expect(service.unregisters == 1)
        #expect(!GeneralSettingsViewState(loginItem: service.loginItem.status()).openAtLogin)

        service.loginItem.offerOnce(store.relaunch())
        #expect(service.registers == 1)
        #expect(service.status == .notRegistered)

        service.loginItem.set(true)
        #expect(service.registers == 2)
    }

    @Test func requiresApprovalShowsTheApprovalLine() {
        let service = FakeService()
        service.status = .requiresApproval
        let state = GeneralSettingsViewState(loginItem: service.loginItem.status())
        #expect(state.openAtLogin)
        #expect(state.approvalLine == "macOS needs your approval in Login Items.")
    }
}
