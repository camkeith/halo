import AppKit
import HaloCore
import HaloPlatform
import HaloUI
import Synchronization

/// The text selected in another app that a voice command works on (add-voice-commands D10), or, with nothing selected,
/// the field that takes a draft (slice 3). It holds what the command read there and lives only as long as the panel.
/// Accept writes through the dictation's own `TextInserter`, only after the same app and field are in front and the
/// selection still reads the same, or, for a draft, is still empty.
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
        /// The read just before inserting a draft (`CommandSelection.caret`): where the cursor is now.
        var caret: @MainActor (CommandSelection.Proof, FrontmostApp?) async -> CommandSelection.Proof? = { _, _ in nil }
        /// The read for Undo (`CommandSelection.reselect`): Halo's text, where it starts, what was read.
        var reselect: @MainActor (String, Int, CommandSelection.Proof, FrontmostApp?) async -> InsertionTarget? = {
            _, _, _, _ in
            nil
        }
        /// `TextInserter.insert`, shared with dictation. With `returnsClipboard` (Undo) the text never stays on the
        /// clipboard (audit B3). `proceed` turns false when the command is retired; it stops the write only until the
        /// chord is sent. The live closure runs the insertion in its own task, so a cancel never reaches its waits.
        var insert:
            @MainActor (String, InsertionTarget, _ returnsClipboard: Bool, _ proceed: @escaping @Sendable () -> Bool)
                async -> Written = { _, _, _, _ in Written(outcome: .cancelled) }
        /// `TextInserter.removeSelected`, for Undo of a draft: takes Halo's selected text out again.
        var remove: @MainActor (String, InsertionTarget, _ proceed: @escaping @Sendable () -> Bool) async -> Written = {
            _, _, _ in Written(outcome: .cancelled)
        }
        /// The inserter's queue, shared with dictation and Paste Last: Replace and Undo are jobs on it, from their last
        /// read of the field until their restore (round 2).
        var queue = InsertionQueue()
        /// The selection's AX bounds, or nil, as an anchor in AppKit coordinates.
        var anchor: @MainActor (CGRect?) -> CGRect = { AppCommandTarget.anchor(bounds: $0) }
        var sleep: @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    }

    /// One write: the inserter's outcome, its `restore=` code, and whether Halo held a copy of the clipboard and could
    /// not put it back (`InsertionResult.clipboardNotRestored`), so the toast says so.
    nonisolated struct Written: Equatable, Sendable {
        var outcome: DictationOutcome
        var restore: RestoreCode = .none
        var clipboardNotRestored = false
    }

    /// Whether a command still wants its write: cleared when it is retired (the panel closes or runs again, a new
    /// command, lock, sleep, quit). Read on the inserter's queues through `proceed`, so it is a lock, not main-actor
    /// state.
    nonisolated final class Wanted: Sendable {
        private let value = Mutex(true)
        var isSet: Bool { value.withLock { $0 } }
        func clear() { value.withLock { $0 = false } }
    }

    nonisolated enum Outcome: Equatable, Sendable {
        /// The field took the result. `undoAt` is where Halo's text starts when Undo can find it again; nil when the
        /// insertion could not be verified or the field has no range, so only Copy Original can help. `verified` is
        /// false when the field could not be read back. `clipboardNotRestored`: the clipboard privacy setting changed,
        /// or the pasteboard refused, before Halo could put the clipboard back.
        case replaced(undoAt: Int?, verified: Bool, clipboardNotRestored: Bool = false)
        /// The app, the field or the selection is not what the command read: nothing changed there.
        case selectionChanged
        /// A draft: another field is in front, or text is selected in it now. Nothing changed there.
        case fieldUnavailable
        /// The paste could not be confirmed and the field reads as before: the result is on the clipboard.
        case copiedInstead
        /// The clipboard refused the result, or the field refused it: nothing changed.
        case notPasted
        /// The panel went away meanwhile.
        case dropped
    }

    /// How long Accept lets the other app come back to the front after the panel goes.
    static let frontWait: Duration = .milliseconds(300)
    static let step: Duration = .milliseconds(20)

    /// What the command read. For a draft, Accept reads the cursor again: this is then where the draft went, and what
    /// it replaced there (nothing, or spaces).
    private(set) var proof: CommandSelection.Proof
    let anchor: CGRect
    /// A change of the selection, or a draft when nothing but spaces was selected.
    let kind: CommandJob.Kind
    /// A draft has no source: only the command's words reach the model.
    var source: String { kind == .change ? proof.text : "" }
    /// A page's text came from outside in full; what is selected in any other app counts as the person's own (slice 1's
    /// build note 63). A change never withholds, so nothing depends on it until a write in an app has a source.
    var outside: [Range<Int>] {
        guard kind == .change, let bundleID = proof.target.app.bundleID,
            DictationController.browserBundleIDs.contains(bundleID)
        else { return [] }
        return [0..<source.utf16.count]
    }
    /// For the toasts; never logged.
    var appName: String { Self.name(of: proof.target.app) }

    init(proof: CommandSelection.Proof, anchor: CGRect) {
        self.proof = proof
        self.anchor = anchor
        kind = proof.text.allSatisfy(\.isWhitespace) ? .write : .change
    }

    /// Nonisolated, because `CommandOriginal` names its app off the main actor too.
    nonisolated static func name(of app: FrontmostApp) -> String { app.name ?? "the other app" }

    /// The last write's `restore=` code, for the log line.
    private(set) var restore = RestoreCode.none

    /// Orders the panel out (`hide`), waits for the app to be in front and for its turn on the insertion queue, checks
    /// the field and the selection again, and inserts `text` over the selection or, for a draft, at the cursor. `wanted` stops the write until its
    /// chord when the command is retired meanwhile.
    func apply(
        _ text: String, access: Access, wanted: Wanted = Wanted(), hide: @MainActor () -> Void,
        isWanted: @MainActor () -> Bool
    ) async -> Outcome {
        hide()
        let pid = proof.target.app.pid
        var waited = Duration.zero
        while access.frontmost()?.pid != pid, waited < Self.frontWait {
            await access.sleep(Self.step)
            waited += Self.step
            guard isWanted() else { return .dropped }
        }
        guard isWanted() else { return .dropped }
        // One writer at a time: a dictation or Paste Last being written, its restore included, goes first. The field
        // is read again once the turn comes, so the check and the write see the same clipboard and field.
        await access.queue.enter(.replace)
        let outcome = await write(text, access: access, wanted: wanted, isWanted: isWanted)
        access.queue.leave()
        // Halo is quitting: refused at the turn, before the field is read again (round 5), or by the inserter when the
        // quit began during that read (notes audit 2). The queue is let go first so the quit's wait ends, and the panel
        // comes back only if the quit is cancelled: a quit that goes on ends Halo with this still waiting, so nothing
        // shows on the way out (notes audit 1).
        guard let outcome else {
            await access.queue.waitForQuitCancel()
            return isWanted() ? .notPasted : .dropped
        }
        return outcome
    }

    /// The Replace's turn on the queue, which the caller holds: nil when Halo's quit refused it.
    private func write(
        _ text: String, access: Access, wanted: Wanted, isWanted: @MainActor () -> Bool
    ) async -> Outcome? {
        if isWanted(), access.queue.refusesInsertions { return nil }
        guard isWanted() else { return .dropped }
        let target: InsertionTarget
        switch kind {
        case .change:
            guard let fresh = await access.recheck(proof, access.frontmost()) else {
                return isWanted() ? .selectionChanged : .dropped
            }
            target = fresh
        case .write:
            guard let fresh = await access.caret(proof, access.frontmost()) else {
                return isWanted() ? .fieldUnavailable : .dropped
            }
            target = fresh.target
            // Undo looks where the draft goes, not where the command began.
            if isWanted() { proof = fresh }
        }
        guard isWanted() else { return .dropped }
        let inserted = await access.insert(text, target, false) { wanted.isSet }
        restore = inserted.restore
        let lost = inserted.clipboardNotRestored
        switch inserted.outcome {
        case .inserted(.verified):
            return .replaced(undoAt: proof.range?.lowerBound, verified: true, clipboardNotRestored: lost)
        case .inserted(.unverified): return .replaced(undoAt: nil, verified: false, clipboardNotRestored: lost)
        case .failed(.copiedInstead): return .copiedInstead
        case .failed(.notInserted(.quitting, _)): return nil
        default: return .notPasted
        }
    }

    /// AX bounds are global from the top left of the main display, AppKit's from its bottom left. Without usable
    /// bounds (none, empty, with an edge that is not finite, or on no screen: another app's answer is untrusted) the
    /// panel opens above the bar, at the bottom middle of the screen in use.
    static func anchor(
        bounds: CGRect?, mainHeight: CGFloat? = NSScreen.screens.first?.frame.maxY,
        visibleFrame: CGRect? = NSScreen.main?.visibleFrame, screens: [CGRect] = NSScreen.screens.map(\.frame)
    ) -> CGRect {
        if let bounds, let mainHeight, mainHeight.isFinite, AXScreenRect.isUsable(bounds),
            !(bounds.origin == .zero && bounds.size == .zero)
        {
            let flipped = CGRect(
                x: bounds.minX, y: mainHeight - bounds.maxY, width: max(bounds.width, 1),
                height: max(bounds.height, 1))
            if AXScreenRect.isUsable(flipped), screens.contains(where: { $0.intersects(flipped) }) { return flipped }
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
        insert:
            @escaping @MainActor (String, InsertionTarget, Bool, @escaping @Sendable () -> Bool) async ->
            AppCommandTarget.Written,
        remove:
            @escaping @MainActor (String, InsertionTarget, @escaping @Sendable () -> Bool) async ->
            AppCommandTarget.Written,
        typingAllowed: @escaping @MainActor (FrontmostApp) -> Bool,
        queue: InsertionQueue,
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
        access.caret = { proof, app in
            await CommandSelection.caret(
                proof, app: app, accessibility: accessibility, typingAllowed: typingAllowed, ownWindow: ownWindow)
        }
        access.reselect = { inserted, location, proof, app in
            await CommandSelection.reselect(
                inserted, at: location, in: proof, app: app, accessibility: accessibility,
                typingAllowed: typingAllowed, ownWindow: ownWindow)
        }
        access.insert = insert
        access.remove = remove
        access.queue = queue
        return access
    }
}

