import HaloUI

/// Where a launch goes (design.md D12): onboarding at the saved step, or the main window once onboarding is
/// complete. Installs resume when download consent is stored and onboarding is incomplete.
enum LaunchRoute: Equatable {
    case onboarding(OnboardingStep)
    case mainWindow

    static func decide(progress: OnboardingProgress) -> (route: LaunchRoute, resumeInstalls: Bool) {
        guard !progress.completed else { return (.mainWindow, false) }
        return (.onboarding(progress.step ?? .welcome), progress.downloadConsent)
    }
}
