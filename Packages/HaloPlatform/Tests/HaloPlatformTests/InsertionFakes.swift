import Carbon.HIToolbox
import CoreGraphics
import Dispatch
import Foundation
import HaloCore
import HaloPlatform
import Synchronization

/// A clock that advances at once by every sleep, so waits take no real time.
final class FakeClock: InsertionClock {
    private let time = Mutex(Duration.zero)

    var now: Duration { time.withLock { $0 } }

    func sleep(for duration: Duration) async {
        time.withLock { $0 += duration }
        await Task.yield()
    }
}

/// What the clipboard holds in the fake world.
enum Clip: Sendable, Equatable {
    case user
    case promise(String)
    case plain(String)
    case userCopy
    case restored
    /// Emptied: a restore of no items, or one the pasteboard refused after it cleared.
    case cleared
}

/// How the fake target reacts to an AX write or to keyed text.
enum Landing: Sendable {
    /// The text appears at the caret.
    case lands
    /// Nothing changes.
    case ignores
    /// Something else appears.
    case wrong
    /// A slow app: the text appears at the caret only at the first read this long after the chord.
    case late(Duration)
}

/// One posted event as the fake target saw it.
struct Posted: Sendable, Equatable {
    var down: Bool
    var keyCode: Int64
    var flags: UInt64
    var marker: Int64
    var unicode: [UInt16]
    var pid: pid_t
}

/// The fake target app, its text element, the clipboard and the keyboard, shared by the fake
/// AX client, the fake pasteboard writer and the live `KeyPoster`'s injected flags and sink.
/// The target applies a chord or typed text at its first read-back after the events arrive.
final class World: AccessibilityClient {
    struct State {
        var value = TextState(value: "Hi ", caret: 3)
        var readable = true
        var writeLanding = Landing.lands
        var keyLanding = Landing.lands
        var axWrites = 0
        /// AX read-backs of the element, to see that a cancelled insertion does not poll faster.
        var readBacks = 0
        var clip = Clip.user
        var changeCount = 10
        var served = false
        var restores = 0
        var restoredAt: Duration?
        var events: [Posted] = []
        var applied = 0
        var targetGot: Clip?
        var targetReadAt: Duration?
        var restoresWhenTargetRead: Int?
        var chordAt: Duration?
        /// The first typed key, for a typed insertion that lands `.late`.
        var typedAt: Duration?
        var copyAtFirstRead = false
        var heldPolls = 0
        var flagCalls = 0
        var flagCallsAtFirstPost: Int?
        var onModifierPoll: (@Sendable () -> Void)?
        /// Keyed text a `late` target has not shown yet.
        var latePending: String?
        /// UTF-16 units selected right before the caret: what a Delete key removes.
        var selected = 0
        /// A Delete a `late` target has not shown yet.
        var lateDelete = false
    }

    private struct WriteHold: Sendable {
        var held = false
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    let clock = FakeClock()
    let state = Mutex(State())
    private let writeHold = Mutex(WriteHold())

    func update<T: Sendable>(_ body: (inout State) -> T) -> T { state.withLock { body(&$0) } }
    var snapshot: State { state.withLock { $0 } }

    /// The live poster with this world's keyboard: modifiers held for `heldPolls` polls, and
    /// events recorded instead of posted.
    func makePoster() -> KeyPoster {
        KeyPoster(
            flags: { [self] in
                let poll = state.withLock { $0.onModifierPoll }
                poll?()
                return update { state in
                    state.flagCalls += 1
                    return state.flagCalls <= state.heldPolls ? .maskAlternate : []
                }
            },
            post: { [self] event, pid in
                let posted = Posted(
                    // Command is a modifier key: its events are `flagsChanged`, down while its flag is set.
                    down: event.type == .keyDown || (event.type == .flagsChanged && event.flags.contains(.maskCommand)),
                    keyCode: event.getIntegerValueField(.keyboardEventKeycode),
                    flags: event.flags.rawValue,
                    marker: event.getIntegerValueField(.eventSourceUserData),
                    unicode: Self.unicode(of: event),
                    pid: pid)
                let now = clock.now
                update { state in
                    if state.flagCallsAtFirstPost == nil { state.flagCallsAtFirstPost = state.flagCalls }
                    if posted.down, posted.keyCode == 9 || posted.keyCode == 51 { state.chordAt = now }
                    if posted.down, posted.keyCode == 0, state.typedAt == nil { state.typedAt = now }
                    state.events.append(posted)
                }
            })
    }

