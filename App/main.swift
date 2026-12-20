import AppKit
import HaloUI

// AppKit owns the lifecycle: no storyboard and no SwiftUI App (design.md D4).
#if HALO_DISTRIBUTION
    guard let appDelegate = await AppLaunch.prepareShipping() else { exit(EXIT_FAILURE) }
    let app = NSApplication.shared
#else
    let app = NSApplication.shared
    let appDelegate = AppDelegate()
#endif
app.delegate = appDelegate
app.setActivationPolicy(.regular)
MainMenu.registerDefaults()
UndoneTextReporter.start()
app.mainMenu = MainMenu.make(checksForUpdates: appDelegate.updates.policy.isAvailable)
withExtendedLifetime(appDelegate) { app.run() }
