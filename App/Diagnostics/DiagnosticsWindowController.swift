import AppKit
import HaloCore
import HaloModels
import HaloPlatform
import HaloUI
import SwiftUI

/// The Diagnostics window (design.md D11): the shared health report, model readiness and the speech status, live
/// while the window is open, with each row's fix wired to System Settings and the Settings guide, Quit and Reopen
/// or the model store.
final class DiagnosticsWindowController: NSObject, NSWindowDelegate {
    /// A window showing fixed content; the snapshot fixtures and tests use it directly.
    static func makeWindow(state: DiagnosticsViewState, actions: DiagnosticsActions) -> NSWindow {
        makeWindow(rootView: DiagnosticsView(state: state, actions: actions))
    }

    private static func makeWindow(rootView: some View) -> NSWindow {
        let size = NSSize(
            width: HaloTokens.Layout.diagnosticsWindowWidth, height: HaloTokens.Layout.diagnosticsWindowHeight)
        let window = ToastContentWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let hosting = NSHostingController(rootView: window.contentWithToast(rootView))
        // The window keeps its token size: SwiftUI measures below the titlebar, so its sizes would add 32 pt.
        hosting.sizingOptions = []
        window.contentViewController = hosting
        window.title = "Halo Diagnostics"
        // A window created in code is released on close by default, which would break reopening it.
        window.isReleasedWhenClosed = false
        window.setContentSize(size)
        // Opens tall enough for a healthy report, but still fits a small screen, where macOS shortens it.
        window.contentMinSize = NSSize(width: size.width, height: HaloTokens.Layout.diagnosticsWindowMinHeight)
        return window
    }

    private let live: DiagnosticsLive
    private let monitor: HealthMonitor
    private let coordinator: ResourceCoordinator?
    private let speech: SpeechServiceClient?
    private let selfTests: ModelSelfTests?
    private var window: NSWindow?
    private var guide: SettingsGuidePanel?
    private var liveToken: HealthMonitor.LiveToken?
    private var speechTask: Task<Void, Never>?
    /// Turns Copy Report's "Copied" back after a moment.
    private var copiedTask: Task<Void, Never>?
    /// Typing and hotkey panes opened from a fix; checked again after Halo comes back (D5 "Known caches").
    private var openedPanes: Set<SystemSettingsPane> = []
    private var staleTask: Task<Void, Never>?
    private var activationObserver: (any NSObjectProtocol)?

    /// How long a check may stay off after Halo comes back before Quit and Reopen is offered (D5 `staleDelay`).
    private static let staleDelay: Duration = .seconds(3)

