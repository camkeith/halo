import AppKit

// AppKit owns the lifecycle: no storyboard and no SwiftUI App (design.md D4).
#if HALO_DISTRIBUTION
    if !(await AppLaunch.runShipping()) { exit(EXIT_FAILURE) }
#else
    let app = NSApplication.shared
    let appDelegate = AppDelegate()
    app.delegate = appDelegate
    app.setActivationPolicy(.regular)
    app.mainMenu = MainMenu.make()
    withExtendedLifetime(appDelegate) { app.run() }
#endif
