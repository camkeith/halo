import AppKit
import HaloCore
import HaloPlatform
import HaloUI
import Observation
import SwiftUI

/// Voice commands in notes (add-voice-commands): takes what the dictation controller heard, reads the note, shows the
/// preview and writes the result only when the person accepts it. The command, its source and its result live here
/// until the panel closes, and nowhere else.
@MainActor @Observable final class CommandController {
    struct Dependencies {
        /// What has the keyboard in Halo now; `.elsewhere` in another app.
        var capture: @MainActor () -> NoteCommandTarget.Capture
        var postNotice: @MainActor (_ title: String, _ detail: String?) -> Void
        var openModels: @MainActor () -> Void
        var copy: @MainActor (String) -> Bool = CommandController.writeToPasteboard
        var visibleFrame: @MainActor (CGRect) -> CGRect? = CommandController.visibleFrame(for:)
        var present: @MainActor (CommandPanel) -> Void = { $0.makeKeyAndOrderFront(nil) }
        var isPanelKey: @MainActor (CommandPanel) -> Bool = { $0.isKeyWindow }
        var announce: @MainActor (String) -> Void = CommandController.announce(_:)
    }

    static let elsewhereNotice = "Voice commands work in notes for now. Click into a note and try again."
    static let readingNotice = "Switch to editing to use a command here."
    static let readOnlyNotice = "Halo can't change this note now."

    /// The panel before its content was measured: the height it has while the model loads.
    private static let firstHeight: CGFloat = 136

    private(set) var isPresented = false
    /// The words in the panel: what Halo heard, or what the person made of them.
    var instruction = ""
    private(set) var isEditing = false
    private(set) var isApplying = false
    private(set) var refusal: CommandPanelState.Refusal?
    private(set) var copied = false

    let runner: CommandRunner
    @ObservationIgnored let panel = CommandPanel()
    @ObservationIgnored private let dependencies: Dependencies
    @ObservationIgnored private(set) var target: NoteCommandTarget?
    /// The command being spoken and what it was begun on.
    @ObservationIgnored private var spoken: (id: UUID, capture: NoteCommandTarget.Capture)?
    /// Changes when the panel closes or runs again, so an accept that waited for the note finds out.
    @ObservationIgnored private var presentation = 0
    @ObservationIgnored private var height = firstHeight
    @ObservationIgnored private var placed: CGRect?
    @ObservationIgnored private var announced: CommandPanelState?
    @ObservationIgnored private var accepting: Task<Void, Never>?
    @ObservationIgnored private var observers: [(NotificationCenter, any NSObjectProtocol)] = []

    init(runner: CommandRunner, dependencies: Dependencies) {
        self.runner = runner
        self.dependencies = dependencies
        panel.onReturn = { [weak self] in self?.pressReturn() }
        panel.onRunAgain = { [weak self] in self?.runAgain() }
        panel.onEscape = { [weak self] in self?.close() }
        panel.onStop = { [weak self] in self?.stop() }
        panel.onCopy = { [weak self] in self?.copyResult() }
    }

    isolated deinit {
        for (center, observer) in observers { center.removeObserver(observer) }
    }

    // MARK: From the dictation controller

    /// The hold became a command: what it works on is what has the keyboard now. An open panel with the keyboard keeps
    /// its own note, because no note has the focus then.
    func began(_ id: UUID) {
        if isPresented, dependencies.isPanelKey(panel), let target {
            spoken = (id, .note(target))
        } else {
            spoken = (id, dependencies.capture())
        }
    }

    func heard(_ utterance: CommandUtterance) {
        guard let spoken, spoken.id == utterance.sessionID else { return }
        self.spoken = nil
        switch spoken.capture {
        case .note(let target): open(target, instruction: utterance.words)
        case .reading: dependencies.postNotice(Self.readingNotice, nil)
        case .readOnly: dependencies.postNotice(Self.readOnlyNotice, nil)
        case .elsewhere: dependencies.postNotice(Self.elsewhereNotice, nil)
        }
    }

    /// It ended without words. The dictation's own notice says why; an open panel stays as it is.
    func ended(_ id: UUID) {
        if spoken?.id == id { spoken = nil }
    }

    // MARK: The panel

    private func open(_ target: NoteCommandTarget, instruction: String) {
        let isOpen = isPresented && target === self.target
        self.target = target
        self.instruction = instruction
        run()
        if !isOpen {
            placed = nil
            height = Self.firstHeight
            isPresented = true
            // Made anew each time, so no view keeps an earlier note's text.
            let hosting = NSHostingView(rootView: CommandPanelContent(controller: self))
            hosting.sizingOptions = []
            panel.contentView = hosting
            applyFrame()
        }
        dependencies.present(panel)
        // The result has the focus, not the command's words.
        panel.makeFirstResponder(nil)
        if !isOpen { NSAccessibility.post(element: panel, notification: .focusedWindowChanged) }
    }

