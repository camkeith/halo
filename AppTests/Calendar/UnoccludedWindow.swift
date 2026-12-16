import AppKit

@testable import Halo

extension MainWindowController {
    /// Shows the window above other apps' normal windows. Calendar reads only while its window is visible on screen
    /// (review E11), and on a Mac in use, as on the self-hosted runner, another app's window can cover a normal one.
    func showUnoccluded() {
        window.level = .floating
        show()
    }
}