    private static func unicode(of event: CGEvent) -> [UInt16] {
        var length = 0
        var buffer = [UniChar](repeating: 0, count: 32)
        event.keyboardGetUnicodeString(
            maxStringLength: buffer.count, actualStringLength: &length, unicodeString: &buffer)
        return Array(buffer.prefix(length))
    }

    // MARK: AccessibilityClient

    func focusedTarget(pid: pid_t) async -> FocusRead { .unreadable }

    /// The next `write` waits until `releaseWrites()`, so a test can cancel while the call is awaited.
    func holdWrites() { writeHold.withLock { $0.held = true } }
    var writesWaiting: Int { writeHold.withLock { $0.waiting.count } }

    func releaseWrites() {
        let waiting = writeHold.withLock { hold -> [CheckedContinuation<Void, Never>] in
            hold.held = false
            defer { hold.waiting = [] }
            return hold.waiting
        }
        for continuation in waiting { continuation.resume() }
    }

    func setModifierPoll(_ poll: (@Sendable () -> Void)?) { state.withLock { $0.onModifierPoll = poll } }

    func write(_ text: String, to token: ElementToken, proceed: @escaping @Sendable () -> Bool) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let held = writeHold.withLock { hold -> Bool in
                guard hold.held else { return false }
                hold.waiting.append(continuation)
                return true
            }
            if !held { continuation.resume() }
        }
        guard proceed() else { return false }
        update { state in
            state.axWrites += 1
            switch state.writeLanding {
            case .lands: Self.insert(text, into: &state.value)
            case .ignores, .late: break
            case .wrong: Self.insert("zz", into: &state.value)
            }
        }
        return true
    }

    func readBack(token: ElementToken) async -> TextState? {
        let now = clock.now
        return update { state in
            state.readBacks += 1
            applyEvents(&state, now: now)
            if state.copyAtFirstRead, state.events.contains(where: { $0.keyCode == 9 }) {
                state.copyAtFirstRead = false
                state.clip = .userCopy
                state.changeCount += 1
            }
            return state.readable ? state.value : nil
        }
    }

    func readRole(pid: pid_t) async {}
    func contextRead(token: ElementToken, window: ElementToken?, options: ContextReadOptions) async -> ContextRead {
        .empty
    }
    func selectedText(token: ElementToken) async -> String? { nil }
    /// The units right before the caret that `selected` counts.
    func selection(token: ElementToken) async -> SelectionRead? {
        let state = snapshot
        guard state.readable, let caret = state.value.caret, caret >= state.selected else { return nil }
        let units = Array(state.value.value.utf16)[(caret - state.selected)..<caret]
        return SelectionRead(
            text: String(decoding: units, as: UTF16.self), range: (caret - state.selected)..<caret, bounds: nil)
    }

    private func applyEvents(_ state: inout State, now: Duration) {
        if case .late(let delay) = state.keyLanding, let text = state.latePending,
            let chord = state.chordAt ?? state.typedAt, now - chord >= delay
        {
            state.latePending = nil
            Self.insert(text, into: &state.value)
        }
        if case .late(let delay) = state.keyLanding, state.lateDelete, let key = state.chordAt, now - key >= delay {
            state.lateDelete = false
            Self.deleteSelection(&state)
        }
        let pending = state.events.dropFirst(state.applied)
        guard !pending.isEmpty else { return }
        state.applied = state.events.count
        if pending.contains(where: { $0.down && $0.keyCode == 51 && $0.flags == 0 }) {
            switch state.keyLanding {
            case .lands: Self.deleteSelection(&state)
            case .ignores: break
            case .wrong: Self.insert("zz", into: &state.value)
            case .late: state.lateDelete = true
            }
            return
        }
        var text = ""
        if pending.contains(where: { $0.down && $0.keyCode == 9 && $0.flags == CGEventFlags.maskCommand.rawValue }) {
            state.targetGot = state.clip
            state.targetReadAt = now
            state.restoresWhenTargetRead = state.restores
            if case .promise(let promised) = state.clip {
                state.served = true
                text = promised
            }
        }
        for event in pending where event.down && event.keyCode == 0 {
            text += String(decoding: event.unicode, as: UTF16.self)
        }
        switch state.keyLanding {
        case .lands: Self.insert(text, into: &state.value)
        case .ignores: break
        case .wrong: Self.insert("zz", into: &state.value)
        case .late: state.latePending = text
        }
    }

    private static func deleteSelection(_ state: inout State) {
        var units = Array(state.value.value.utf16)
        let caret = state.value.caret ?? units.count
        units.removeSubrange((caret - state.selected)..<caret)
        state.value = TextState(value: String(decoding: units, as: UTF16.self), caret: caret - state.selected)
        state.selected = 0
    }

    private static func insert(_ text: String, into value: inout TextState) {
        var units = Array(value.value.utf16)
        let caret = value.caret ?? units.count
        units.insert(contentsOf: text.utf16, at: caret)
        value = TextState(value: String(decoding: units, as: UTF16.self), caret: caret + text.utf16.count)
    }
}

