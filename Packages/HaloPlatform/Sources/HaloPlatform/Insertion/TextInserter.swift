import AppKit
import Carbon
import CoreGraphics
import Foundation
import HaloCore
import Synchronization

/// The clock insertion waits on: monotonic time since an arbitrary origin, and sleeping.
/// Tests pass a fake that advances at once.
public protocol InsertionClock: Sendable {
    var now: Duration { get }
    func sleep(for duration: Duration) async
}

/// `ContinuousClock`, measured from the clock's creation.
public struct SystemInsertionClock: InsertionClock {
    private let origin = ContinuousClock.now

    public init() {}

    public var now: Duration { ContinuousClock.now - origin }

    public func sleep(for duration: Duration) async {
        try? await Task.sleep(for: duration)
    }
}

/// The read-back result, the `verify=` log code (add-dictation design.md D15).
public enum VerifyCode: String, Sendable {
    /// The text was found at the caret.
    case verified
    /// The value changed but the text was not found, or the element exposes no value.
    case unverified
    /// The value is readable and did not change.
    case failed
    /// No read-back: nothing was typed or pasted.
    case none
}

/// What happened to the user's clipboard, the `restore=` log code (D15).
public enum RestoreCode: String, Sendable {
    case restored
    case rejected
    /// macOS 27 and the access behavior is not Allow: the clipboard was not read.
    case skippedPolicy
    /// The user copied something after Halo's write.
    case skippedChanged
    /// No usable snapshot was ready for the restore.
    case skippedLarge
    /// The words were left on the clipboard on purpose (clipboard only, or a failed paste).
    case kept
    /// The clipboard was not used.
    case none
}

/// One insertion's result (D8, D15). Times are on the inserter's `InsertionClock`.
public struct InsertionResult: Sendable, Equatable {
    /// The route that ran last (an AX write that fell back reports the fallback).
    public var route: Route
    public var appClass: AppClass
    public var verify: VerifyCode = .none
    public var restore: RestoreCode = .none
    /// The target asked for the promised string (diagnostic only).
    public var receipt = false
    /// When the AX write, the chord or the typed text was sent.
    public var dispatchedAt: Duration?
    /// When the read-back found the text.
    public var verifiedAt: Duration?
    public var outcome: DictationOutcome
    /// Halo held a copy of the clipboard to put back after the paste and could not: the clipboard privacy setting
    /// changed meanwhile, or the pasteboard refused the copy. False when Halo never read the clipboard (the setting did
    /// not allow it), so only a change during this insertion is reported (add-voice-commands, the lead's clipboard
    /// note).
    public var clipboardNotRestored = false
    var confirmedField: DictationField?

    public init(route: Route, appClass: AppClass, outcome: DictationOutcome) {
        self.route = route
        self.appClass = appClass
        self.outcome = outcome
    }
}

/// The insertion engine (D8). Main actor, but it never blocks it: AX calls run on the AX
/// client's queue, the chord on the poster's, the snapshot on the snapshotter's, and the main
/// actor only awaits them, so the pasteboard promise is served while a paste is in flight.
@MainActor
public final class TextInserter {
    public static let axReadBackWindow: Duration = .milliseconds(50)
    public static let readBackWindow: Duration = .milliseconds(150)
    public static let readBackInterval: Duration = .milliseconds(10)
    public static let snapshotWait: Duration = .milliseconds(100)
    public static let unverifiedRestoreDelay: Duration = .seconds(1)

    private let accessibility: any AccessibilityClient
    private let pasteboard: any PasteboardWriting
    private let snapshotter: any ClipboardSnapshotting
    private let poster: KeyPoster
    private let clock: any InsertionClock
    private let scope: @MainActor () -> ControlScope
    private let trusted: @MainActor (String) -> Bool
    private let pasteKey: @MainActor () -> CGKeyCode?
    private let inputMode: @MainActor () -> Bool
    private let osVersion: OperatingSystemVersion
    /// The store edition's last check before Command-V, nil in the direct edition (add-macos-testflight D3). Set, it
    /// also means that no field can be read back, so a paste leaves the words on the clipboard.
    private let pasteGate: (@MainActor (pid_t) -> Bool)?
    /// Halo's own windows, which take the words on the main actor (`OwnWindowText`).
    public let ownWindow: OwnWindowText
    /// The one line of writes into other apps: a dictation, Paste Last, and a voice command's Replace and Undo each
    /// hold it from before their last target read until their insertion, restore included, has returned.
    public let queue = InsertionQueue()

    /// Halo's own focused text view, when there is one (add-notes-editor D8). Consulted first,
    /// before the control-scope check, the planner, any AX call and any pasteboard write, and by
    /// `insert(_:into:)` only for a target in Halo's own window (M27); the App sets it. Returns nil
    /// by default.
    public var ownTarget: @MainActor () -> (any OwnTextTarget)? = { nil }

