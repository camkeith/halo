import AppKit
import HaloCore
import HaloModels
import HaloPlatform

/// The capture the onboarding model drives (design.md D10, D12 "Injection"). `MicrophoneCapture` is the real one;
/// tests pass a fake, so no test opens the microphone.
protocol MicrophoneCapturing: AnyObject {
    /// The smoothed input level in dBFS.
    var level: Double { get }
    /// Device changes and the loss of the input device.
    var events: AsyncStream<MicrophoneCaptureEvent> { get }
    func start() throws
    func stop()
    /// Starts collecting 16 kHz mono chunks from the running capture, in order.
    func beginRecording() -> AsyncStream<[Float]>
    /// Flushes the last chunk and ends the stream.
    func endRecording()
}

extension MicrophoneCapture: MicrophoneCapturing {}

/// The model store as onboarding sees it (design.md D8); `ResourceCoordinator` is the real one.
protocol ModelInstalling: AnyObject {
    var readiness: [ModelSpec.ID: ModelReadiness] { get }
    /// Starts installing `id` and returns the install's task, nil when there is nothing to install.
    @discardableResult func install(_ id: ModelSpec.ID) -> Task<Void, Never>?
}

extension ResourceCoordinator: ModelInstalling {}

/// Installs the onboarding models one at a time, in order, so each install's disk space check sees the one before
/// it (design.md D8). The app delegate owns it, so a sequence started during onboarding keeps running after Open
/// Halo, and a launch with download consent resumes it whether or not onboarding is complete.
@MainActor final class OnboardingInstalls {
    let installer: any ModelInstalling
    private var task: Task<Void, Never>?

    init(installer: any ModelInstalling) {
        self.installer = installer
    }

    /// Starts the sequence unless it runs; a ready model is skipped (its `install` returns nil).
    func start() {
        guard task == nil else { return }
        task = Task { [weak self, installer] in
            for spec in ModelRegistry.onboarding { await installer.install(spec.id)?.value }
            self?.task = nil
        }
    }
}

/// What onboarding does to the system: open panes, ask for permissions, request activation and relaunch
/// (design.md D5). Tests pass recording fakes, so no test requests a permission or opens System Settings.
struct OnboardingEffects {
    var openPane: @MainActor (SystemSettingsPane) -> Void
    /// Shows the system Microphone alert; returns whether access is granted.
    var requestMicrophone: @MainActor () async -> Bool
    /// The typing prompt (`AXIsProcessTrustedWithOptions` with the prompt option).
    var promptTyping: @MainActor () -> Void
    var requestPostEvent: @MainActor () -> Void
    var requestListen: @MainActor () -> Void
    /// Asks for Halo to come forward after a grant; a request only (cooperative activation, K17).
    var activate: @MainActor () -> Void
    var quitAndReopen: @MainActor () -> Void

    static let live = OnboardingEffects(
        openPane: { $0.open() },
        requestMicrophone: { await PermissionRequests.microphone() },
        promptTyping: { PermissionRequests.promptTyping() },
        requestPostEvent: { PermissionRequests.requestPostEvent() },
        requestListen: { PermissionRequests.requestListen() },
        activate: { if !NSApp.isActive { NSApp.activate() } },
        quitAndReopen: { Relaunch.quitAndReopen() }
    )
}

/// The Settings guide as onboarding drives it (design.md D7).
struct GuidePresenter {
    /// Shows the written path for a pane, or the given lines in its place.
    var show: @MainActor (SystemSettingsPane, PermissionRegime, [String]?) -> Void
    var markAllowed: @MainActor () -> Void
    var close: @MainActor () -> Void

    /// Holds the panel strongly: the presenter is the panel's only owner for onboarding's lifetime, and the panel
    /// holds nothing that leads back to the model, so no cycle forms.
    static func live(_ panel: SettingsGuidePanel) -> GuidePresenter {
        GuidePresenter(
            show: { pane, regime, lines in panel.show(pane: pane, regime: regime, lines: lines) },
            markAllowed: { panel.markAllowed() },
            close: { panel.close() })
    }
}
