import AppKit

// AppKit owns the lifecycle: no storyboard and no SwiftUI App (design.md D4).
#if HALO_DISTRIBUTION
    let distribution = true
#else
    let distribution = false
#endif
let started = AppDelegate.runLaunch(distribution: distribution) {
    let app = NSApplication.shared
    let appDelegate = AppDelegate()
    app.delegate = appDelegate
    app.setActivationPolicy(.regular)
    app.mainMenu = MainMenu.make()
    withExtendedLifetime(appDelegate) { app.run() }
}
if !started { exit(EXIT_FAILURE) }