    public init(
        accessibility: any AccessibilityClient,
        pasteboard: any PasteboardWriting,
        snapshotter: any ClipboardSnapshotting,
        poster: KeyPoster,
        clock: any InsertionClock,
        scope: @escaping @MainActor () -> ControlScope,
        trusted: @escaping @MainActor (String) -> Bool,
        pasteKey: @escaping @MainActor () -> CGKeyCode?,
        inputMode: @escaping @MainActor () -> Bool,
        osVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
        pasteGate: (@MainActor (pid_t) -> Bool)? = nil,
        ownWindow: OwnWindowText = .live
    ) {
        self.accessibility = accessibility
        self.pasteboard = pasteboard
        self.snapshotter = snapshotter
        self.poster = poster
        self.clock = clock
        self.scope = scope
        self.trusted = trusted
        self.pasteKey = pasteKey
        self.inputMode = inputMode
        self.osVersion = osVersion
        self.pasteGate = pasteGate
        self.ownWindow = ownWindow
    }

    /// The live engine over `NSPasteboard.general` and the current keyboard layout.
    public static func live(
        sourceBundleID: String, accessibility: any AccessibilityClient, ownWindow: OwnWindowText = .live
    ) -> TextInserter {
        let resolver = PasteKeyResolver()
        #if HALO_APP_STORE
            // Without a key that types "v" the words stay on the clipboard: this edition never types text.
            let inputMode: @MainActor () -> Bool = { true }
            let pasteGate: (@MainActor (pid_t) -> Bool)? = { pid in
                !IsSecureEventInputEnabled() && ControlPermission.processTrusted()
                    && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
            }
        #else
            let inputMode: @MainActor () -> Bool = InputSourceState.isInputMode
            let pasteGate: (@MainActor (pid_t) -> Bool)? = nil
        #endif
        return TextInserter(
            accessibility: accessibility,
            pasteboard: PasteboardWriter(sourceBundleID: sourceBundleID),
            snapshotter: ClipboardSnapshotter(),
            poster: KeyPoster(),
            clock: SystemInsertionClock(),
            scope: ControlPermission.liveScope,
            trusted: ControlPermission.trusted(forBundleID:),
            pasteKey: { resolver.current() },
            inputMode: inputMode,
            pasteGate: pasteGate,
            ownWindow: ownWindow)
    }

    /// Inserts `text` into `target` (captured at insertion time) by the D8 route.
    /// - Parameters:
    ///   - snapshot: the clipboard snapshot started earlier in the session, if any; refreshed
    ///     when needed for a paste, or used without waiting to roll back a rejected fallback copy.
    ///   - onLanded: called once with the outcome as soon as it is known, before the 1 s wait
    ///     of an unverified restore. Not called when `proceed` stopped the insertion.
    ///   - proceed: false once the session was cancelled. Read again after every await, and on
    ///     the AX queue or the poster queue at the start of a write, paste or typed insertion
    ///     that is already awaited, so that call does not change the field.
    ///   - returnsClipboard: the clipboard is only borrowed, for text that must not stay on it (a voice command's
    ///     Undo puts the person's original back; add-voice-commands audit B3). A route that would leave the text on
    ///     the clipboard writes nothing and ends `cancelled`; a paste is sent only when the previous clipboard can be
    ///     put back, and one that the read-back cannot confirm is read once more after `unverifiedRestoreDelay`,
    ///     then the clipboard is put back whatever it shows (`cancelled` when the field still reads as before). When
    ///     it cannot be put back (`clipboardNotRestored`), the borrowed text is cleared from it instead. A typed
    ///     insertion the read-back cannot confirm is read once more after `unverifiedRestoreDelay` too.
    ///
    /// Cancelling the calling task stops the insertion only until the chord, the typed text or the AX write is sent,
    /// as `proceed` does. From there every wait keeps its full time, so a slow app is never handed the person's
    /// earlier clipboard (add-voice-commands round 2). The caller holds `queue` around the insertion when it writes
    /// into another app.
    public func insert(
        _ text: String,
        into target: InsertionTarget,
        snapshot: PendingSnapshot? = nil,
        onLanded: (DictationOutcome) -> Void = { _ in },
        proceed: @escaping @Sendable () -> Bool = { true },
        returnsClipboard: Bool = false
    ) async -> InsertionResult {
        let cancelled = CancelFlag()
        return await withTaskCancellationHandler {
            await insertNow(
                text, into: target, snapshot: snapshot, onLanded: onLanded,
                proceed: { !cancelled.isSet && proceed() }, returnsClipboard: returnsClipboard)
        } onCancel: {
            cancelled.set()
        }
    }

    /// Set once when the inserting task is cancelled; read on the AX and poster queues through `proceed`.
    private final class CancelFlag: Sendable {
        private let value = Mutex(false)
        var isSet: Bool { value.withLock { $0 } }
        func set() { value.withLock { $0 = true } }
    }

