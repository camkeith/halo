import AppKit
import HaloCore
import HaloModels
import HaloPlatform
import HaloUI
import Observation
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
/// Halo. Saved consent resumes it at launch unless Offline paused it. A removed model stays out until an
/// admitted Download Models action asks for it again.
@MainActor @Observable final class OnboardingInstalls {
    let installer: any ModelInstalling
    private let egress: ModelEgressPolicy
    @ObservationIgnored private var offlineObservation: ModelEgressPolicy.OfflineObservation?
    private var startupPermit: ModelEgressPolicy.Permit?
    private(set) var isPaused = false
    private(set) var isOffline: Bool
    private var task:
        (
            work: Task<Void, Never>, permit: ModelEgressPolicy.Permit, requested: Set<ModelSpec.ID>
        )?
    /// Bumped each time the sequence task is replaced, so an older pass cannot clear the newer task.
    private var pass = 0
    /// Models a confirmed removal took out of the sequence. Stored on `progress` when one was given.
    private var skipped: Set<ModelSpec.ID>
    private let progress: OnboardingProgress?

    init(installer: any ModelInstalling, egress: ModelEgressPolicy, progress: OnboardingProgress? = nil) {
        self.installer = installer
        self.egress = egress
        self.progress = progress
        startupPermit = egress.permit()
        skipped = progress?.removedModels ?? []
        isPaused = progress?.downloadInterrupted ?? false
        isOffline = egress.isOffline
        if isOffline, progress?.downloadConsent == true { pause() }
        offlineObservation = egress.observeOffline { [weak self] offline in
            guard let self else { return }
            isOffline = offline
            guard offline else { return }
            let startupPending = startupPermit != nil && progress?.downloadConsent == true
            guard task != nil || startupPending else { return }
            // Persist before the transfer drains: Halo may quit while the task still awaits the installer.
            pause()
        }
    }

    /// Starts the sequence unless one is already running. `ids` is the checked selection, in registry order.
    /// A model in `skipped` stays out. A ready model is left alone (`install` returns nil). An empty selection
    /// does not start. A model whose files failed their SHA-256 is left out: only the user's Repair, Try Again or
    /// Re-download downloads it again (add-model-self-test D17).
    func start(_ ids: [String] = ModelRegistry.onboarding.map(\.id)) {
        guard let startupPermit else { return }
        self.startupPermit = nil
        let requested = progress?.consentedModelIDs
        let ids = ids.filter { requested?.contains($0) != false && !DamagedModels.isDamaged(installer.readiness[$0]) }
        guard task == nil, !ids.isEmpty, !isPaused else { return }
        guard (try? egress.check(startupPermit)) != nil else { return pause() }
        run(ids, permit: startupPermit)
    }

    /// The user asked for these models again. Clears the removed mark for `ids` only. When a sequence is already
    /// running, newly restored models install after it. If Offline revoked that sequence, queue the whole new
    /// selection instead. In both cases the disk-space checks stay one at a time.
    @discardableResult func download(_ ids: [String], resumesChecklist: Bool = true) -> Bool {
        let permit = egress.permit()
        guard !ids.isEmpty, (try? egress.check(permit)) != nil else { return false }
        startupPermit = nil
        if resumesChecklist {
            progress?.consentedModelIDs = ids
            progress?.downloadConsent = true
            progress?.downloadInterrupted = false
            isPaused = false
        }
        let asked = Set(ids)
        let returning = skipped.intersection(asked)
        skipped.subtract(asked)
        storeRemoved()
        guard let running = task else {
            run(ids, permit: permit)
            return true
        }
        let earlier = (try? egress.check(running.permit)) != nil ? running.requested : []
        let pending = ids.filter { !earlier.contains($0) || returning.contains($0) }
        if !pending.isEmpty {
            run(pending, permit: permit, after: running.work, earlier: earlier)
        }
        return true
    }

    /// A checked model can be queued before the initial disk scan finishes, but only until start consumes the permit.
    func willResume(_ id: ModelSpec.ID) -> Bool {
        startupPermit != nil && !isPaused && !skipped.contains(id) && progress?.downloadConsent == true
            && progress?.consentedModelIDs?.contains(id) != false
    }

