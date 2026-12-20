import AppKit
import HaloCore
import HaloPlatform
import HaloUI
import Synchronization

/// The text selected in another app that a voice command works on (add-voice-commands D10). It holds what the command
/// read there and lives only as long as the panel. Accept writes through the dictation's own `TextInserter`, only
/// after the same app and field are in front and the selection still reads the same.
@MainActor final class AppCommandTarget {
    /// How commands reach other apps. The defaults reach none, so a build without this wiring (the store edition, the
    /// tests of notes) keeps the note-only path.
    struct Access {
        /// Halo's own process: its fields keep the note path (lead decision 3).
        var ownPID = ProcessInfo.processInfo.processIdentifier
        /// The app in front now; nil when there is none.
        var frontmost: @MainActor () -> FrontmostApp? = { nil }
        /// The one read when a command begins (`CommandSelection.read`).
        var read: @MainActor (FrontmostApp) async -> CommandSelection.Result = { _ in .refused(.unreadable) }
        /// The read just before replacing (`CommandSelection.recheck`).
        var recheck: @MainActor (CommandSelection.Proof, FrontmostApp?) async -> InsertionTarget? = { _, _ in nil }
        /// The read for Undo (`CommandSelection.reselect`): Halo's text, where it starts, what was read.
        var reselect: @MainActor (String, Int, CommandSelection.Proof, FrontmostApp?) async -> InsertionTarget? = {
            _, _, _, _ in
            nil
        }
        /// `TextInserter.insert`, shared with dictation.
        var insert: @MainActor (String, InsertionTarget) async -> DictationOutcome = { _, _ in .cancelled }
        /// A dictation is being written now: the inserter and the clipboard are its.
        var dictationBusy: @MainActor () -> Bool = { false }
        /// The selection's AX bounds, or nil, as an anchor in AppKit coordinates.
        var anchor: @MainActor (CGRect?) -> CGRect = { AppCommandTarget.anchor(bounds: $0) }
        var sleep: @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    }

    nonisolated enum Outcome: Equatable, Sendable {
        /// The field took the result. `undoAt` is where Halo's text starts when Undo can find it again; nil when the
        /// insertion could not be verified or the field has no range, so only Copy Original can help.
        case replaced(undoAt: Int?)
        /// The app, the field or the selection is not what the command read: nothing changed there.
        case selectionChanged
        /// The paste could not be confirmed and the field reads as before: the result is on the clipboard.
        case copiedInstead
        /// The clipboard refused the result, or the field refused it: nothing changed.
        case notPasted
        /// A dictation was still being written after `dictationWait`.
        case dictating
        /// The panel went away meanwhile.
        case dropped
    }

    /// How long Accept lets the other app come back to the front after the panel goes.
    static let frontWait: Duration = .milliseconds(300)
    /// How long Accept and Undo wait for a dictation to be written.
    static let dictationWait: Duration = .seconds(3)
    static let step: Duration = .milliseconds(20)

    let proof: CommandSelection.Proof
    let anchor: CGRect
    /// A change: slice 2 only replaces a selection.
    var kind: CommandJob.Kind { .change }
    var source: String { proof.text }
    /// For the toasts; never logged.
    var appName: String { Self.name(of: proof.target.app) }

    init(proof: CommandSelection.Proof, anchor: CGRect) {
        self.proof = proof
        self.anchor = anchor
    }

    /// Nonisolated, because `CommandOriginal` names its app off the main actor too.
    nonisolated static func name(of app: FrontmostApp) -> String { app.name ?? "the other app" }

    /// Waits for a dictation, orders the panel out (`hide`), waits for the app to be in front, checks the field and
    /// the selection again, and inserts `text` over the selection.
    func apply(
        _ text: String, access: Access, hide: @MainActor () -> Void, isWanted: @MainActor () -> Bool
    ) async -> Outcome {
        guard await Self.waitForDictation(access, isWanted: isWanted) else {
            return isWanted() ? .dictating : .dropped
        }
        hide()
        let pid = proof.target.app.pid
        var waited = Duration.zero
        while access.frontmost()?.pid != pid, waited < Self.frontWait {
            await access.sleep(Self.step)
            waited += Self.step
            guard isWanted() else { return .dropped }
        }
        guard isWanted() else { return .dropped }
        guard let fresh = await access.recheck(proof, access.frontmost()) else {
            return isWanted() ? .selectionChanged : .dropped
        }
        guard isWanted() else { return .dropped }
        switch await access.insert(text, fresh) {
        case .inserted(.verified): return .replaced(undoAt: proof.range?.lowerBound)
        case .inserted(.unverified): return .replaced(undoAt: nil)
        case .failed(.copiedInstead): return .copiedInstead
        default: return .notPasted
        }
    }