    private func insertNow(
        _ text: String, into target: InsertionTarget, snapshot: PendingSnapshot?, onLanded: (DictationOutcome) -> Void,
        proceed: @escaping @Sendable () -> Bool, returnsClipboard: Bool
    ) async -> InsertionResult {
        // Only a target in Halo's own window may become the note editor: words captured for another app never land
        // in a note that took the focus while they were cleaned (add-notes-editor M27).
        if target.app.pid == ownWindow.pid, let own = ownTarget() {
            snapshot?.cancel()
            guard proceed() else { return InsertionResult(route: .inProcess, appClass: .native, outcome: .cancelled) }
            let result = insertInProcess(text, into: own)
            onLanded(result.outcome)
            return result
        }
        let route = target.app.pid == ownWindow.pid ? .ownWindow : plannedRoute(to: target)
        // Halo is quitting (round 4): an insertion that has not begun writes nothing, so no new restore is left for
        // the exit. A focused text view of Halo's own takes the words in process above; every other route is refused
        // here, `.ownWindow` included, though it never leaves a restore pending (its copy-instead fallback keeps the
        // words on the clipboard). The words wait for Paste Last (`notInserted(.quitting)`).
        if queue.refusesInsertions {
            snapshot?.cancel()
            return InsertionResult(
                route: route, appClass: target.appClass,
                outcome: .failed(.notInserted(.quitting, appName: target.app.name)))
        }
        var (result, restore) = await run(
            route, text: text, target: target, snapshot: snapshot, proceed: proceed, borrow: returnsClipboard)
        if restore == nil {
            snapshot?.cancel()
            pending = nil
        }
        result.receipt = pasteboard.promiseServed
        if result.outcome != .cancelled { onLanded(result.outcome) }
        if let restore {
            result.restore = await restoreCode(restore, verify: result.verify, dispatchedAt: result.dispatchedAt)
            pending = nil
            result.clipboardNotRestored = restore.allowed && Self.notRestored(result.restore)
            if returnsClipboard, result.clipboardNotRestored { clearBorrowed(written: restore.written) }
        }
        return result
    }

    /// The D8 route into another app now.
    private func plannedRoute(to target: InsertionTarget) -> Route {
        let currentScope = scope()
        return InsertionPlanner.route(
            target: target.plannerTarget,
            scope: currentScope,
            trusted: currentScope == .chosenAppsOnly && target.app.bundleID.map(trusted) == true,
            pasteKey: pasteKey(),
            inputMode: inputMode())
    }

    /// Takes `text` out of another app again, for a voice command's Undo of a draft (add-voice-commands slice 3): the
    /// caller has just selected it there (`CommandSelection.reselect`), and one press of the Delete key removes the
    /// selection. The clipboard is not used, because pasting nothing leaves most fields as they are. Nothing is sent
    /// when the selection right before the key is not exactly `text` (with nothing selected the key would take one
    /// character), where Halo may not type, or once `proceed` is false; the outcome is then `cancelled`, as it is when
    /// the field still reads as before a second after the key. `inserted`
    /// means that the field changed: verified when it reads exactly as it did without `text`. The caller holds `queue`.
    public func removeSelected(
        _ text: String, from target: InsertionTarget, proceed: @escaping @Sendable () -> Bool = { true }
    ) async -> InsertionResult {
        let route = plannedRoute(to: target)
        var result = InsertionResult(route: route, appClass: target.appClass, outcome: .cancelled)
        switch route {
        case .axWrite, .paste, .typing: break
        case .refused, .clipboardOnly, .inProcess, .ownWindow: return result
        }
        guard target.app.pid != ownWindow.pid, pasteGate == nil, !text.isEmpty, let token = target.element?.token
        else { return result }
        if queue.refusesInsertions {
            result.outcome = .failed(.notInserted(.quitting, appName: target.app.name))
            return result
        }
        _ = await poster.waitForModifierRelease(proceed: proceed)
        guard proceed(), let before = await accessibility.readBack(token: token),
            let expected = Self.without(text, in: before),
            await accessibility.selection(token: token)?.text == text, proceed(),
            await poster.pressDelete(to: target.app.pid, proceed: proceed)
        else { return result }
        result.dispatchedAt = clock.now
        let start = clock.now
        var last: TextState?
        repeat {
            await pause(Self.readBackInterval)
            last = await accessibility.readBack(token: token)
        } while last?.value != expected && clock.now - start < Self.readBackWindow
        if last == before {
            // A slow app: look once more, as the borrowed paste does.
            await pause(Self.unverifiedRestoreDelay - (clock.now - start))
            last = await accessibility.readBack(token: token)
        }
        guard last != before else {
            result.verify = .failed
            return result
        }
        let verified = last?.value == expected
        result.verify = verified ? .verified : .unverified
        result.verifiedAt = verified ? clock.now : nil
        result.outcome = .inserted(verified ? .verified : .unverified)
        return result
    }

