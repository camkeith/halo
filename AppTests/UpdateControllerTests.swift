import Foundation
import HaloCore
import HaloUI
import Testing

@testable import Halo

/// The app's update owner over a fake driver (add-release-pipeline task 4.1, OD7 defaults): no driver before the
/// first-contact answer, the answer persisted, Offline refusing every check without changing Sparkle's schedule
/// preference, and no controls in a build without feed settings. Fixtures, not egress proof (6.4).
@MainActor struct UpdateControllerTests {
    final class FakeDriver: UpdaterDriver {
        var starts: [Bool] = []
        var schedule: [Bool] = []
        var checks = 0
        var failsToStart = false

        func start(automaticallyChecks: Bool) throws {
            if failsToStart { throw CocoaError(.featureUnsupported) }
            starts.append(automaticallyChecks)
        }

        func setAutomaticallyChecks(_ automaticallyChecks: Bool) { schedule.append(automaticallyChecks) }
        func checkForUpdates() { checks += 1 }
    }

    static func settings() -> UpdateFeedSettings? {
        UpdateFeedSettings(info: [
            "SUFeedURL": "https://camkeith.github.io/halo/appcast.xml",
            "SUPublicEDKey": "PUAXw+hDiVqStwqnTRt+vJyYLM8uxJaMwM1V8Sr0Zgw=",
            "SURequireSignedFeed": true,
            "SUVerifyUpdateBeforeExtraction": true,
            "SUSignedFeedFailureExpirationInterval": 0,
            "SUAllowsAutomaticUpdates": false,
            "SUEnableAutomaticChecks": false,
        ])
    }

    final class Harness {
        let defaults: UserDefaults
        let driver = FakeDriver()
        var made = 0
        var asked = 0
        var answer: UpdateChecksChoice?

        init() {
            let suite = "UpdateControllerTests.\(UUID().uuidString)"
            defaults = UserDefaults(suiteName: suite)!
            defaults.removePersistentDomain(forName: suite)
        }

        @MainActor func controller(settings: UpdateFeedSettings? = settings(), offline: Bool = false)
            -> UpdateController
        {
            UpdateController(
                settings: settings, defaults: defaults, isOffline: offline,
                makeDriver: { [self] _ in
                    made += 1
                    return driver
                },
                ask: { [self] in
                    asked += 1
                    return answer
                })
        }
    }

    @Test func launchBeforeTheAnswerCreatesNoDriver() {
        let harness = Harness()
        let controller = harness.controller()
        controller.launch()
        #expect(harness.made == 0)
        #expect(harness.asked == 0)
        #expect(controller.policy.needsFirstContact)
        #expect(!controller.mayPerform(.scheduled))
        #expect(!controller.mayPerform(.userInitiated))
    }

    @Test func dismissingTheQuestionKeepsEverythingClosed() {
        let harness = Harness()
        let controller = harness.controller()
        controller.askIfNeeded()
        #expect(harness.asked == 1)
        #expect(harness.made == 0)
        #expect(harness.defaults.string(forKey: UpdateController.choiceKey) == nil)
    }

    @Test func continueStartsAutomaticChecksAndPersists() {
        let harness = Harness()
        harness.answer = .automatic
        let controller = harness.controller()
        controller.askIfNeeded()
        #expect(harness.driver.starts == [true])
        #expect(harness.defaults.string(forKey: UpdateController.choiceKey) == "automatic")
        #expect(controller.settingsState == GeneralSettingsViewState.Updates(automatic: true, offline: false))

        // The next launch starts without asking again.
        let next = Harness()
        next.defaults.set("automatic", forKey: UpdateController.choiceKey)
        let relaunched = next.controller()
        relaunched.launch()
        relaunched.askIfNeeded()
        #expect(next.asked == 0)
        #expect(next.driver.starts == [true])
    }

    @Test func turnOffKeepsLabeledManualChecks() {
        let harness = Harness()
        harness.answer = .manual
        let controller = harness.controller()
        controller.askIfNeeded()
        #expect(harness.driver.starts == [false])
        #expect(!controller.mayPerform(.scheduled))
        controller.checkNow()
        #expect(harness.driver.checks == 1)
    }

    @Test func checkNowAsksFirstAndChecksOnlyAfterAnAnswer() {
        let harness = Harness()
        let controller = harness.controller()
        controller.checkNow()
        #expect(harness.asked == 1)
        #expect(harness.driver.checks == 0)
        harness.answer = .manual
        controller.checkNow()
        #expect(harness.asked == 2)
        #expect(harness.driver.checks == 1)
    }

    @Test func offlineRefusesChecksAndLeavesTheSchedulePreference() {
        let harness = Harness()
        harness.defaults.set("automatic", forKey: UpdateController.choiceKey)
        let controller = harness.controller()
        controller.launch()
        controller.setOffline(true)
        #expect(!controller.mayPerform(.scheduled))
        #expect(!controller.mayPerform(.userInitiated))
        controller.checkNow()
        #expect(harness.driver.checks == 0)
        #expect(harness.driver.schedule.isEmpty)
        #expect(controller.settingsState?.offline == true)
        controller.setOffline(false)
        #expect(controller.mayPerform(.scheduled))
    }

    @Test func offlineStartupMakesNoCheck() {
        let harness = Harness()
        harness.defaults.set("automatic", forKey: UpdateController.choiceKey)
        let controller = harness.controller(offline: true)
        controller.launch()
        // Sparkle may start, but its gate refuses every request until Offline is off.
        #expect(!controller.mayPerform(.scheduled))
        #expect(!controller.mayPerform(.userInitiated))
    }

    @Test func changingTheChoiceUpdatesTheRunningDriver() {
        let harness = Harness()
        harness.defaults.set("manual", forKey: UpdateController.choiceKey)
        let controller = harness.controller()
        controller.launch()
        controller.choose(.automatic)
        #expect(harness.driver.starts == [false])
        #expect(harness.driver.schedule == [true])
        #expect(harness.made == 1)
    }

    @Test func aBuildWithoutFeedSettingsHasNoControlsOrDriver() {
        let harness = Harness()
        let controller = harness.controller(settings: nil)
        controller.launch()
        controller.askIfNeeded()
        controller.choose(.automatic)
        controller.checkNow()
        #expect(harness.made == 0)
        #expect(harness.asked == 0)
        #expect(controller.settingsState == nil)
        #expect(harness.defaults.string(forKey: UpdateController.choiceKey) == nil)
    }

    @Test func aFailedStartLeavesTheUpdaterStopped() {
        let harness = Harness()
        harness.driver.failsToStart = true
        harness.defaults.set("automatic", forKey: UpdateController.choiceKey)
        let controller = harness.controller()
        controller.launch()
        controller.checkNow()
        #expect(harness.driver.checks == 0)
    }

    @Test func theDevelopmentBuildCarriesNoFeedSettings() {
        #expect(UpdateFeedSettings(info: Bundle.main.infoDictionary ?? [:]) == nil)
    }
}