    /// A dictation's insertion owns the inserter and the clipboard only while it is being written. A hands-free
    /// dictation that is still listening has touched neither, and can last minutes, so Accept and Undo go ahead then
    /// (build note 58).
    nonisolated static func dictationBusy(_ state: DictationState) -> Bool {
        if case .finalizing = state { return true }
        return false
    }

    /// False when a dictation was still being written after `dictationWait`, or the caller no longer wants it.
    static func waitForDictation(_ access: Access, isWanted: @MainActor () -> Bool) async -> Bool {
        var waited = Duration.zero
        while access.dictationBusy() {
            guard waited < dictationWait else { return false }
            await access.sleep(step)
            waited += step
            guard isWanted() else { return false }
        }
        return isWanted()
    }

    /// AX bounds are global from the top left of the main display, AppKit's from its bottom left. Without bounds the
    /// panel opens above the bar, at the bottom middle of the screen in use.
    static func anchor(
        bounds: CGRect?, mainHeight: CGFloat? = NSScreen.screens.first?.frame.maxY,
        visibleFrame: CGRect? = NSScreen.main?.visibleFrame
    ) -> CGRect {
        if let bounds, let mainHeight, bounds.width.isFinite, bounds.height.isFinite,
            !(bounds.origin == .zero && bounds.size == .zero)
        {
            return CGRect(
                x: bounds.minX, y: mainHeight - bounds.maxY, width: max(bounds.width, 1),
                height: max(bounds.height, 1))
        }
        let screen = visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        return CGRect(
            x: screen.midX - CommandPanelFrame.width / 2, y: screen.minY + barClearance, width: CommandPanelFrame.width,
            height: 1)
    }

    /// Room for the floating bar under the panel.
    static let barClearance: CGFloat = 72
}

extension AppCommandTarget.Access {
    /// The live access over the AX client and the dictation's inserter. `typingAllowed` is the dictation's permission
    /// check (`DictationWiring.typingAllowed`).
    static func live(
        accessibility: any AccessibilityClient,
        insert: @escaping @MainActor (String, InsertionTarget) async -> DictationOutcome,
        typingAllowed: @escaping @MainActor (FrontmostApp) -> Bool,
        dictationBusy: @escaping @MainActor () -> Bool,
        frontmost: @escaping @MainActor () -> FrontmostApp? = { FrontmostApp.current() },
        ownWindow: OwnWindowText = .live
    ) -> Self {
        var access = Self()
        access.ownPID = ownWindow.pid
        access.frontmost = frontmost
        access.read = { app in
            await CommandSelection.read(
                app: app, accessibility: accessibility, typingAllowed: typingAllowed, ownWindow: ownWindow)
        }
        access.recheck = { proof, app in
            await CommandSelection.recheck(
                proof, app: app, accessibility: accessibility, typingAllowed: typingAllowed, ownWindow: ownWindow)
        }
        access.reselect = { inserted, location, proof, app in
            await CommandSelection.reselect(
                inserted, at: location, in: proof, app: app, accessibility: accessibility,
                typingAllowed: typingAllowed, ownWindow: ownWindow)
        }
        access.insert = insert
        access.dictationBusy = dictationBusy
        return access
    }
}

/// The original text behind an Undo toast. Only the toast's own actions hold it, so it goes when the toast closes,
/// is replaced or is retired.
nonisolated final class CommandOriginal: Sendable {
    /// How many exist now, so a test can prove that none outlives its toast.
    static let live = Atomic<Int>(0)

    let text: String
    /// What Halo wrote over it.
    let inserted: String
    /// Where Halo's text starts in the field; nil when Undo cannot find it again.
    let location: Int?
    let proof: CommandSelection.Proof

    init(text: String, inserted: String, location: Int?, proof: CommandSelection.Proof) {
        self.text = text
        self.inserted = inserted
        self.location = location
        self.proof = proof
        Self.live.add(1, ordering: .relaxed)
    }

    deinit { Self.live.subtract(1, ordering: .relaxed) }

    var appName: String { AppCommandTarget.name(of: proof.target.app) }
    var pid: pid_t { proof.target.app.pid }
}