    /// `state`'s value without `text`, which must end at the caret (the end of the selection); nil when it does not.
    nonisolated static func without(_ text: String, in state: TextState) -> String? {
        guard let caret = state.caret, landedAtCaret(state, text: text) else { return nil }
        var units = Array(state.value.utf16)
        units.removeSubrange((caret - text.utf16.count)..<caret)
        return String(decoding: units, as: UTF16.self)
    }

    /// Gives `text` to `ownTarget` when it returns a view: inserted, route `inProcess`, with no
    /// scope check, AX call or pasteboard write. Nil when Halo has no focused text view of its own.
    public func insertInProcess(_ text: String) -> InsertionResult? {
        ownTarget().map { insertInProcess(text, into: $0) }
    }

    private func insertInProcess(_ text: String, into target: any OwnTextTarget) -> InsertionResult {
        target.insert(text)
        var result = InsertionResult(route: .inProcess, appClass: .native, outcome: .inserted(.verified))
        result.verify = .verified
        result.dispatchedAt = clock.now
        result.verifiedAt = result.dispatchedAt
        return result
    }

    #if DEBUG
        /// A benchmark write may target only its scratch document. There is no keyed or clipboard fallback.
        public func insertInScratch(
            _ text: String, target: InsertionTarget, write: (ElementToken) async -> DebugScratchWrite
        ) async -> DebugScratchInsertion {
            guard target.appClass == .native, let element = target.element, !element.isSecure else {
                return .wrongTarget
            }
            switch await write(element.token) {
            case .wrongTarget:
                return .wrongTarget
            case .failed:
                return .failed
            case .wrote(let before):
                let result = InsertionResult(
                    route: .axWrite(fallback: .refused), appClass: target.appClass, outcome: .failed(.nothingHeard))
                guard
                    let verified = await finishAXWrite(
                        result, token: element.token, before: before, text: text, target: target)
                else { return .failed }
                return .completed(verified)
            }
        }
    #endif

    /// Starts the session's clipboard snapshot on the snapshotter's queue when the clipboard policy lets Halo read
    /// it (D7, D8); nil when it does not, so a macOS 27 Ask policy never sees a read.
    public func beginSnapshot() -> PendingSnapshot? {
        guard mayReadClipboard else { return nil }
        return snapshotter.start()
    }

    /// Whether the clipboard policy lets Halo read the clipboard now: the same rule as the snapshot's, so a
    /// snippet's `{clipboard}` never makes a macOS 27 Ask policy alert (add-personalization D14).
    public var mayReadClipboard: Bool {
        ClipboardPolicy.mayRestore(osVersion: osVersion, accessBehavior: pasteboard.accessBehavior)
    }

    /// Copy Last Transcript (D9): a normal string with no nspasteboard markers, because the user chose to copy,
    /// carrying the launch's dictated marker (add-notes-editor D8). False when the pasteboard refused the write.
    public func copy(_ text: String) -> Bool {
        if case .written = pasteboard.writePlain(text, markers: false, dictated: true) { return true }
        return false
    }

    // MARK: Routes

    /// A paste's clipboard restore, run after `onLanded`.
    private struct PlannedRestore {
        /// The access policy allowed a snapshot.
        var allowed: Bool
        var snapshot: ClipboardSnapshot?
        /// The `changeCount` right after Halo's write.
        var written: Int
    }

