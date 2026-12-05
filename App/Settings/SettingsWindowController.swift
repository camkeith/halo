import AppKit
import HaloCore
import HaloPlatform
import HaloUI
import Observation
import SwiftUI

/// The Settings window (add-dictation design.md D11): one instance, an `NSTabViewController` with the toolbar tab
/// style and the General and Dictation tabs, opening on Dictation; titled, closable, not resizable, full-size content,
/// 600 by 620. Each pane is a grouped form that owns its scroll view and paints `ground` under the toolbar. Changes
/// write `DictationSettings` at once, so the controller applies them at the next key event. The Microphone meter runs
/// its own capture only while the window is key, Microphone is allowed and no dictation runs.
final class SettingsWindowController: NSObject, NSWindowDelegate {
    /// Where the window reads and what it does; the app passes the live pieces, tests pass fakes.
    struct Sources {
        var settings: DictationSettings
        /// The health report (observable through `HealthMonitor`).
        var report: @MainActor () -> HealthReport
        var refreshHealth: @MainActor () -> Void
        var listener: @MainActor () -> ListenerState
        var backgroundDelivery: @MainActor () -> BackgroundDelivery
        /// A dictation is listening, paused or finalizing.
        var dictationRunning: @MainActor () -> Bool
        var inactiveSeconds: @MainActor () -> TimeInterval
        var environment: @MainActor () -> InputEnvironment
        /// Asks the speech service for its status.
        var fetchSpeech: @MainActor () async -> SpeechServiceStatus?
        /// Parakeet Ultra's download or verification runs (observable through `ResourceCoordinator`).
        var ultraDownloading: @MainActor () -> Bool
        var makeCapture: @MainActor () -> any MicrophoneCapturing
        var loginItem: LoginItem
        var recorder: @MainActor (DictationSettingsViewState.Shortcut) -> AnyView
        var openPane: @MainActor (SystemSettingsPane) -> Void
        var requestMicrophone: @MainActor () async -> Void
        var showDiagnostics: @MainActor () -> Void
        var downloadModels: @MainActor () -> Void
    }

    static var contentSize: NSSize {
        NSSize(width: HaloTokens.Layout.settingsWindowWidth, height: HaloTokens.Layout.settingsWindowHeight)
    }

    /// A window over the two panes; the live window, the snapshot fixtures and tests use it.
    static func makeWindow(general: some View, dictation: some View) -> NSWindow {
        let size = contentSize
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar
        tabs.addTabViewItem(item(general, label: "General", symbol: "gearshape", size: size))
        tabs.addTabViewItem(item(dictation, label: "Dictation", symbol: "mic", size: size))
        tabs.selectedTabViewItemIndex = 1
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.toolbarStyle = .preference
        // Without it macOS 26 draws the preference toolbar over an opaque band with a hairline, whatever scrolls
        // below; with it the pane's ground runs under the toolbar and the tabs sit on glass (measured 2026-12-04).
        window.titlebarAppearsTransparent = true
        window.contentViewController = tabs
        // A window created in code is released on close by default, which would break reopening it.
        window.isReleasedWhenClosed = false
        window.setContentSize(size)
        return window
    }

    private static func item(_ view: some View, label: String, symbol: String, size: NSSize) -> NSTabViewItem {
        let hosting = NSHostingController(rootView: view)
        // The window keeps its token size: the tab view controller would otherwise resize it to SwiftUI's fit.
        hosting.sizingOptions = []
        hosting.preferredContentSize = size
        let item = NSTabViewItem(viewController: hosting)
        item.label = label
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        return item
    }

    private let sources: Sources
    private let live = SettingsLive()
    private(set) var window: NSWindow?
    private var isKey = false
    private var capture: (any MicrophoneCapturing)?
    private var meterTask: Task<Void, Never>?
    private var captureEvents: Task<Void, Never>?
    private var speechTask: Task<Void, Never>?
    /// The device the meter captures from, so a change restarts it.
    private var meterDevice: String??

    /// How often the meter samples the capture's level.
    private static let meterInterval: Duration = .milliseconds(33)

    init(sources: Sources) {
        self.sources = sources
        super.init()
    }

    isolated deinit {
        stopMeter()
        speechTask?.cancel()
    }

    /// The meter's capture runs (tests read it).
    var meterRunning: Bool { capture != nil }

    func show() {
        let window = window ?? makeLiveWindow()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        isKey = true
        sources.refreshHealth()
        refreshEnvironment()
        live.loginItem = sources.loginItem.status()
        refreshSpeech()
        updateMeter()
    }

    func windowDidResignKey(_ notification: Notification) {
        isKey = false
        updateMeter()
    }

    func windowWillClose(_ notification: Notification) {
        isKey = false
        updateMeter()
        speechTask?.cancel()
        speechTask = nil
    }

    // MARK: Window

    private func makeLiveWindow() -> NSWindow {
        let general = GeneralHost(live: live, actions: generalActions)
        let dictation = DictationHost(live: live, sources: sources, actions: dictationActions)
        let window = Self.makeWindow(general: general, dictation: dictation)
        window.delegate = self
        window.center()
        self.window = window
        live.environment = sources.environment()
        live.loginItem = sources.loginItem.status()
        observeMeterConditions()
        observeDownloads()
        return window
    }

    private var generalActions: GeneralSettingsActions {
        GeneralSettingsActions(
            setOpenAtLogin: { [weak self] on in
                guard let self else { return }
                sources.loginItem.set(on)
                live.loginItem = sources.loginItem.status()
            },
            openLoginItems: { [weak self] in self?.sources.loginItem.openSystemSettingsLoginItems() })
    }

