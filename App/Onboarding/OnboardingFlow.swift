import Foundation
import HaloCore
import HaloPlatform
import HaloUI

/// Which onboarding steps run, in order, for the running permission regime (design.md D4). A later change adds a
/// step as one case, one view and one line here (D12).
enum OnboardingFlow {
    /// Welcome, the numbered steps, then Complete. Before 27.3 Input Monitoring joins before Try it only when typing
    /// is skipped or not fully granted, because full typing trust also lets a listen-only tap see keys (K2). On
    /// 27.3 and later the light ask (Input Monitoring) comes before System & App Protection Override. Shortcuts
    /// (add-onboarding-shortcuts D1) follows Try it, and Any app (add-dictation D12) follows Shortcuts, on every
    /// regime. The store edition always asks for Input Monitoring, then offers pasting (add-macos-testflight D3).
    static func steps(regime: PermissionRegime, scope: ControlScope, skipped: Set<OnboardingStep>) -> [OnboardingStep] {
        switch HaloEdition.isAppStore ? .protectionOverride : regime {
        case .accessibility, .deviceControl:
            let hotkey = skipped.contains(.typing) || scope != .full
            return [.welcome, .microphone, .typing] + (hotkey ? [.hotkey] : []) + [
                .tryIt, .shortcuts, .anywhere, .complete,
            ]
        case .protectionOverride:
            return [.welcome, .microphone, .hotkey, .typing, .tryIt, .shortcuts, .anywhere, .complete]
        }
    }
}

/// Onboarding progress in an injected `UserDefaults`, so tests use a suite (design.md D12). Try it's language is
/// the dictation setting `dictation.language` (add-dictation D12), not part of the progress.
struct OnboardingProgress {
    static let completedKey = "onboarding.completed"
    static let stepKey = "onboarding.step"
    static let skippedKey = "onboarding.skipped"
    static let downloadConsentKey = "onboarding.downloadConsent"
    private static let consentedModelIDsKey = "onboarding.consentedModelIDs"
    private static let downloadInterruptedKey = "onboarding.downloadInterrupted"
    /// Present only after the user changes a check. The array is the checked model ids.
    static let downloadSelectionKey = "onboarding.downloadSelection"
    /// Onboarding model ids the user removed. Consent stays stored; a later launch does not download these again.
    static let removedModelsKey = "onboarding.removedModels"

    let defaults: UserDefaults

    var completed: Bool {
        get { defaults.bool(forKey: Self.completedKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.completedKey) }
    }

    /// The step to reopen at; nil before the first step is stored or for an unknown value.
    var step: OnboardingStep? {
        get { defaults.string(forKey: Self.stepKey).flatMap(OnboardingStep.init(rawValue:)) }
        nonmutating set { defaults.set(newValue?.rawValue, forKey: Self.stepKey) }
    }

    var skipped: Set<OnboardingStep> {
        get { Set((defaults.stringArray(forKey: Self.skippedKey) ?? []).compactMap(OnboardingStep.init(rawValue:))) }
        nonmutating set { defaults.set(newValue.map(\.rawValue).sorted(), forKey: Self.skippedKey) }
    }

    var downloadConsent: Bool {
        get { defaults.bool(forKey: Self.downloadConsentKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.downloadConsentKey) }
    }

    /// The last accepted checklist download. Older builds stored only a flag and the selection.
    var consentedModelIDs: [String]? {
        get {
            guard defaults.object(forKey: Self.consentedModelIDsKey) != nil else { return nil }
            return defaults.stringArray(forKey: Self.consentedModelIDsKey) ?? []
        }
        nonmutating set { defaults.set(newValue, forKey: Self.consentedModelIDsKey) }
    }

    /// Offline interrupted consented downloads. Only an admitted explicit download clears this marker.
    var downloadInterrupted: Bool {
        get { defaults.bool(forKey: Self.downloadInterruptedKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.downloadInterruptedKey) }
    }

    /// Nil until the user changes a check. Then the checked model ids, including an empty selection.
    var downloadSelection: [String]? {
        get {
            guard defaults.object(forKey: Self.downloadSelectionKey) != nil else { return nil }
            return defaults.stringArray(forKey: Self.downloadSelectionKey) ?? []
        }
        nonmutating set {
            if let newValue {
                defaults.set(newValue, forKey: Self.downloadSelectionKey)
            } else {
                defaults.removeObject(forKey: Self.downloadSelectionKey)
            }
        }
    }

    /// Onboarding models a confirmed removal took out. Empty until the user removes one.
    var removedModels: Set<String> {
        get { Set(defaults.stringArray(forKey: Self.removedModelsKey) ?? []) }
        nonmutating set { defaults.set(newValue.sorted(), forKey: Self.removedModelsKey) }
    }
}