    private func run(
        _ route: Route, text: String, target: InsertionTarget, snapshot: PendingSnapshot?,
        proceed: @escaping @Sendable () -> Bool, borrow: Bool
    ) async -> (InsertionResult, PlannedRestore?) {
        let appName = target.app.name
        var result = InsertionResult(route: route, appClass: target.appClass, outcome: .failed(.nothingHeard))
        switch route {
        case .ownWindow:
            // Halo's own fields take text on the main actor; one without a text field would get a copy.
            guard !borrow else { return stopped(&result) }
            return insertOwn(text, target: target, snapshot: snapshot, proceed: proceed)
        case .refused:
            result.outcome = .failed(.notInserted(.secureField, appName: appName))
        case .clipboardOnly(let reason):
            guard proceed(), !borrow else { return stopped(&result) }
            copyInstead(text, reason: reason, appName: appName, snapshot: snapshot, &result)
        case .axWrite(let fallback):
            guard let token = target.element?.token else {
                return await run(
                    fallback, text: text, target: target, snapshot: snapshot, proceed: proceed, borrow: borrow)
            }
            let before = await accessibility.readBack(token: token)
            guard proceed() else { return stopped(&result) }
            let wrote = await accessibility.write(text, to: token, proceed: proceed)
            // A cancel observed on the AX queue skipped the attribute. A failed write still
            // falls through to the keyed route, and a write that landed is not sent again.
            if !wrote, !proceed() { return stopped(&result) }
            guard wrote else {
                return await run(
                    fallback, text: text, target: target, snapshot: snapshot, proceed: proceed, borrow: borrow)
            }
            guard
                let verified = await finishAXWrite(
                    result, token: token, before: before, text: text, target: target)
            else {
                return await run(
                    fallback, text: text, target: target, snapshot: snapshot, proceed: proceed, borrow: borrow)
            }
            return (verified, nil)
        case .paste(let keyCode):
            if let pasteGate {
                // The store edition's paste leaves the text on the clipboard: never for borrowed text.
                guard !borrow else { return stopped(&result) }
                let pasted = await pasteKeepingCopy(
                    text, keyCode: keyCode, target: target, gate: pasteGate, proceed: proceed)
                return (pasted, nil)
            }
            let terminal = target.appClass == .terminal
            let shaped = terminal ? TerminalText.shape(text) : text
            let allowed = mayReadClipboard
            if !allowed { snapshot?.cancel() }
            var saved = allowed ? await resolveSnapshot(snapshot) : nil
            guard proceed() else { return stopped(&result) }
            // Borrowed text goes on the clipboard only when the clipboard can be given back. The restore code says why
            // not: the clipboard privacy setting (`skippedPolicy`), or a clipboard too large or too slow to copy.
            if borrow, saved == nil {
                result.restore = allowed ? .skippedLarge : .skippedPolicy
                return stopped(&result)
            }
            let token = target.element?.token
            let before = await readBefore(token)
            guard proceed() else { return stopped(&result) }
            _ = await poster.waitForModifierRelease(proceed: proceed)
            guard proceed() else { return stopped(&result) }
            // Something was copied since the snapshot (Copy Last Transcript during the modifier wait, say): copy the
            // clipboard again, so the restore puts back what the person copied last, not the older copy (round 3). A
            // copy that lands during that copy is checked once more (round 4); a clipboard still changing after that
            // goes ahead with the newest copy Halo has.
            var copies = 0
            while copies < 2, let earlier = saved, pasteboard.changeCount != earlier.changeCount {
                copies += 1
                saved = mayReadClipboard ? await resolveSnapshot(nil) : nil
                guard proceed() else { return stopped(&result) }
                if borrow, saved == nil {
                    result.restore = mayReadClipboard ? .skippedLarge : .skippedPolicy
                    return stopped(&result)
                }
            }
            let written: Int
            switch pasteboard.writePromise(shaped) {
            case .written(let count):
                written = count
                pending = PendingWrite(snapshot: saved, written: count, allowed: allowed, borrow: borrow)
            case .rejected(let previous, let prepared):
                result.restore = rollbackRejectedWrite(
                    previous: previous, prepared: prepared, saved: saved, allowed: allowed)
                guard proceed() else { return stopped(&result) }
                result.outcome = .failed(.notInserted(.pasteboardRejected, appName: appName))
                return (result, nil)
            }
            let posted = await poster.postPaste(keyCode: keyCode, to: target.app.pid, proceed: proceed)
            guard posted else {
                return stoppedAfterPromise(&result, saved: saved, written: written, allowed: allowed, borrow: borrow)
            }
            result.dispatchedAt = clock.now
            var verify = await readBackKeyed(token, before: before, text: shaped, terminal: terminal)
            if borrow, verify.code == .failed, let token {
                // A slow app can take the paste after the read-back window: look once more, as late as the
                // unverified restore, before the clipboard is given back.
                let wait = result.dispatchedAt.map { $0 + Self.unverifiedRestoreDelay - clock.now } ?? .zero
                if wait > .zero { await pause(wait) }
                verify = Self.judge(await accessibility.readBack(token: token), before: before) {
                    terminal ? Self.terminalLanded($0, text: shaped) : Self.landedAtCaret($0, text: shaped)
                }
                result.restore = restoreIfOwned(saved, written: written, allowed: allowed)
                if Self.notRestored(result.restore) {
                    result.clipboardNotRestored = true
                    clearBorrowed(written: written)
                }
                guard verify.code != .failed else {
                    result.verify = .failed
                    result.outcome = .cancelled
                    return (result, nil)
                }
                settle(verify, before: before, text: text, target: target, result: &result)
                return (result, nil)
            }
            if verify.code == .failed {
                // The words are already on the clipboard; they stay there.
                result.verify = .failed
                result.restore = .kept
                result.outcome = .failed(.copiedInstead(.couldNotType, appName: appName))
                return (result, nil)
            }
            settle(verify, before: before, text: text, target: target, result: &result)
            return (result, PlannedRestore(allowed: allowed, snapshot: saved, written: written))
        case .inProcess:
            // Never planned: `insertInProcess` runs before the planner.
            break
        case .typing:
            let token = target.element?.token
            let before = await readBefore(token)
            guard proceed() else { return stopped(&result) }
            _ = await poster.waitForModifierRelease(proceed: proceed)
            guard proceed() else { return stopped(&result) }
            let typed = await poster.type(text, to: target.app.pid, proceed: proceed)
            guard typed else { return stopped(&result) }
            result.dispatchedAt = clock.now
            var verify = await readBackKeyed(token, before: before, text: text, terminal: false)
            if borrow, verify.code == .failed, let token {
                // A slow app can show typed text after the read-back window too: look once more, as the paste does,
                // so a failed Undo is never reported while its text appears (round 2, note 8).
                let wait = result.dispatchedAt.map { $0 + Self.unverifiedRestoreDelay - clock.now } ?? .zero
                if wait > .zero { await pause(wait) }
                verify = Self.judge(await accessibility.readBack(token: token), before: before) {
                    Self.landedAtCaret($0, text: text)
                }
            }
            if verify.code == .failed {
                result.verify = .failed
                guard !borrow else { return stopped(&result) }
                copyInstead(text, reason: .couldNotType, appName: appName, snapshot: snapshot, &result)
            } else {
                settle(verify, before: before, text: text, target: target, result: &result)
            }
        }
        return (result, nil)
    }

