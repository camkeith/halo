import AppKit
import HaloCore
import HaloModels
import HaloPlatform
import HaloUI
import SwiftUI

/// The model store as onboarding sees it (design.md D8); `ResourceCoordinator` is the real one.
protocol ModelInstalling: AnyObject {
    var readiness: [ModelSpec.ID: ModelReadiness] { get }
    /// Starts installing `id` and returns the install's task, nil when there is nothing to install.
    @discardableResult func install(_ id: ModelSpec.ID) -> Task<Void, Never>?
    /// Deletes the install and any staging for `id`, then sets `.missing`.
    func remove(_ id: ModelSpec.ID) async
}

extension ResourceCoordinator: ModelInstalling {}

/// Installs the onboarding models one at a time, in order, so each install's disk space check sees the one before
/// it (design.md D8). The app delegate owns it, so a sequence started during onboarding keeps running after Open
/// Halo, and a launch with download consent resumes it whether or not onboarding is complete. A model the user
/// removed stays out of that resume until Download Models asks for it again.
@MainActor final class OnboardingInstalls {
    let installer: any ModelInstalling
    private var task: Task<Void, Never>?
    /// Bumped each time the sequence task is replaced, so an older pass cannot clear the newer task.
    private var pass = 0
    /// Models a confirmed removal took out of the sequence. Stored on `progress` when one was given.
    private var skipped: Set<ModelSpec.ID>
    private let progress: OnboardingProgress?

    init(installer: any ModelInstalling, progress: OnboardingProgress? = nil) {
        self.installer = installer
        self.progress = progress
        skipped = progress?.removedModels ?? []
    }

    /// Starts the sequence unless one is already running. `ids` is the checked selection, in registry order.
    /// A model in `skipped` stays out. A ready model is left alone (`install` returns nil). An empty selection
    /// does not start.
    func start(_ ids: [String] = ModelRegistry.onboarding.map(\.id)) {
        guard task == nil, !ids.isEmpty else { return }
        run(ids)
    }

    /// The user asked for these models again. Clears the removed mark for `ids` only. When a sequence is already
    /// running, those models install after it, so the disk-space checks stay one at a time.
    func download(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        let asked = Set(ids)
        let returning = skipped.intersection(asked)
        skipped.subtract(asked)
        storeRemoved()
        guard let running = task else {
            run(ids)
            return
        }
        guard !returning.isEmpty else { return }
        pass += 1
        let token = pass
        task = Task { [weak self, installer] in
            await running.value
            guard let self else { return }
            for id in ids where returning.contains(id) {
                if self.skipped.contains(id) { continue }
                await installer.install(id)?.value
            }
            if self.pass == token { self.task = nil }
        }
    }

    /// Leaves `id` out of the running sequence and out of the next launch. The coordinator still deletes the files.
    func skip(_ id: ModelSpec.ID) {
        skipped.insert(id)
        storeRemoved()
    }

    /// Puts `id` back into the sequence after Try Again.
    func unskip(_ id: ModelSpec.ID) {
        skipped.remove(id)
        storeRemoved()
    }

    private func storeRemoved() {
        progress?.removedModels = skipped
    }

    private func run(_ ids: [ModelSpec.ID]) {
        pass += 1
        let token = pass
        task = Task { [weak self, installer] in
            for id in ids {
                if self?.skipped.contains(id) == true { continue }
                await installer.install(id)?.value
            }
            if self?.pass == token { self?.task = nil }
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
/// the microphone), the Any app step's source, Try it's suspension, the 27.3 listener start, the input devices, and
/// what Try it cleans with (add-dictation-cleanup D15: the user's cleanup settings, the model host, Low Power Mode).
struct OnboardingDictation {
    var settings: DictationSettings
    var cleanupSettings: CleanupSettings
    var cleaner: DictationCleaner
    var lowPower: @MainActor () -> Bool
    var source: AnywhereSource
    /// Try it suspends global dictation while it shows.
    var setSuspended: @MainActor (Bool) -> Void
    /// Creates the key listener, so Halo can appear under Input Monitoring on 27.3 (D12).
    var startListener: @MainActor () -> Void
    var environment: @MainActor () -> InputEnvironment
    /// The Shortcuts step (add-onboarding-shortcuts D4, D7, D8, D20): turns Toggle, Paste Last and Copy Last off
    /// (`true`) or back on while the step shows, reads the conflicts of the stored chords (call it while they are
    /// off), the recorded shortcuts, VoiceOver and Reduce Motion, whether a keyboard with Fn is attached (nil for
    /// unknown), and makes a row's recorder.
    var suspendShortcuts: @MainActor (Bool) -> Void = { _ in }
    var shortcutConflicts: @MainActor () -> [ShortcutAction: ShortcutConflict] = { [:] }
    var lookup: @MainActor () -> ShortcutLookup = { ShortcutLookup(menuKey: { _ in nil }, chord: { _ in nil }) }
    var voiceOver: @MainActor () -> Bool = { false }
    var reduceMotion: @MainActor () -> Bool = { false }
    var hasFnKeyboard: @MainActor () -> Bool? = { nil }
    var recorder: @MainActor (ShortcutAction, @escaping @MainActor () -> Void) -> AnyView = { _, _ in
        AnyView(EmptyView())
    }

    @MainActor static func live(_ wiring: DictationWiring) -> OnboardingDictation {
        let controller = wiring.controller
        let shortcuts = DictationShortcuts.live
        return OnboardingDictation(
            settings: wiring.settings, cleanupSettings: wiring.cleanupSettings, cleaner: wiring.cleaner,
            lowPower: { ProcessInfo.processInfo.isLowPowerModeEnabled }, source: .live(controller),
            setSuspended: { controller.suspended = $0 },
            startListener: { controller.startListening() }, environment: { InputEnvironment.current() },
            suspendShortcuts: { shortcuts.suspend($0) },
            shortcutConflicts: { shortcuts.conflicts(sessionHeld: controller.sessionHotkeys) },
            lookup: { shortcuts.lookup },
            voiceOver: { NSWorkspace.shared.isVoiceOverEnabled },
            reduceMotion: { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion },
            hasFnKeyboard: { KeyboardInventory.hasFnKeyboard(KeyboardInventory.attached()) },
            recorder: { action, onChange in AnyView(InAppShortcuts.recorder(action, onChange: onChange)) })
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
