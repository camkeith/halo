import AppKit

// AppKit owns the lifecycle: no storyboard and no SwiftUI App (design.md D4).
#if HALO_DISTRIBUTION
    let launch = AppLaunch.distribution(prepare: AppLaunch.prepareShipping)
#else
    let launch = AppLaunch.development {
        let app = NSApplication.shared
        let appDelegate = AppDelegate()
        app.delegate = appDelegate
        app.setActivationPolicy(.regular)
        app.mainMenu = MainMenu.make()
        withExtendedLifetime(appDelegate) { app.run() }
    }
#endif
if !launch.run() { exit(EXIT_FAILURE) }