    /// Copies the words, then sends one Command-V if `gate` still allows it (add-macos-testflight D3). Nothing confirms
    /// the paste, so the words stay on the clipboard whatever happens. A closed gate (secure input, no permission, or
    /// another app in front) ends as a copy.
    private func pasteKeepingCopy(
        _ text: String, keyCode: CGKeyCode, target: InsertionTarget, gate: @MainActor (pid_t) -> Bool,
        proceed: @escaping @Sendable () -> Bool
    ) async -> InsertionResult {
        var result = InsertionResult(
            route: .clipboardOnly(.typingOff), appClass: target.appClass, outcome: .cancelled)
        _ = await poster.waitForModifierRelease(proceed: proceed)
        guard proceed() else { return result }
        let shaped = target.appClass == .terminal ? TerminalText.shape(text) : text
        copyInstead(shaped, reason: .typingOff, appName: target.app.name, snapshot: nil, &result)
        guard result.restore == .kept, gate(target.app.pid) else { return result }
        result.route = .paste(keyCode: keyCode)
        guard await poster.postPaste(keyCode: keyCode, to: target.app.pid, proceed: proceed) else {
            result.outcome = .cancelled
            return result
        }
        result.dispatchedAt = clock.now
        result.verify = .unverified
        result.outcome = .inserted(.unverified)
        return result
    }

    /// Halo's own window: the focused text view takes the words on the main actor, a password field refuses them, and
    /// with no text field they go on the clipboard. An AX call here would run AppKit off the main thread.
    private func insertOwn(
        _ text: String, target: InsertionTarget, snapshot: PendingSnapshot?, proceed: () -> Bool
    ) -> (InsertionResult, PlannedRestore?) {
        let appName = target.app.name
        var result = InsertionResult(route: .ownWindow, appClass: target.appClass, outcome: .failed(.nothingHeard))
        guard proceed() else { return stopped(&result) }
        switch ownWindow.insert(text) {
        case .inserted:
            result.dispatchedAt = clock.now
            settle(ReadBack(code: .verified), before: nil, text: text, target: target, result: &result)
        case .secureField:
            result.route = .refused
            result.outcome = .failed(.notInserted(.secureField, appName: appName))
        case .noTextField:
            result.route = .clipboardOnly(.noTextField)
            copyInstead(text, reason: .noTextField, appName: appName, snapshot: snapshot, &result)
        case .unchanged:
            result.verify = .failed
            copyInstead(text, reason: .couldNotType, appName: appName, snapshot: snapshot, &result)
        }
        return (result, nil)
    }

    private func finishAXWrite(
        _ original: InsertionResult, token: ElementToken, before: TextState?, text: String, target: InsertionTarget
    ) async -> InsertionResult? {
        var result = original
        result.dispatchedAt = clock.now
        let verify = await readBack(token, before: before, window: Self.axReadBackWindow, immediate: true) {
            Self.writeLanded($0, before: before, text: text)
        }
        // An unchanged field permits the ordinary route's fallback. A changed but unverified field is never written again.
        guard verify.code != .failed else { return nil }
        settle(verify, before: before, text: text, target: target, result: &result)
        return result
    }

    /// The field was not changed. The caller cancels a snapshot that no route used.
    private func stopped(_ result: inout InsertionResult) -> (InsertionResult, PlannedRestore?) {
        result.outcome = .cancelled
        return (result, nil)
    }

