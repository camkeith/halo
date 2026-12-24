import AppKit
import HaloPlatform
import HaloUI
import Observation
import SwiftUI

/// The first meeting use window's model (add-meeting-capture D14). Consent is the only gate before audio: Continue
/// starts the meeting at once with the Me track. Allow on Meeting audio runs the self-probe, then again every 1 s
/// while the window is open and when Halo becomes active; the row reads "Allowed" only after the probe heard Halo's
/// own tone, and the Others track then joins. From Settings it opens on one page with Done and starts nothing.
@MainActor @Observable final class MeetingAudioStepModel {
    struct Dependencies {
        var settings: MeetingSettings
        var probe: any TapProbeRunner
        var calendar: CalendarLink
        var openPane: @MainActor (SystemSettingsPane) -> Void
        /// The meeting models' ledger rows.
        var models: @MainActor () -> [MeetingModelRow]
        var download: @MainActor (String) -> Void
        var clock: any Clock<Duration>
        /// The coordinator's first-use hooks; nil from Settings, where no meeting waits.
        var coordinator: MeetingCoordinator?
    }

    /// The probe reads zeros this long before the row offers Open System Settings.
    static let settingsAfterProbes = 10

    let mode: MeetingAudioStepState.Mode
    private(set) var phase: MeetingAudioStepState.Phase
    private(set) var audio: MeetingAudioRowState
    private(set) var calendar: MeetingCalendarRowState
    /// The window should close (Done).
    private(set) var finished = false

    @ObservationIgnored private let dependencies: Dependencies
    @ObservationIgnored private var probing: Task<Void, Never>?
    @ObservationIgnored private var continued = false
    @ObservationIgnored private var requestingCalendarAccess = false

    init(mode: MeetingAudioStepState.Mode, dependencies: Dependencies) {
        self.mode = mode
        self.dependencies = dependencies
        phase = mode == .firstUse ? .consent : .rows
        audio =
            switch dependencies.settings.lastProbe {
            case .granted: .granted
            case .notGranted: .notGranted
            case nil: .notRequested
            }
        calendar = dependencies.calendar.hasAccess ? .granted : .notRequested
    }

    var state: MeetingAudioStepState {
        MeetingAudioStepState(
            mode: mode, phase: phase, audio: audio, calendar: calendar, models: dependencies.models())
    }

    var actions: MeetingAudioStepActions {
        MeetingAudioStepActions(
            primary: { [weak self] in Task { await self?.primary() } },
            decline: { [weak self] in self?.decline() },
            perform: { [weak self] button in Task { await self?.perform(button) } },
            download: { [weak self] id in self?.dependencies.download(id) })
    }

    /// Continue: consent is stored and the meeting starts now. Done: the window closes.
    func primary() async {
        guard mode == .firstUse, phase == .consent else {
            dependencies.settings.firstUseDone = true
            finished = true
            return
        }
        phase = .rows
        continued = true
        await dependencies.coordinator?.consentContinued()
    }

    /// Don't Record: the window closes, and `closed()` cancels the waiting start, so nothing records.
    func decline() {
        finished = true
    }

    func perform(_ button: MeetingSetupButton) async {
        switch button {
        case .allowAudio:
            audio = .waiting(showsSettings: false)
            startProbing()
        case .skipAudio:
            stopProbing()
            audio = .skipped
            dependencies.coordinator?.othersSkipped()
        case .openAudioSettings:
            dependencies.openPane(.systemAudio)
        case .allowCalendar:
            await requestCalendarAccess()
        case .skipCalendar:
            calendar = .skipped
        case .openCalendarSettings:
            await requestCalendarAccess(openSettingsOnRefusal: true)
        }
    }

    private func requestCalendarAccess(openSettingsOnRefusal: Bool = false) async {
        guard !requestingCalendarAccess, calendar != .granted else { return }
        requestingCalendarAccess = true
        defer { requestingCalendarAccess = false }
        let granted: Bool
        if openSettingsOnRefusal, !dependencies.calendar.hasWriteOnlyAccess {
            granted = dependencies.calendar.hasAccess
        } else {
            granted = await dependencies.calendar.requestAccess()
        }
        calendar = granted ? .granted : .notGranted
        if granted {
            await dependencies.coordinator?.calendarGranted()
        } else if openSettingsOnRefusal {
            dependencies.openPane(.calendars)
        }
    }

    /// Halo became active again (back from System Settings): probe once now.
    func becameActive() async {
        guard probing != nil else { return }
        _ = await probeOnce()
    }

    /// The window closed: probing stops, and a first use closed before Continue records nothing.
    func closed() {
        stopProbing()
        if mode == .firstUse, !continued { dependencies.coordinator?.firstUseCancelled() }
    }

    // MARK: Probe

    private func startProbing() {
        guard probing == nil else { return }
        let clock = dependencies.clock
        probing = Task { [weak self] in
            var reads = 0
            while !Task.isCancelled {
                guard let self, await !self.probeOnce() else { return }
                do {
                    try await clock.sleep(for: .seconds(1))
                } catch {
                    return
                }
                reads += 1
                if reads >= Self.settingsAfterProbes, self.audio == .waiting(showsSettings: false) {
                    self.audio = .waiting(showsSettings: true)
                }
            }
        }
    }

    private func stopProbing() {
        probing?.cancel()
        probing = nil
    }

    /// One probe run. True when it heard the tone: the row reads "Allowed" and the Others track joins.
    private func probeOnce() async -> Bool {
        let reading = try? await dependencies.probe.run()
        guard probing != nil, reading?.verdict == .granted else { return false }
        probing = nil
        audio = .granted
        dependencies.settings.lastProbe = .granted
        dependencies.coordinator?.othersGranted()
        return true
    }
}

/// The first-use window (D14): titlebar only, 720 by 580, the onboarding plate language.
@MainActor final class MeetingAudioStepWindowController: NSObject, NSWindowDelegate {
    let model: MeetingAudioStepModel
    let window: NSWindow
    var onClose: (@MainActor () -> Void)?
    private var activation: (any NSObjectProtocol)?
    private var observing = false

    init(model: MeetingAudioStepModel) {
        self.model = model
        window = Self.makeWindow(MeetingAudioStepHost(model: model))
        super.init()
        window.delegate = self
        activation = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.model.becameActive() }
            }
        }
        observeFinished()
    }

    isolated deinit {
        if let activation { NotificationCenter.default.removeObserver(activation) }
    }

    /// A window over a fixed state, for snapshot entries.
    static func makeWindow(state: MeetingAudioStepState) -> NSWindow {
        makeWindow(MeetingAudioStepView(state: state, actions: MeetingAudioStepActions()))
    }

    private static func makeWindow<Content: View>(_ root: Content) -> NSWindow {
        let size = MeetingAudioStepView.windowSize
        let hosting = NSHostingController(rootView: root)
        hosting.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Set Up Meetings"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.contentViewController = hosting
        window.isReleasedWhenClosed = false
        window.setContentSize(size)
        window.center()
        return window
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        model.closed()
        onClose?()
    }

    /// Done closes the window.
    private func observeFinished() {
        withObservationTracking {
            _ = model.finished
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if self.model.finished {
                    self.window.close()
                } else {
                    self.observeFinished()
                }
            }
        }
    }
}

private struct MeetingAudioStepHost: View {
    let model: MeetingAudioStepModel

    var body: some View {
        MeetingAudioStepView(state: model.state, actions: model.actions)
    }
}