/// The original text behind an Undo toast. Only the toast's own actions hold it, and an Undo waiting its turn through
/// a box its retirement empties, so it goes when the toast closes (other than by Undo), is replaced or is retired.
nonisolated final class CommandOriginal: Sendable {
    /// How many of one controller's originals exist now, so a test can prove that none outlives its toast. Each
    /// controller counts its own, so one test's leak cannot fail another's.
    final class Count: Sendable {
        private let value = Atomic<Int>(0)
        var current: Int { value.load(ordering: .relaxed) }
        func add(_ delta: Int) { value.add(delta, ordering: .relaxed) }
    }

    let text: String
    /// What Halo wrote over it.
    let inserted: String
    /// Where Halo's text starts in the field; nil when Undo cannot find it again.
    let location: Int?
    let proof: CommandSelection.Proof
    private let count: Count

    init(text: String, inserted: String, location: Int?, proof: CommandSelection.Proof, count: Count) {
        self.text = text
        self.inserted = inserted
        self.location = location
        self.proof = proof
        self.count = count
        count.add(1)
    }

    deinit { count.add(-1) }

    var appName: String { AppCommandTarget.name(of: proof.target.app) }
    var pid: pid_t { proof.target.app.pid }
    /// Halo inserted a draft where nothing but spaces was selected, so there is no original to copy.
    var isDraft: Bool { text.allSatisfy(\.isWhitespace) }
}