    /// The promise was written and the chord was not. Put the previous clipboard back when this
    /// write is still the latest one and the snapshot was saved. A cancel that resumed the
    /// snapshot read with nil never reaches here: the paste route returns before `writePromise`.
    private func stoppedAfterPromise(
        _ result: inout InsertionResult, saved: ClipboardSnapshot?, written: Int, allowed: Bool, borrow: Bool
    ) -> (InsertionResult, PlannedRestore?) {
        result.restore = restoreIfOwned(saved, written: written, allowed: allowed)
        // As after a paste: borrowed text never stays on the clipboard, and a restore Halo meant to make and could not
        // is reported (round 3, note 4).
        if allowed, Self.notRestored(result.restore) {
            result.clipboardNotRestored = true
            if borrow { clearBorrowed(written: written) }
        }
        result.outcome = .cancelled
        return (result, nil)
    }

    private func copyInstead(
        _ text: String, reason: CopyReason, appName: String?, snapshot: PendingSnapshot?,
        _ result: inout InsertionResult
    ) {
        let allowed = mayReadClipboard
        if !allowed { snapshot?.cancel() }
        // Fallback copy never starts or waits on a read. Only a completed session snapshot can roll it back.
        let saved = allowed ? snapshot?.readySnapshot : nil
        // Only a dictation with no text field is marked as dictated (add-notes-editor D8).
        switch pasteboard.writePlain(text, markers: true, dictated: reason == .noTextField) {
        case .written:
            result.restore = .kept
            result.outcome = .failed(.copiedInstead(reason, appName: appName))
        case .rejected(let previous, let prepared):
            result.restore = rollbackRejectedWrite(
                previous: previous, prepared: prepared, saved: saved, allowed: allowed)
            result.outcome = .failed(.notInserted(.pasteboardRejected, appName: appName))
        }
    }

    private struct ReadBack {
        let code: VerifyCode
        var matched: TextState?
    }

    private func settle(
        _ read: ReadBack, before: TextState?, text: String, target: InsertionTarget, result: inout InsertionResult
    ) {
        let verified = read.code == .verified
        result.verify = verified ? .verified : .unverified
        result.verifiedAt = verified ? clock.now : nil
        result.outcome = .inserted(verified ? .verified : .unverified)
        if let before, let after = read.matched {
            result.confirmedField = DictationField(target: target, before: before, after: after, inserted: text)
        }
    }

    /// The read-back after a chord or typed text, every 10 ms for 150 ms. Without an element
    /// there is nothing to read: unverified.
    private func readBackKeyed(_ token: ElementToken?, before: TextState?, text: String, terminal: Bool) async
        -> ReadBack
    {
        guard let token else { return ReadBack(code: .unverified) }
        return await readBack(token, before: before, window: Self.readBackWindow, immediate: false) {
            terminal ? Self.terminalLanded($0, text: text) : Self.landedAtCaret($0, text: text)
        }
    }

    /// Reads the element (first at once when `immediate`, then every 10 ms) until `landed` or
    /// the window ends. Failed means readable and unchanged from `before`; unverified means
    /// changed without a match, or no readable value.
    private func readBack(
        _ token: ElementToken, before: TextState?, window: Duration, immediate: Bool,
        landed: (TextState) -> Bool
    ) async -> ReadBack {
        let signposter = HaloLog.signposter
        let interval = signposter.beginInterval("readBack", id: signposter.makeSignpostID())
        defer { signposter.endInterval("readBack", interval) }
        let start = clock.now
        var last: TextState?
        var wait = !immediate
        repeat {
            if wait { await pause(Self.readBackInterval) }
            wait = true
            last = await accessibility.readBack(token: token)
            // A field that already ended with the text, and did not change, is not proof the
            // write or paste landed. Calling it verified restores the clipboard at once, under
            // a Command-V the app has not handled, and it skips the paste fallback.
            if let last, landed(last), last != before { return ReadBack(code: .verified, matched: last) }
        } while clock.now - start < window
        return Self.judge(last, before: before) { _ in false }
    }

    /// One read's verdict: landed (and changed) is verified, unchanged from `before` is failed, anything else
    /// (changed without a match, or unreadable) is unverified.
    private static func judge(_ read: TextState?, before: TextState?, landed: (TextState) -> Bool) -> ReadBack {
        guard let read, let before else { return ReadBack(code: .unverified) }
        if landed(read), read != before { return ReadBack(code: .verified, matched: read) }
        return ReadBack(code: read == before ? .failed : .unverified)
    }

    private func readBefore(_ token: ElementToken?) async -> TextState? {
        guard let token else { return nil }
        return await accessibility.readBack(token: token)
    }

    // MARK: Clipboard

    private func rollbackRejectedWrite(
        previous: Int, prepared: Int?, saved: ClipboardSnapshot?, allowed: Bool
    ) -> RestoreCode {
        guard let prepared, prepared != previous else { return .none }
        return restoreIfOwned(saved, written: prepared, allowed: allowed, previous: previous)
    }