    private func run() {
        guard let target else { return }
        presentation += 1
        accepting?.cancel()
        isApplying = false
        refusal = nil
        copied = false
        isEditing = false
        announced = nil
        runner.run(
            CommandJob(kind: target.kind, source: target.source, instruction: instruction, outside: target.outside))
        announceChanges(presentation)
    }

    /// Return in the field, or Retry: the same source with the words as they are now.
    func runAgain() {
        guard isPresented else { return }
        run()
        panel.makeFirstResponder(nil)
    }

    func edit() { isEditing = true }

    func stop() { if isPresented { runner.stop() } }

    /// Return accepts, or copies a result that its changed text can no longer take.
    func pressReturn() { state.returnCopies ? copyResult() : accept() }

    func accept() {
        guard isPresented, state.canAccept, let target, let text = runner.acceptableText else { return }
        let presentation = presentation
        isApplying = true
        refusal = nil
        accepting = Task {
            let outcome = await target.apply(text) { self.presentation == presentation }
            guard self.presentation == presentation else { return }
            isApplying = false
            switch outcome {
            case .applied: close()
            case .textChanged: refusal = .textChanged
            case .unavailable: refusal = .noteUnavailable
            case .dropped: break
            }
        }
    }

    /// Waits for an accept going on now (tests).
    func settle() async { await accepting?.value }

    func copyResult() {
        guard isPresented, state.buttons.contains(.copy), let text = shownText, dependencies.copy(text) else { return }
        copied = true
        dependencies.announce("Copied")
    }

    private var shownText: String? {
        switch runner.state {
        case .review(let result), .stopped(let result?), .withheld(let result): result.text
        default: nil
        }
    }

    /// Esc, Discard, an accepted result, or the note going away: everything the panel held is dropped.
    func close() {
        guard isPresented else { return }
        presentation += 1
        isPresented = false
        runner.cancel()
        let target = target
        self.target = nil
        instruction = ""
        isEditing = false
        isApplying = false
        refusal = nil
        copied = false
        announced = nil
        placed = nil
        let hadKeyboard = dependencies.isPanelKey(panel)
        panel.orderOut(nil)
        if hadKeyboard { target?.focus() }
        // After the click or key that closed it was handled.
        Task { if !isPresented { panel.contentView = nil } }
    }

    func noteClosed(_ noteID: String) {
        if target?.noteID == noteID { close() }
        if case .note(let target)? = spoken?.capture, target.noteID == noteID { spoken = nil }
    }

    /// Lock, sleep, another user and quit: nothing stays on the screen or in memory.
    func drop() {
        spoken = nil
        close()
    }

    func observe(
        workspace: NotificationCenter, application: NotificationCenter = .default, distributed: NotificationCenter?
    ) {
        func add(_ center: NotificationCenter, _ name: Notification.Name, _ act: @escaping @MainActor () -> Void) {
            observers.append(
                (
                    center,
                    center.addObserver(forName: name, object: nil, queue: .main) { _ in
                        MainActor.assumeIsolated { act() }
                    }
                ))
        }
        add(workspace, NSWorkspace.willSleepNotification) { [weak self] in self?.drop() }
        add(workspace, NSWorkspace.sessionDidResignActiveNotification) { [weak self] in self?.drop() }
        add(application, NSApplication.willTerminateNotification) { [weak self] in self?.drop() }
        // An undocumented name, so the store edition does without it (add-personalization D10).
        if let distributed {
            add(distributed, Notification.Name("com.apple.screenIsLocked")) { [weak self] in self?.drop() }
        }
        observers.append(
            (
                application,
                application.addObserver(
                    forName: NSWindow.willCloseNotification, object: nil, queue: .main
                ) { [weak self] notification in
                    let closed = (notification.object as? NSWindow).map(ObjectIdentifier.init)
                    MainActor.assumeIsolated {
                        guard let self, let window = self.target?.window, closed == ObjectIdentifier(window)
                        else { return }
                        self.drop()
                    }
                }
            ))
    }

    func perform(_ button: CommandPanelState.Button) {
        switch button {
        case .accept: accept()
        case .copy: copyResult()
        case .retry: runAgain()
        case .openSettings:
            close()
            dependencies.openModels()
        case .discard: close()
        case .stop: stop()
        }
    }

    // MARK: What the panel shows

