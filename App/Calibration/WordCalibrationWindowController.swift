import AppKit
import HaloCore
import HaloPlatform
import HaloUI
import SwiftUI

/// The Teach Halo Your Words window (add-word-calibration D2), opened from Home and from Settings › Dictionary. One
/// window: asking for it again brings it forward, and Say It on another word starts over with that word. Closing it
/// ends a take and forgets everything that was not saved.
@MainActor
final class WordCalibrationWindowController: NSObject, NSWindowDelegate {
    private let environment: WordCalibrationSession.Environment
    private(set) var session: WordCalibrationSession?
    private(set) var window: NSWindow?
    private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []

    init(environment: WordCalibrationSession.Environment) {
        self.environment = environment
        super.init()
        for (center, name) in [
            (NotificationCenter.default, NSApplication.didHideNotification),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.willSleepNotification),
        ] {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.session?.hidden() }
            }
            observers.append((center, token))
        }
    }

    isolated deinit {
        for (center, token) in observers { center.removeObserver(token) }
    }

    /// - Parameter word: the dictionary word Say It teaches; nil for the session.
    func show(word: String? = nil) {
        if window == nil || word != nil { start(word) }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// A dictation began (D11).
    func dictationStarted() {
        session?.dictationStarted()
    }

    /// A meeting is about to open its microphone (D18).
    func meetingStarted() {
        session?.meetingStarted()
    }

    /// The library opened while the window said it was closed.
    func libraryOpened() {
        session?.blockChanged()
    }

    func windowWillMiniaturize(_ notification: Notification) {
        session?.hidden()
    }

    /// A new session in the window, which `show` then puts on screen.
    func start(_ word: String?) {
        session?.cancelTake()
        var environment = environment
        environment.close = { [weak self] in self?.window?.close() }
        let session = WordCalibrationSession(word: word, environment: environment)
        self.session = session
        let host = NSHostingController(rootView: WordCalibrationHost(session: session))
        host.sizingOptions = []
        if let window {
            let frame = window.frame
            window.contentViewController = host
            window.setFrame(frame, display: true)
            return
        }
        let window = Self.makeWindow(host)
        window.delegate = self
        window.center()
        self.window = window
    }

    func windowWillClose(_ notification: Notification) {
        session?.cancelTake()
        session = nil
        window?.delegate = nil
        window = nil
    }

    /// A window showing a fixed state; the snapshot fixtures use it.
    static func makeWindow(state: WordCalibrationViewState, level: @escaping @MainActor () -> Double) -> NSWindow {
        let host = NSHostingController(
            rootView: WordCalibrationView(state: state, actions: WordCalibrationActions(level: level)))
        host.sizingOptions = []
        return makeWindow(host)
    }

    private static func makeWindow(_ host: NSViewController) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: WordCalibrationView.size),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.contentViewController = host
        window.title = WordCalibrationViewState.windowTitle
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isReleasedWhenClosed = false
        window.setContentSize(WordCalibrationView.size)
        return window
    }

    /// Why a take cannot start, from what the app knows now. `route` is the engine a dictation would use.
    static func block(
        libraryOpen: Bool, microphone: MicrophoneAccess, route: SpeechEngineID?, status: SpeechServiceStatus?,
        dictating: Bool, meeting: Bool
    ) -> WordCalibrationViewState.Block? {
        guard libraryOpen else { return .libraryClosed }
        switch microphone {
        case .granted: break
        case .notDetermined: return .microphone(denied: false)
        case .denied, .restricted: return .microphone(denied: true)
        }
        if route == nil {
            let loading = status?.engines.values.contains(.loading) ?? true
            return loading ? .modelLoading : .modelMissing
        }
        if dictating { return .dictating }
        return meeting ? .meeting : nil
    }
}

private struct WordCalibrationHost: View {
    let session: WordCalibrationSession

    var body: some View {
        WordCalibrationView(state: session.state, actions: session.actions)
    }
}
