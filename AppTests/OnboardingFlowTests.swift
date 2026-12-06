import Foundation
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// The step order per regime and skip (design.md D4), the stored progress and the launch route (D12).
@Suite @MainActor struct OnboardingFlowTests {
    @Test func accessibilityWithFullScope() {
        #expect(
            OnboardingFlow.steps(regime: .accessibility, scope: .full, skipped: [])
                == [.welcome, .microphone, .typing, .tryIt, .anywhere, .complete])
    }

    @Test func accessibilityWithTypingSkippedAddsHotkeyBeforeTryIt() {
        #expect(
            OnboardingFlow.steps(regime: .accessibility, scope: .notGranted, skipped: [.typing])
                == [.welcome, .microphone, .typing, .hotkey, .tryIt, .anywhere, .complete])
        #expect(
            OnboardingFlow.steps(regime: .accessibility, scope: .full, skipped: [.typing])
                == [.welcome, .microphone, .typing, .hotkey, .tryIt, .anywhere, .complete])
    }

    @Test func deviceControlNotGrantedKeepsHotkey() {
        #expect(
            OnboardingFlow.steps(regime: .deviceControl, scope: .notGranted, skipped: [])
                == [.welcome, .microphone, .typing, .hotkey, .tryIt, .anywhere, .complete])
    }

    @Test func protectionOverrideAlwaysAsksInputMonitoringFirst() {
        let expected: [OnboardingStep] = [.welcome, .microphone, .hotkey, .typing, .tryIt, .anywhere, .complete]
        for scope in ControlScope.allCases {
            for skipped: Set<OnboardingStep> in [[], [.typing], [.hotkey], [.microphone, .typing, .hotkey]] {
                #expect(OnboardingFlow.steps(regime: .protectionOverride, scope: scope, skipped: skipped) == expected)
            }
        }
    }

    /// Any app follows Try it and precedes Complete on every regime and skip combination (add-dictation D12).
    @Test func anywhereSitsBetweenTryItAndCompleteEverywhere() {
        let skips: [Set<OnboardingStep>] = [
            [], [.typing], [.hotkey], [.microphone], [.tryIt], [.anywhere], [.typing, .hotkey],
            [.microphone, .typing, .hotkey, .tryIt, .anywhere],
        ]
        for regime in [PermissionRegime.accessibility, .deviceControl, .protectionOverride] {
            for scope in ControlScope.allCases {
                for skipped in skips {
                    let steps = OnboardingFlow.steps(regime: regime, scope: scope, skipped: skipped)
                    #expect(steps.suffix(3) == [.tryIt, .anywhere, .complete], "\(regime) \(scope) \(skipped)")
                    #expect(steps.filter { $0 == .anywhere }.count == 1)
                }
            }
        }
    }

    @Test func savedAnywhereRoutesToIt() {
        withSuite { progress in
            progress.step = .anywhere
            #expect(LaunchRoute.decide(progress: progress).route == .onboarding(.anywhere))
            #expect(progress.defaults.string(forKey: "onboarding.step") == "anywhere")
        }
    }

    /// A suite removed after the test, so nothing reaches the app's real defaults domain.
    private func withSuite(_ body: (OnboardingProgress) -> Void) {
        let name = "OnboardingFlowTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        body(OnboardingProgress(defaults: defaults))
    }

    @Test func progressRoundTrip() {
        withSuite { progress in
            #expect(!progress.completed)
            #expect(progress.step == nil)
            #expect(progress.skipped.isEmpty)
            #expect(!progress.downloadConsent)
            progress.completed = true
            progress.step = .hotkey
            progress.skipped = [.typing, .microphone]
            progress.downloadConsent = true
            progress.removedModels = ["parakeet-ultra-coreml"]
            let reread = OnboardingProgress(defaults: progress.defaults)
            #expect(reread.completed)
            #expect(reread.step == .hotkey)
            #expect(reread.skipped == [.typing, .microphone])
            #expect(reread.downloadConsent)
            #expect(reread.removedModels == Set(["parakeet-ultra-coreml"]))
            #expect(progress.defaults.stringArray(forKey: "onboarding.skipped") == ["microphone", "typing"])
            #expect(progress.defaults.stringArray(forKey: "onboarding.removedModels") == ["parakeet-ultra-coreml"])
            #expect(progress.defaults.string(forKey: "onboarding.step") == "hotkey")
        }
    }

    @Test func emptyDefaultsRouteToWelcome() {
        withSuite { progress in
            let decision = LaunchRoute.decide(progress: progress)
            #expect(decision.route == .onboarding(.welcome))
            #expect(!decision.resumeInstalls)
        }
    }

    @Test func savedStepRoutesToIt() {
        withSuite { progress in
            progress.step = .typing
            #expect(LaunchRoute.decide(progress: progress).route == .onboarding(.typing))
        }
    }

    @Test func consentWhileIncompleteResumesInstalls() {
        withSuite { progress in
            progress.downloadConsent = true
            #expect(LaunchRoute.decide(progress: progress).resumeInstalls)
        }
    }

    @Test func completedRoutesToMainWindow() {
        withSuite { progress in
            progress.completed = true
            progress.downloadConsent = true
            progress.step = .tryIt
            let decision = LaunchRoute.decide(progress: progress)
            #expect(decision.route == .mainWindow)
            // Open Halo can be pressed mid-download, so a later launch still resumes the installs (D8).
            #expect(decision.resumeInstalls)
        }
    }

    @Test func completedWithoutConsentResumesNothing() {
        withSuite { progress in
            progress.completed = true
            let decision = LaunchRoute.decide(progress: progress)
            #expect(decision.route == .mainWindow)
            #expect(!decision.resumeInstalls)
        }
    }
}