/// The pasteboard writer over the world's clipboard.
@MainActor
final class FakePasteboard: PasteboardWriting {
    let world: World
    var accessBehavior: PasteboardAccess = .default
    var rejectsPlainWrites = false
    /// The pasteboard clears, then refuses the restored items.
    var rejectsRestore = false

    init(world: World) { self.world = world }

    var changeCount: Int { world.snapshot.changeCount }
    var promiseServed: Bool { world.snapshot.served }

    func writePromise(_ text: String) -> PasteboardWriteResult { .written(changeCount: write(.promise(text))) }

    func writePlain(_ text: String, markers: Bool, dictated: Bool) -> PasteboardWriteResult {
        if rejectsPlainWrites { return .rejected(previous: changeCount, prepared: nil) }
        return .written(changeCount: write(.plain(text)))
    }

    func restore(_ snapshot: ClipboardSnapshot) -> Bool {
        let now = world.clock.now
        let rejects = rejectsRestore
        world.update { state in
            state.restores += 1
            state.restoredAt = now
            state.clip = snapshot.items.isEmpty || rejects ? .cleared : .restored
            state.changeCount += 1
        }
        return !rejects
    }

    private func write(_ clip: Clip) -> Int {
        world.update { state in
            state.clip = clip
            state.served = false
            state.changeCount += 1
            return state.changeCount
        }
    }
}

/// A snapshotter that finishes at once with the world's clipboard, is over the limit, or
/// blocks its own queue until `release()` (a clipboard owner that takes 5 s).
final class FakeSnapshotter: ClipboardSnapshotting {
    enum Mode: Sendable { case instant, tooLarge, slow }

    let world: World
    let mode: Mode
    private let starts = Mutex(0)
    private let gate = DispatchSemaphore(value: 0)
    private let released = Mutex(false)
    private let queue = DispatchQueue(label: "fake.snapshotter")

    init(world: World, mode: Mode = .instant) {
        self.world = world
        self.mode = mode
    }

    var startCount: Int { starts.withLock { $0 } }

    func release() { gate.signal() }

    /// A slow read is still blocking its queue.
    var isBlocked: Bool { mode == .slow && !released.withLock { $0 } }

    func start() -> PendingSnapshot {
        starts.withLock { $0 += 1 }
        let pending = PendingSnapshot()
        switch mode {
        case .instant:
            let count = world.snapshot.changeCount
            pending.finish(
                ClipboardSnapshot(
                    changeCount: count, items: [[.init(type: "public.utf8-plain-text", data: Data("user".utf8))]]))
        case .tooLarge:
            pending.finish(nil)
        case .slow:
            queue.async { [self] in
                _ = gate.wait(timeout: .now() + waitLimit(.seconds(5)) / .seconds(1))
                released.withLock { $0 = true }
                pending.finish(ClipboardSnapshot(changeCount: 0, items: []))
            }
        }
        return pending
    }
}

/// A target of `appClass` with a focused element (token 1, window 2).
func fakeTarget(
    _ appClass: AppClass, secure: Bool = false, pid: pid_t = 4242, bundleID: String = "com.example.notes",
    name: String = "Notes"
) -> InsertionTarget {
    InsertionTarget(
        app: FrontmostApp(pid: pid, bundleID: bundleID, name: name, bundleURL: nil),
        appClass: appClass,
        focus: .focused(
            FocusedElement(
                token: ElementToken(rawValue: 1), window: ElementToken(rawValue: 2),
                role: appClass == .native ? "AXTextArea" : "AXTextField",
                subrole: secure ? "AXSecureTextField" : nil,
                selectedTextSettable: appClass == .native,
                hasWebAreaAncestor: appClass == .web)))
}
