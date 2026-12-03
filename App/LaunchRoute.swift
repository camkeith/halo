import HaloUI

/// Where a launch goes (design.md D12): onboarding at the saved step, or the main window once onboarding is
/// complete. Installs resume whenever download consent is stored, also after onboarding is complete, because Open
/// Halo can be pressed while the models still download (D8); a ready model is skipped.
enum LaunchRoute: Equatable {
    case onboarding(OnboardingStep)
    case mainWindow

    static func decide(progress: OnboardingProgress) -> (route: LaunchRoute, resumeInstalls: Bool) {
        let route: LaunchRoute = progress.completed ? .mainWindow : .onboarding(progress.step ?? .welcome)
        return (route, progress.downloadConsent)
    }
}
