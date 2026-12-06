import AppKit
import HaloCore
import HaloModels
import HaloPlatform
import HaloUI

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

    /// Starts the sequence unless it runs. `ids` is the checked selection, in registry order. A ready model is
    /// skipped (its `install` returns nil). An empty selection does not start.
    func start(_ ids: [String]) {
        guard task == nil, !ids.isEmpty else { return }
        task = Task { [weak self, installer] in
            for id in ids { await installer.install(id)?.value }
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
    /// Whether Halo is the active app (the Any app step's panel and inactive time, add-dictation D12).
    var isActive: @MainActor () -> Bool
    /// Opens the bundled Terms or Privacy Policy inside Halo. `id` is `terms` or `privacy`.
    var openLegal: @MainActor (String) -> Void

    static func live(openLegal: @escaping @MainActor (String) -> Void) -> OnboardingEffects {
        OnboardingEffects(
            openPane: { $0.open() },
            requestMicrophone: { await PermissionRequests.microphone() },
            promptTyping: { PermissionRequests.promptTyping() },
            requestPostEvent: { PermissionRequests.requestPostEvent() },
            requestListen: { PermissionRequests.requestListen() },
            activate: { if !NSApp.isActive { NSApp.activate() } },
            quitAndReopen: { Relaunch.quitAndReopen() },
            isActive: { NSApp.isActive },
            openLegal: openLegal)
    }
}

/// The Settings guide as onboarding drives it (design.md D7).
struct GuidePresenter {
    /// Shows the written path for a pane, or the given lines in its place.
    var show: @MainActor (SystemSettingsPane, PermissionRegime, [String]?) -> Void
    var markAllowed: @MainActor () -> Void
    var close: @MainActor () -> Void
    /// The panel's Any app mode (add-dictation D12): the phase line and Back to Halo, which runs the closure.
    var showAnywhere: @MainActor (AnywherePanelContent, @escaping @MainActor () -> Void) -> Void

    /// Holds the panel strongly: the presenter is the panel's only owner for onboarding's lifetime, and the panel
    /// holds nothing that leads back to the model, so no cycle forms.
    static func live(_ panel: SettingsGuidePanel) -> GuidePresenter {
        GuidePresenter(
            show: { pane, regime, lines in panel.show(pane: pane, regime: regime, lines: lines) },
            markAllowed: { panel.markAllowed() },
            close: { panel.close() },
            showAnywhere: { content, backToHalo in panel.showAnywhere(content, backToHalo: backToHalo) })
    }
}

/// The global dictation as onboarding uses it (add-dictation design.md D12): the stored settings (Try it's language,
/// the microphone), the Any app step's source, Try it's suspension, the 27.3 listener start and the input devices.
struct OnboardingDictation {
    var settings: DictationSettings
    var source: AnywhereSource
    /// Try it suspends global dictation while it shows.
    var setSuspended: @MainActor (Bool) -> Void
    /// Creates the key listener, so Halo can appear under Input Monitoring on 27.3 (D12).
    var startListener: @MainActor () -> Void
    var environment: @MainActor () -> InputEnvironment

    @MainActor static func live(_ wiring: DictationWiring) -> OnboardingDictation {
        let controller = wiring.controller
        return OnboardingDictation(
            settings: wiring.settings, source: .live(controller), setSuspended: { controller.suspended = $0 },
            startListener: { controller.startListening() }, environment: { InputEnvironment.current() })
    }
}

/// The Any app step's practice note (add-dictation design.md D12): an empty rich text file in a temporary folder,
/// opened in TextEdit, which goes straight to a document window with the caret in the body. It is deleted when the
/// step is left or the onboarding window closes.
@MainActor final class PracticeNote {
    static let fileName = "Practice Note.rtf"

    let url: URL
    private let open: @MainActor (URL) -> Void

    init(
        directory: URL = FileManager.default.temporaryDirectory,
        open: @escaping @MainActor (URL) -> Void = PracticeNote.openInTextEdit
    ) {
        url = directory.appending(path: Self.fileName)
        self.open = open
    }

    /// Writes the empty document and opens it.
    func create() {
        do {
            try Data("{\\rtf1}".utf8).write(to: url, options: .atomic)
        } catch {
            HaloLog.app.error("onboarding practice note write failed")
            return
        }
        open(url)
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }

    static func openInTextEdit(_ url: URL) {
        let workspace = NSWorkspace.shared
        guard let textEdit = workspace.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") else {
            workspace.open(url)
            return
        }
        workspace.open([url], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration())
    }
}
