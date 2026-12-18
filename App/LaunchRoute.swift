import AppKit
import HaloUI

/// Where a launch goes (design.md D12): onboarding at the saved step, or the main window once onboarding is
/// complete. Installs resume with saved consent unless Offline paused them. Open Halo can be pressed while
/// models still download (D8); a ready model is skipped.
enum LaunchRoute: Equatable {
    case onboarding(OnboardingStep)
    case mainWindow

    static func decide(progress: OnboardingProgress) -> (route: LaunchRoute, resumeInstalls: Bool) {
        let route: LaunchRoute = progress.completed ? .mainWindow : .onboarding(progress.step ?? .welcome)
        return (route, progress.downloadConsent && !progress.downloadInterrupted)
    }

    /// Whether macOS opened Halo as a login item: the launch's `kAEOpenApplication` event says so. The current event
    /// is readable only until `applicationDidFinishLaunching` returns.
    static func openedAtLogin(_ event: NSAppleEventDescriptor?) -> Bool {
        guard let event, event.eventClass == AEEventClass(kCoreEventClass),
            event.eventID == AEEventID(kAEOpenApplication)
        else { return false }
        return event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
            == OSType(keyAELaunchedAsLogInItem)
    }

    /// A login launch starts without a window (add-startup-setting D3), unless setup or the Terms need the user.
    func showsWindow(openedAtLogin: Bool, termsNeeded: Bool) -> Bool {
        self != .mainWindow || !openedAtLogin || termsNeeded
    }
}
