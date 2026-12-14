import AppKit

// AppKit owns the lifecycle: no storyboard and no SwiftUI App (design.md D4).
let app = NSApplication.shared
let appDelegate = AppDelegate()
app.delegate = appDelegate
app.setActivationPolicy(.regular)
MainMenu.registerDefaults()
app.mainMenu = MainMenu.make()
app.run()