    private var dictationActions: DictationSettingsActions {
        let settings = sources.settings
        return DictationSettingsActions(
            setKey: { key in settings.key = DictationKey(rawValue: key.rawValue) ?? .fn },
            setKeyBehavior: { behavior in
                settings.keyBehavior = DictationKeyBehavior(rawValue: behavior.rawValue) ?? .hold
            },
            setControlOption: { settings.controlOption = $0 },
            setKeySpace: { settings.keySpace = $0 },
            setLanguage: { id in
                if let language = DictationLanguage(rawValue: id) { settings.language = language }
            },
            setMicrophone: { [weak self] uid in self?.choose(microphone: uid) },
            status: { [weak self] action in self?.perform(action) },
            openKeyboardSettings: { [weak self] in self?.sources.openPane(.keyboard) },
            downloadModels: { [weak self] in self?.sources.downloadModels() })
    }

    private func choose(microphone uid: String?) {
        let settings = sources.settings
        guard let uid else {
            settings.microphone = .automatic
            settings.microphoneName = nil
            return
        }
        settings.microphoneName = live.environment.devices.first { $0.uid == uid }?.name
        settings.microphone = .device(uid: uid)
    }

    private func perform(_ action: DictationSettingsViewState.StatusAction) {
        switch action {
        case .openInputMonitoring: sources.openPane(.inputMonitoring)
        case .openMicrophone: sources.openPane(.microphone)
        case .openTyping: sources.openPane(.typing)
        case .showDiagnostics: sources.showDiagnostics()
        case .allowMicrophone:
            Task { [weak self] in
                await self?.sources.requestMicrophone()
                self?.sources.refreshHealth()
            }
        }
    }

    private func refreshEnvironment() {
        let environment = sources.environment()
        if environment != live.environment { live.environment = environment }
    }

    /// Asks the speech service now, then once a second while Parakeet Ultra loads.
    private func refreshSpeech() {
        guard speechTask == nil else { return }
        speechTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let fetch = self?.sources.fetchSpeech else { return }
                let status = await fetch()
                guard let self, !Task.isCancelled else { return }
                if let status { live.speech = status }
                guard status?.engines[.ultra] == .loading else { break }
                try? await Task.sleep(for: .seconds(1))
            }
            self?.speechTask = nil
        }
    }

    /// A finished download changes what the speech service can load, so it is asked again.
    private func observeDownloads() {
        withObservationTracking {
            _ = sources.ultraDownloading()
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if self.isKey { self.refreshSpeech() }
                self.observeDownloads()
            }
        }
    }

    // MARK: Meter

    /// The meter follows the window's key state, the Microphone grant, running dictations and the chosen device.
    private func observeMeterConditions() {
        withObservationTracking {
            _ = sources.report().microphone
            _ = sources.dictationRunning()
            _ = sources.settings.microphone
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.updateMeter()
                self?.observeMeterConditions()
            }
        }
    }

    private func updateMeter() {
        let wanted = isKey && sources.report().microphone == .granted && !sources.dictationRunning()
        guard wanted else {
            stopMeter()
            return
        }
        let device = resolvedDevice()
        if capture != nil, meterDevice == .some(device) { return }
        stopMeter()
        startMeter(device: device)
    }

    private func resolvedDevice() -> String? {
        let environment = live.environment
        return sources.settings.microphone.resolve(
            defaultInput: environment.defaultInput, devices: environment.devices, lidClosed: environment.lidClosed
        ).device?.uid
    }

    private func startMeter(device: String?) {
        let capture = sources.makeCapture()
        capture.select(deviceUID: device)
        do {
            try capture.start()
        } catch {
            return
        }
        self.capture = capture
        meterDevice = .some(device)
        let events = capture.events
        captureEvents = Task { [weak self] in
            for await _ in events {
                // A device change or loss: read the devices again and follow the resolution.
                self?.refreshEnvironment()
                self?.meterDevice = nil
                self?.updateMeter()
            }
        }
        meterTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let capture = self.capture else { return }
                let level = capture.level
                if abs(level - live.level) >= 0.1 { live.level = level }
                try? await Task.sleep(for: Self.meterInterval)
            }
        }
    }

    private func stopMeter() {
        meterTask?.cancel()
        meterTask = nil
        captureEvents?.cancel()
        captureEvents = nil
        capture?.stop()
        capture = nil
        meterDevice = nil
        live.level = MicrophoneCapture.floor
    }
}

/// What the live window holds besides the observable sources: the devices, the speech status, the login item and the
/// meter's level.
@Observable final class SettingsLive {
    var environment = InputEnvironment(defaultInput: nil, devices: [], lidClosed: false)
    var speech: SpeechServiceStatus?
    var loginItem = GeneralSettingsViewState.LoginItem.notRegistered
    var level = MicrophoneCapture.floor
}

private struct GeneralHost: View {
    let live: SettingsLive
    let actions: GeneralSettingsActions

    var body: some View {
        GeneralSettingsView(state: GeneralSettingsViewState(loginItem: live.loginItem), actions: actions)
    }
}

private struct DictationHost: View {
    let live: SettingsLive
    let sources: SettingsWindowController.Sources
    let actions: DictationSettingsActions

    var body: some View {
        let inputs = SettingsInputs(
            settings: sources.settings, report: sources.report(), environment: live.environment,
            listener: sources.listener(), backgroundDelivery: sources.backgroundDelivery(),
            inactiveSeconds: sources.inactiveSeconds(), speech: live.speech,
            ultraDownloading: sources.ultraDownloading(),
            level: live.level)
        DictationSettingsView(state: SettingsInputs.makeState(inputs), actions: actions, recorder: sources.recorder)
    }
}