    /// An exercise can request speech while an earlier checklist install is still using the disk.
    func hasPendingRequest(_ id: ModelSpec.ID) -> Bool {
        guard let task, task.requested.contains(id), !skipped.contains(id) else { return false }
        return (try? egress.check(task.permit)) != nil
    }

    /// Leaves `id` out of the running sequence and out of the next launch. The coordinator still deletes the files.
    func skip(_ id: ModelSpec.ID) {
        skipped.insert(id)
        storeRemoved()
    }

    /// Clears the removed mark for `id` only, when Settings downloads it again outside this sequence.
    func unskip(_ id: ModelSpec.ID) {
        guard skipped.remove(id) != nil else { return }
        storeRemoved()
    }

    /// Settings' Remove and Delete Downloaded Models: each model stays out of the next launch's resume until a
    /// Download asks for it again, then the installer deletes its files one at a time.
    func remove(_ ids: [ModelSpec.ID]) {
        for id in ids { skip(id) }
        let installer = installer
        Task { for id in ids { await installer.remove(id) } }
    }

    /// Retries only the failed model, without resuming an interrupted checklist or changing its consent.
    /// A refused retry must leave the model skipped, including on the next launch.
    func retry(_ id: ModelSpec.ID) -> Bool {
        let permit = egress.permit()
        guard (try? egress.check(permit)) != nil else { return false }
        skipped.remove(id)
        storeRemoved()
        installer.install(id)
        return true
    }

    private func storeRemoved() {
        progress?.removedModels = skipped
    }

    private func pause() {
        progress?.downloadInterrupted = true
        isPaused = true
    }

    private func run(
        _ ids: [ModelSpec.ID], permit: ModelEgressPolicy.Permit,
        after previous: Task<Void, Never>? = nil, earlier: Set<ModelSpec.ID> = []
    ) {
        pass += 1
        let token = pass
        let work = Task { [weak self] in
            await previous?.value
            await self?.installInOrder(ids, permit: permit, token: token)
        }
        task = (work, permit, earlier.union(ids))
    }

    private func installInOrder(_ ids: [ModelSpec.ID], permit: ModelEgressPolicy.Permit, token: Int) async {
        defer { if pass == token { task = nil } }
        for id in ids where !skipped.contains(id) {
            // A later model is part of the original action, not a new request after Offline reopens.
            guard (try? egress.check(permit)) != nil else { return }
            await installer.install(id)?.value
        }
    }
}

/// What onboarding does to the system: open panes, ask for permissions, request activation and relaunch
/// (design.md D5). Tests pass recording fakes, so no test requests a permission or opens System Settings.
struct OnboardingEffects {
    var openPane: @MainActor (SystemSettingsPane) -> Void
    /// Shows the system Microphone alert; returns whether access is granted.
    var requestMicrophone: @MainActor () async -> Bool
    /// Requests access to the chosen app on 27.3 or the legacy grant on earlier systems.
    var promptTyping: @MainActor () -> PermissionRequests.TypingRequest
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
            requestListen: { PermissionRequests.requestListen() },
            activate: { if !NSApp.isActive { NSApp.activate() } },
            quitAndReopen: { Relaunch.quitAndReopen() },
            isActive: { NSApp.isActive },
            openLegal: openLegal)
    }
}

/// The Settings guide as onboarding drives it (design.md D7).
struct GuidePresenter {
    /// Shows the written path for a pane.
    var show: @MainActor (SystemSettingsPane, PermissionRegime) -> Void
    var markAllowed: @MainActor () -> Void
    var close: @MainActor () -> Void
    /// The panel's Any app mode (add-dictation D12): the phase line and Back to Halo, which runs the closure.
    var showAnywhere: @MainActor (AnywherePanelContent, @escaping @MainActor () -> Void) -> Void

    /// Holds the panel strongly: the presenter is the panel's only owner for onboarding's lifetime, and the panel
    /// holds nothing that leads back to the model, so no cycle forms.
    static func live(_ panel: SettingsGuidePanel) -> GuidePresenter {
        GuidePresenter(
            show: { pane, regime in panel.show(pane: pane, regime: regime) },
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
            startListener: { [weak wiring] in wiring?.startListenerIfAccepted() },
            environment: { InputEnvironment.current() },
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