    var state: CommandPanelState {
        let content: CommandPanelState.Content
        var warnings: [CommandGuard.Warning] = []
        switch runner.state {
        case .idle: content = .working(.reading, .blocks([]))
        case .running(let phase, let blocks): content = .working(Self.phase(phase), .blocks(blocks))
        case .review(let result):
            content = .result(Self.body(result))
            warnings = result.warnings
        case .withheld(let result): content = .withheld(Self.body(result))
        case .unchanged: content = .message(.unchanged)
        case .stopped(let result):
            content = .stopped(result.map(Self.body))
            warnings = result?.warnings ?? []
        case .failed(let failure): content = .message(Self.message(failure))
        }
        return CommandPanelState(
            instruction: instruction, kind: runner.job?.kind ?? .write, content: content, warnings: warnings,
            refusal: refusal, startedAt: runner.startedAt, isBusy: isApplying || runner.isChecking, copied: copied,
            isEditing: isEditing)
    }

    private static func phase(_ phase: ModelRequest.Phase) -> CommandPanelState.Phase {
        switch phase {
        case .waitingForModel: .waitingForModel
        case .waitingForMemory, .service(.waitingForMemory): .waitingForMemory
        case .service(.loading): .loading
        case .service(.pausedForDictation): .paused
        case .waitingForRecording, .service(.waitingForTurn): .waitingForTurn
        case .sending, .service(.prefill): .reading
        case .service(.writing): .writing
        }
    }

    private static func body(_ result: CommandRunner.Result) -> CommandPanelState.Body {
        switch result.difference {
        case .inline(let runs): .difference(runs)
        case .sideBySide(let original, let proposed): .sideBySide(original: original, proposed: proposed)
        case nil: .blocks(result.blocks)
        }
    }

    private static func message(_ failure: CommandRunner.Failure) -> CommandPanelState.Message {
        switch failure {
        case .noModel: .noModel
        case .modelCheckFailed: .modelCheckFailed
        case .stillChecking: .stillChecking
        case .noMemory: .noMemory
        case .tooMuchText: .tooMuchText
        case .commandTooLong: .commandTooLong
        case .unusable: .unusable
        case .modelStopped: .modelStopped
        case .writeNeedsLargerModel: .writeNeedsLargerModel
        }
    }

    private func announceChanges(_ presentation: Int) {
        guard self.presentation == presentation, isPresented || announced == nil else { return }
        let now = withObservationTracking {
            state
        } onChange: { [weak self] in
            Task { @MainActor in self?.announceChanges(presentation) }
        }
        if let text = now.announcement(after: announced) { dependencies.announce(text) }
        announced = now
    }

    // MARK: Size and place

    fileprivate func resize(_ height: CGFloat) {
        guard height != self.height else { return }
        self.height = height
        if isPresented { applyFrame() }
    }

    private func applyFrame() {
        guard let target else { return }
        let frame: CGRect
        if let placed, panel.frame.origin != placed.origin {
            guard let screen = dependencies.visibleFrame(panel.frame) else { return }
            frame = CommandPanelFrame.resized(panel.frame, height: height, visibleFrame: screen)
            panel.setFrame(frame, display: true)
            return
        }
        guard let screen = dependencies.visibleFrame(target.anchor) else { return }
        frame = CommandPanelFrame.frame(anchor: target.anchor, height: height, visibleFrame: screen)
        panel.setFrame(frame, display: true)
        placed = panel.frame
    }

    static func visibleFrame(for rect: CGRect) -> CGRect? {
        func shared(_ screen: NSScreen) -> CGFloat {
            let part = screen.frame.intersection(rect)
            return part.isNull ? -1 : max(part.width, 1) * max(part.height, 1)
        }
        let best = NSScreen.screens.max { shared($0) < shared($1) }
        return (best.flatMap { shared($0) < 0 ? nil : $0 } ?? NSScreen.main)?.visibleFrame
    }

    private static func writeToPasteboard(_ text: String) -> Bool {
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(text, forType: .string)
    }

    private static func announce(_ text: String) {
        NSAccessibility.post(
            element: NSApplication.shared, notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
}

private struct CommandPanelContent: View {
    let controller: CommandController

    var body: some View {
        if controller.isPresented {
            CommandPanelView(
                state: controller.state,
                instruction: Binding {
                    controller.instruction
                } set: {
                    controller.instruction = $0
                },
                actions: .init(
                    perform: { [weak controller] in controller?.perform($0) },
                    edit: { [weak controller] in controller?.edit() },
                    resize: { [weak controller] in controller?.resize($0) }))
        }
    }
}