    /// The session's snapshot, or a new one when there is none or the clipboard changed since;
    /// nil when it is over the limit or not ready within 100 ms in all.
    private func resolveSnapshot(_ pending: PendingSnapshot?) async -> ClipboardSnapshot? {
        let start = clock.now
        if let pending {
            guard let snapshot = await pending.value(within: Self.snapshotWait, clock: clock) else { return nil }
            if snapshot.changeCount == pasteboard.changeCount { return snapshot }
        }
        let left = Self.snapshotWait - (clock.now - start)
        guard left > .zero, mayReadClipboard else { return nil }
        return await snapshotter.start().value(within: left, clock: clock)
    }

    /// D8 paste step 7: verified restores at once, unverified 1 s after the chord; only while
    /// `changeCount` is still the one right after Halo's write.
    private func restoreCode(_ restore: PlannedRestore, verify: VerifyCode, dispatchedAt: Duration?) async
        -> RestoreCode
    {
        guard restore.allowed, mayReadClipboard else { return .skippedPolicy }
        guard restore.snapshot != nil else { return .skippedLarge }
        if verify == .unverified, let dispatchedAt {
            let wait = dispatchedAt + Self.unverifiedRestoreDelay - clock.now
            if wait > .zero { await pause(wait) }
        }
        return restoreIfOwned(restore.snapshot, written: restore.written, allowed: true)
    }

    /// The setting changed since the copy, or the pasteboard refused it: borrowed text still must not stay on the
    /// clipboard, so it is cleared while it is still Halo's write. Clearing writes and reads nothing.
    private func clearBorrowed(written: Int) {
        guard pasteboard.changeCount == written else { return }
        _ = pasteboard.restore(ClipboardSnapshot(changeCount: written, items: []))
    }

    /// A wait from the chord on keeps its full time even in a cancelled task: `SystemInsertionClock.sleep` would return
    /// at once there, the read-back would spin and the clipboard would go back before a slow app takes the paste
    /// (round 2, blocker 2). The unstructured task does not inherit the caller's cancellation.
    /// Detached, so a read-back poll adds no main-actor hop beyond its resume (round 3, note 1).
    private func pause(_ duration: Duration) async {
        let clock = clock
        await Task.detached { await clock.sleep(for: duration) }.value
    }

    /// The paste whose clipboard restore has not run yet: from Halo's write until its restore ran or gave up.
    private struct PendingWrite {
        var snapshot: ClipboardSnapshot?
        var written: Int
        var allowed: Bool
        var borrow: Bool
    }

    private var pending: PendingWrite?

    /// Halo is quitting (`applicationWillTerminate`; round 3, blocker 1): runs the pending paste's restore now. AppKit
    /// has already asked for the promised text during the quit (round 4), so this replaces it on the clipboard: while
    /// the clipboard still holds Halo's write it puts the
    /// earlier clipboard back, and when it cannot, borrowed text (Undo's original) is cleared; a dictation's words stay,
    /// as after any restore Halo could not make (D8). Synchronous; nil when no restore is pending.
    @discardableResult public func settlePendingRestore() -> RestoreCode? {
        guard let write = pending else { return nil }
        pending = nil
        let code = restoreIfOwned(write.snapshot, written: write.written, allowed: write.allowed)
        if write.borrow, code != .restored { clearBorrowed(written: write.written) }
        return code
    }

    /// A restore that Halo meant to make and could not: the setting stopped it, or the pasteboard refused it.
    private static func notRestored(_ code: RestoreCode) -> Bool { code == .skippedPolicy || code == .rejected }

    private func restoreIfOwned(
        _ snapshot: ClipboardSnapshot?, written: Int, allowed: Bool, previous: Int? = nil
    ) -> RestoreCode {
        guard allowed, mayReadClipboard else { return .skippedPolicy }
        guard let snapshot else { return .skippedLarge }
        if let previous, snapshot.changeCount != previous { return .skippedChanged }
        guard pasteboard.changeCount == written else { return .skippedChanged }
        return pasteboard.restore(snapshot) ? .restored : .rejected
    }

    // MARK: Pure matching

    /// The text ends exactly at the caret (or at the end of the value without a caret).
    public nonisolated static func landedAtCaret(_ state: TextState, text: String) -> Bool {
        let units = Array(state.value.utf16)
        let caret = min(state.caret ?? units.count, units.count)
        let expected = Array(text.utf16)
        return caret >= expected.count && units[(caret - expected.count)..<caret].elementsEqual(expected)
    }

    /// An AX write landed: the text ends at the caret, or the value grew by its UTF-16 length.
    public nonisolated static func writeLanded(_ state: TextState, before: TextState?, text: String) -> Bool {
        if landedAtCaret(state, text: text) { return true }
        guard let before else { return false }
        return state.value.utf16.count == before.value.utf16.count + text.utf16.count
    }

    /// A terminal paste landed: the value, without trailing white space, ends with the text.
    public nonisolated static func terminalLanded(_ state: TextState, text: String) -> Bool {
        var value = Substring(state.value)
        while let last = value.last, last.isWhitespace { value.removeLast() }
        return value.hasSuffix(text)
    }
}