    init(
        monitor: HealthMonitor, coordinator: ResourceCoordinator?, speech: SpeechServiceClient?,
        selfTests: ModelSelfTests? = nil, dictation: DictationWiring?
    ) {
        self.selfTests = selfTests
        self.monitor = monitor
        self.coordinator = coordinator
        self.speech = speech
        live = DiagnosticsLive(
            monitor: monitor, coordinator: coordinator, speech: speech?.latest, selfTests: selfTests,
            dictation: dictation)
        super.init()
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkStaleAfterReturn() }
        }
    }

    isolated deinit {
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        speechTask?.cancel()
        copiedTask?.cancel()
        staleTask?.cancel()
    }

    func show() {
        let window = window ?? makeLiveWindow()
        monitor.refresh()
        if liveToken == nil {
            let token = monitor.beginLive()
            liveToken = token
            watchPermissionRepairs(token)
        }
        refreshSpeech()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        guide?.close()
        liveToken?.end()
        liveToken = nil
        staleTask?.cancel()
        openedPanes.removeAll()
        live.stale.removeAll()
        speechTask?.cancel()
        speechTask = nil
    }

    var actions: DiagnosticsActions {
        DiagnosticsActions(
            fix: { [weak self] id in self?.perform(id) },
            copyReport: { [weak self] in self?.copyReport() }
        )
    }

    private func makeLiveWindow() -> NSWindow {
        let window = Self.makeWindow(rootView: DiagnosticsHost(live: live, actions: actions))
        window.delegate = self
        window.center()
        self.window = window
        return window
    }

    /// Asks the speech service for its status now (`prepare`, which starts any load not yet running, unless a model
    /// check waits for one), then reads it once a second while an engine is loading. The window shows the shared
    /// latest status (add-model-self-test D9).
    private func refreshSpeech() {
        guard let speech, speechTask == nil else { return }
        speechTask = Task { [weak self] in
            let checking = self?.selfTests?.isChecking ?? false
            let status = await AppDelegate.refreshSpeechStatus(speech, checking: checking)
            guard let self, !Task.isCancelled else { return }
            live.speechFailed = status == nil
            // Follows the loads with `status()`: `prepare` would mark a missing Parakeet v2 or a failed model loading
            // again on every call, so the window would ask every second while open and restart a failed load.
            if let status { await speech.followLoads(from: status) }
            // A closed window cancelled this task and cleared it; a reopened one may already run the next.
            if !Task.isCancelled { speechTask = nil }
        }
    }

    private func perform(_ id: String) {
        guard let fix = DiagnosticsFix(id: id) else { return }
        switch fix {
        case .requestMicrophone:
            Task { [weak self] in
                _ = await PermissionRequests.microphone()
                self?.monitor.refresh()
            }
        case .open(let pane):
            guard pane.requestAndOpen() else { return }
            if pane == .typing || pane == .inputMonitoring { openedPanes.insert(pane) }
            let guide = guide ?? SettingsGuidePanel(anchorWindow: window)
            self.guide = guide
            let report = monitor.report
            guide.show(pane: pane, regime: report.regime)
            watchGrant(pane)
        case .quitAndReopen:
            Relaunch.quitAndReopen()
        case .install(let model):
            coordinator?.install(model)
        case .openMenuBar:
            if let url = StatusItemPlacement.menuBarSettingsURL { NSWorkspace.shared.open(url) }
        }
    }

    /// Marks the guide Allowed when the check for its pane turns on; the window keeps the monitor polling.
    private func watchGrant(_ pane: SystemSettingsPane) {
        guard let guide, guide.pane == pane else { return }
        let report = monitor.report
        if Self.isGranted(pane, report) {
            guide.markAllowed()
            return
        }
        withObservationTracking {
            _ = monitor.report
        } onChange: { [weak self] in
            Task { @MainActor in self?.watchGrant(pane) }
        }
    }

    static func isGranted(_ pane: SystemSettingsPane, _ report: HealthReport) -> Bool {
        switch pane {
        case .microphone: report.microphone == .granted
        case .typing: report.scope != .notGranted
        case .inputMonitoring: report.hotkeyReady
        case .keyboard: report.globe == .doNothing
        case .sound: report.inputDevice != nil
        // Diagnostics never opens the meeting panes; Settings › Meetings shows their state (add-meeting-capture D17).
        case .systemAudio, .calendars: false
        }
    }

    func copyReportToPasteboard() {
        monitor.refresh()
        copyReport()
    }

    /// Copies the report, then confirms: the button reads "Copied" for a moment and VoiceOver hears it (QA DIAG-9).
    func copyReport(to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        let inputs = live.inputs(voiceOverRunning: NSWorkspace.shared.isVoiceOverEnabled)
        pasteboard.setString(DiagnosticsInputs.reportText(inputs), forType: .string)
        live.copied = true
        DictationsModel.postAnnouncement(DiagnosticsViewState.copiedTitle)
        copiedTask?.cancel()
        copiedTask = Task { [weak self] in
            try? await Task.sleep(for: DiagnosticsViewState.copiedDuration)
            guard !Task.isCancelled else { return }
            self?.live.copied = false
        }
    }

    /// Copy Report's confirmation is showing (tests read it).
    var reportCopied: Bool { live.copied }

    private func watchPermissionRepairs(_ token: HealthMonitor.LiveToken) {
        guard liveToken === token else { return }
        let report = monitor.report
        openedPanes = openedPanes.filter { DiagnosticsInputs.needsRelaunchCheck($0, report) }
        live.stale = live.stale.intersection(openedPanes)
        withObservationTracking {
            _ = monitor.report
        } onChange: { [weak self, weak token] in
            Task { @MainActor in
                if let token { self?.watchPermissionRepairs(token) }
            }
        }
    }

    /// After Halo comes back from a pane it opened, a check still off `staleDelay` later offers Quit and Reopen.
    private func checkStaleAfterReturn() {
        let panes = openedPanes.subtracting(live.stale)
        guard !panes.isEmpty else { return }
        staleTask?.cancel()
        staleTask = Task { [weak self] in
            try? await Task.sleep(for: Self.staleDelay)
            guard let self, !Task.isCancelled else { return }
            monitor.refresh()
            let report = monitor.report
            for pane in panes.intersection(openedPanes) where DiagnosticsInputs.needsRelaunchCheck(pane, report) {
                live.stale.insert(pane)
            }
        }
    }
}

/// What the live window reads; the health report and readiness come from their own observable owners.
@Observable final class DiagnosticsLive {
    /// The window's own ask got no answer, so an earlier status says nothing about now.
    var speechFailed = false
    var stale: Set<SystemSettingsPane> = []
    var copied = false

    @ObservationIgnored private let monitor: HealthMonitor
    @ObservationIgnored private let coordinator: ResourceCoordinator?
    @ObservationIgnored private let speech: LatestSpeechStatus?
    @ObservationIgnored private let selfTests: ModelSelfTests?
    @ObservationIgnored private let dictation: DictationWiring?

    init(
        monitor: HealthMonitor, coordinator: ResourceCoordinator?, speech: LatestSpeechStatus?,
        selfTests: ModelSelfTests?, dictation: DictationWiring?
    ) {
        self.monitor = monitor
        self.coordinator = coordinator
        self.speech = speech
        self.selfTests = selfTests
        self.dictation = dictation
    }

    func inputs(voiceOverRunning: Bool) -> DiagnosticsInputs {
        let key: DictationKey? =
            if let dictation {
                dictation.settings.availableInstructionKey(voiceOverRunning: voiceOverRunning)
            } else {
                .fn
            }
        let latest = speechFailed ? nil : speech?.value
        return DiagnosticsInputs(
            report: monitor.report, readiness: coordinator?.readiness ?? [:], speech: latest,
            speechAnswered: speechFailed || latest != nil,
            route: selfTests?.speechRoute(pin: dictation?.settings.speechPin), stale: stale,
            checkedAt: monitor.checkedAt,
            key: key, listener: dictation?.controller.listener ?? .off,
            menuBarIconHidden: StatusItemPlacement.current.hidden, copied: copied)
    }
}

private struct DiagnosticsHost: View {
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverRunning

    let live: DiagnosticsLive
    let actions: DiagnosticsActions

    var body: some View {
        DiagnosticsView(
            state: DiagnosticsInputs.makeState(live.inputs(voiceOverRunning: voiceOverRunning)), actions: actions)
    }
}
