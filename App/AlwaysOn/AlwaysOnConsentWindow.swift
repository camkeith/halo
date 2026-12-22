import AppKit
import HaloCore
import HaloUI
import Observation
import SwiftUI

/// The consent sheet's state and its two buttons (add-always-on D7, D10, task 5.3). Only its Turn On button calls
/// `accepted`, after the voice detector is installed; Cancel, Escape and the close button record nothing.
@MainActor @Observable final class AlwaysOnConsentModel {
    struct Dependencies {
        /// The voice detector's state now, as the sheet shows it.
        var detector: @MainActor () -> AlwaysOnConsentState.Detector
        /// Installs the voice detector and answers whether it is ready.
        var download: @MainActor () async -> Bool
        var accepted: @MainActor () -> Void
        var close: @MainActor () -> Void
    }

    private let text: AlwaysOnConsentText
    @ObservationIgnored private let deps: Dependencies
    private var download: Task<Void, Never>?
    private var failed = false

    init(text: AlwaysOnConsentText, _ dependencies: Dependencies) {
        self.text = text
        deps = dependencies
    }

    var state: AlwaysOnConsentState { AlwaysOnConsentState(text: text, detector: detector) }

    /// Read at each draw, so Offline or an install from Settings shows at once.
    private var detector: AlwaysOnConsentState.Detector {
        let now = deps.detector()
        if now == .installed { return .installed }
        if download != nil {
            if case .downloading = now { return now }
            return .downloading(fraction: nil)
        }
        return failed && now == .missing ? .failed : now
    }

    /// Turn On Always-on: downloads the voice detector first when it is missing.
    func accept() {
        guard state.canAccept else { return }
        guard state.detector != .installed else { return finish() }
        failed = false
        download = Task { [weak self] in
            guard let self else { return }
            let ready = await deps.download()
            // Cancel or the close button came first: a late download never turns anything on.
            guard !Task.isCancelled else { return }
            download = nil
            if ready { finish() } else { failed = true }
        }
    }

    func cancel() {
        abandon()
        deps.close()
    }

    /// The window closed, by any path. The download may go on; it turns nothing on.
    func abandon() {
        download?.cancel()
        download = nil
    }

    /// Closes first, so the toast that says Always-on is on never shows in the closing window.
    private func finish() {
        deps.close()
        deps.accepted()
    }
}

/// The consent sheet in a window of its own, because the menu bar, the floating bar, a shortcut and the notch can
/// all ask for it while Halo has no other window.
@MainActor final class AlwaysOnConsentWindowController: NSObject, NSWindowDelegate {
    private(set) var window: NSWindow?
    private(set) var model: AlwaysOnConsentModel?

    /// Shows the sheet, or brings the open one forward.
    func show(
        text: AlwaysOnConsentText, detector: @escaping @MainActor () -> AlwaysOnConsentState.Detector,
        download: @escaping @MainActor () async -> Bool, accepted: @escaping @MainActor () -> Void
    ) {
        if window == nil {
            let model = AlwaysOnConsentModel(
                text: text,
                .init(
                    detector: detector, download: download, accepted: accepted,
                    close: { [weak self] in self?.window?.close() }))
            self.model = model
            let window = Self.makeWindow(model: model)
            window.delegate = self
            window.center()
            self.window = window
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        model?.abandon()
        model = nil
        window = nil
    }

    static func makeWindow(model: AlwaysOnConsentModel) -> NSWindow {
        // Not a `ToastContentWindow`: a toast must not cover the text being agreed to.
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 420),
            styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = AlwaysOnConsentText.title
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.contentViewController = NSHostingController(rootView: Content(model: model))
        // A window created in code is released on close by default, which would break its owner's reference.
        window.isReleasedWhenClosed = false
        return window
    }

    private struct Content: View {
        let model: AlwaysOnConsentModel

        var body: some View {
            AlwaysOnConsentSheet(state: model.state, cancel: model.cancel, accept: model.accept)
        }
    }
}
