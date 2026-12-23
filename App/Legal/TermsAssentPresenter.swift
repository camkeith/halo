import AppKit
import HaloPlatform
import HaloUI
import SwiftUI

/// Shows the Terms sheet on the launch window until Agree records the current version or Quit leaves Halo
/// (update-legal-terms OD-15).
@MainActor
enum TermsAssentPresenter {
    static func present(
        on parent: NSWindow, openTerms: @escaping @MainActor () -> Void,
        openPrivacy: @escaping @MainActor () -> Void, agree: @escaping @MainActor () -> Void,
        quit: @escaping @MainActor () -> Void
    ) -> NSWindow {
        let sheet = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: TermsAssentSheet.width, height: 240),
            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        sheet.title = TermsAssentSheet.title
        sheet.titleVisibility = .hidden
        sheet.titlebarAppearsTransparent = true
        sheet.isReleasedWhenClosed = false
        // AppKit refuses to quit while a sheet is open, without asking the app, so Quit did nothing.
        sheet.preventsApplicationTerminationWhenModal = false
        let root = TermsAssentSheet(openTerms: openTerms, openPrivacy: openPrivacy, agree: agree, quit: quit)
        let host = NSHostingController(rootView: root)
        host.sizingOptions = []
        sheet.contentViewController = host
        let height = max(host.view.fittingSize.height, 200)
        sheet.setContentSize(NSSize(width: TermsAssentSheet.width, height: height))
        parent.beginSheet(sheet)
        return sheet
    }

    /// The sheet's content as its own window, for the snapshot registry.
    static func snapshotWindow() -> NSWindow {
        let root = TermsAssentSheet(openTerms: {}, openPrivacy: {}, agree: {}, quit: {})
        let host = NSHostingView(rootView: root)
        let height = max(host.fittingSize.height, 200)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: TermsAssentSheet.width, height: height),
            styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = TermsAssentSheet.title
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.contentViewController = NSHostingController(rootView: root)
        window.setContentSize(NSSize(width: TermsAssentSheet.width, height: height))
        return window
    }
}
