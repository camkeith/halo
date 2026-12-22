import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import HaloCore
import HaloPlatform
import Synchronization

/// A clock that moves only when a test advances it. A cancelled sleep returns at once and is no longer counted, so
/// `sleepers` is the scheduled work.
final class ManualClock: InsertionClock {
    private struct Sleeper {
        var deadline: Duration
        var continuation: CheckedContinuation<Void, Never>
    }

    private struct State {
        var now = Duration.zero
        var sleepers: [UUID: Sleeper] = [:]
        var cancelled: Set<UUID> = []
    }

    private let state = Mutex(State())

    var now: Duration { state.withLock { $0.now } }
    /// Sleeps waiting for the clock to move.
    var sleepers: Int { state.withLock { $0.sleepers.count } }

    func hasPendingSleep(dueIn delay: Duration) -> Bool {
        state.withLock { state in
            state.sleepers.values.contains { $0.deadline == state.now + delay }
        }
    }

    func sleep(for duration: Duration) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let immediate = state.withLock { state -> Bool in
                    if state.cancelled.remove(id) != nil || duration <= .zero { return true }
                    state.sleepers[id] = Sleeper(deadline: state.now + duration, continuation: continuation)
                    return false
                }
                if immediate { continuation.resume() }
            }
        } onCancel: {
            let sleeper = state.withLock { state -> Sleeper? in
                if let sleeper = state.sleepers.removeValue(forKey: id) { return sleeper }
                state.cancelled.insert(id)
                return nil
            }
            sleeper?.continuation.resume()
        }
    }

    /// Moves the clock and wakes every sleep that is due.
    func advance(by duration: Duration) {
        let due = state.withLock { state -> [Sleeper] in
            state.now += duration
            let now = state.now
            let due = state.sleepers.filter { $0.value.deadline <= now }
            for id in due.keys { state.sleepers[id] = nil }
            return Array(due.values)
        }
        for sleeper in due { sleeper.continuation.resume() }
    }
}

/// The key listener with a settable physical keyboard: `flags` is what `currentFlags()` reports.
final class FakeKeySource: KeyEventSource {
    struct Counts: Sendable, Equatable {
        var starts = 0
        var stops = 0
        var keyTapStarts = 0
        var keyTapStops = 0
    }

    let workAdmission: DictationWorkAdmission? = DictationWorkAdmission()
    let events: AsyncStream<KeyEvent>
    private let continuation: AsyncStream<KeyEvent>.Continuation
    private let physical = Mutex(CGEventFlags())
    private let counter = Mutex(Counts())
    private let refuse = Mutex(false)

    init() {
        (events, continuation) = AsyncStream.makeStream(of: KeyEvent.self)
    }

    var flags: CGEventFlags {
        get { physical.withLock { $0 } }
        set { physical.withLock { $0 = newValue } }
    }

    var counts: Counts { counter.withLock { $0 } }

    /// The next `start()` throws, like a refused tap.
    func refuseStart() { refuse.withLock { $0 = true } }

    func send(_ event: KeyEvent) {
        if case .flags(_, let flags, _) = event { workAdmission?.willDeliverModifier(flags) }
        if case .terminated = continuation.yield(event) { workAdmission?.finishHandling(event) }
    }

    func finishEvents() { continuation.finish() }

    func start() throws {
        if refuse.withLock({ $0 }) { throw KeyEventTapError.tapUnavailable }
        counter.withLock { $0.starts += 1 }
    }

    func stop() { counter.withLock { $0.stops += 1 } }
    func startKeyTap() { counter.withLock { $0.keyTapStarts += 1 } }
    func stopKeyTap() { counter.withLock { $0.keyTapStops += 1 } }
    func currentFlags() -> CGEventFlags { flags }
}

/// The session-key registration seam: what is registered, every call, and a press that fires only while registered,
/// like Carbon.
@MainActor
final class FakeHotkeys: HotkeyRegistering {
    private(set) var registered: Set<SessionHotkey> = []
    private(set) var calls: [String] = []
    var onPress: (@MainActor (SessionHotkey) -> Void)?

    func register(_ key: SessionHotkey) -> Bool {
        calls.append("register")
        registered.insert(key)
        return true
    }

    func unregister(_ key: SessionHotkey) {
        calls.append("unregister")
        registered.remove(key)
    }

    func press(_ key: SessionHotkey) {
        if registered.contains(key) { onPress?(key) }
    }
}

/// A capture whose recording yields `chunks` chunks at once and stays open until it ends. Every sample of the n-th
/// chunk yielded (from 0) is `n`, so a test can check the order. It counts every method so a test can check that none
/// ran.
@MainActor
final class FakeMicrophone: MicrophoneCapturing {
    var level = -30.0
    var meterReading = CaptureMeterReading(
        lowDBFS: -30, highDBFS: -30, gateOpened: false, gateOpen: true, digitalSilence: false)
    let events: AsyncStream<MicrophoneCaptureEvent>
    private let eventContinuation: AsyncStream<MicrophoneCaptureEvent>.Continuation
    var firstBufferHostTime: UInt64?
    var chunks = 3
    var startError: (any Error)?
    private(set) var selected: [String?] = []
    private(set) var prepares = 0
    private(set) var starts = 0
    private(set) var stops = 0
    private(set) var pauses = 0
    private(set) var recordings = 0
    /// Chunks yielded so far.
    private(set) var yielded = 0
    private(set) var running = false
    private var recording: AsyncStream<[Float]>.Continuation?

    init() {
        (events, eventContinuation) = AsyncStream.makeStream(of: MicrophoneCaptureEvent.self)
    }

    /// Every method call; zero means the capture was never touched.
    var calls: Int { selected.count + prepares + starts + stops + pauses + recordings }

    func select(deviceUID: String?) { selected.append(deviceUID) }
    func setGateOpenedHook(_ hook: (@Sendable () -> Void)?) {}
    func prepare() throws { prepares += 1 }

    func start() throws {
        if let startError { throw startError }
        starts += 1
        running = true
        if recording != nil { yieldChunks() }
    }

    func stop() {
        stops += 1
        running = false
        endRecording()
    }

    func pauseInput() {
        pauses += 1
        running = false
    }

    func beginRecording() -> AsyncStream<[Float]> {
        recordings += 1
        recording?.finish()
        let (stream, continuation) = AsyncStream.makeStream(of: [Float].self)
        recording = continuation
        yieldChunks()
        return stream
    }

    func endRecording() {
        recording?.finish()
        recording = nil
    }

    /// The host time of each `finishRecording(through:)` call, in order.
    private(set) var finishedThrough: [UInt64] = []
    /// When set, `finishRecording(through:)` waits for `releaseFinish()` before it ends the stream.
    var holdFinish = false
    private var heldFinishes: [CheckedContinuation<Void, Never>] = []

    /// Records the instant and ends the stream, at once unless `holdFinish` is set.
    func finishRecording(through hostTime: UInt64) async {
        finishedThrough.append(hostTime)
        if holdFinish { await withCheckedContinuation { heldFinishes.append($0) } }
        endRecording()
    }

    /// Lets every held finish end its stream.
    func releaseFinish() {
        holdFinish = false
        for continuation in heldFinishes { continuation.resume() }
        heldFinishes = []
    }

    func emit(_ event: MicrophoneCaptureEvent) {
        running = false
        eventContinuation.yield(event)
    }

    private func yieldChunks() {
        guard let recording else { return }
        for _ in 0..<chunks {
            recording.yield([Float](repeating: Float(yielded), count: MicrophoneCapture.chunkSize))
            yielded += 1
        }
    }
}

/// The speech service: records calls in order, answers `text(for:)` per session (in begin order, from 1), and can
/// hold every `begin` until `releaseBegin(throwing:)` and every `finish` until `releaseFinish()`.
final class FakeSpeech: Sendable {
    private struct State {
        var log: [String] = []
        var requests: [SpeechSessionRequest] = []
        var prewarmEngines: [SpeechEngineID?] = []
        var texts: [Int: String] = [:]
        var defaultText = "hello there"
        var beginError: SpeechServiceError?
        var holdFinish = false
        var waiting: [CheckedContinuation<Void, Never>] = []
        var holdBegin = false
        var beginWaiting: [CheckedContinuation<Void, Never>] = []
        var vocabularies: [BoostVocabularyRequest] = []
    }

    private let state = Mutex(State())

    var log: [String] { state.withLock { $0.log } }
    var requests: [SpeechSessionRequest] { state.withLock { $0.requests } }
    /// The preferred engine each prewarm asked for.
    var prewarmEngines: [SpeechEngineID?] { state.withLock { $0.prewarmEngines } }
    var vocabularies: [BoostVocabularyRequest] { state.withLock { $0.vocabularies } }

    func setText(_ text: String, forSession number: Int) { state.withLock { $0.texts[number] = text } }
    func setDefaultText(_ text: String) { state.withLock { $0.defaultText = text } }
    func failBegin(_ error: SpeechServiceError?) { state.withLock { $0.beginError = error } }
    func holdFinish() { state.withLock { $0.holdFinish = true } }
    func holdBegin() { state.withLock { $0.holdBegin = true } }
    var beginsWaiting: Int { state.withLock { $0.beginWaiting.count } }

    /// Lets every held `begin` continue; with `error`, they and later ones throw it.
    func releaseBegin(throwing error: SpeechServiceError? = nil) {
        let waiting = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.holdBegin = false
            if let error { state.beginError = error }
            defer { state.beginWaiting = [] }
            return state.beginWaiting
        }
        for continuation in waiting { continuation.resume() }
    }

    func releaseFinish() {
        let waiting = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.holdFinish = false
            defer { state.waiting = [] }
            return state.waiting
        }
        for continuation in waiting { continuation.resume() }
    }

    func count(_ prefix: String) -> Int { log.filter { $0.hasPrefix(prefix) }.count }

    var transcriber: DictationTranscriber {
        DictationTranscriber(
            prewarm: { language, preferred in
                self.state.withLock { state in
                    state.log.append("prewarm \(language.rawValue)")
                    state.prewarmEngines.append(preferred)
                }
            },
            begin: { request in
                await withCheckedContinuation { continuation in
                    let held = self.state.withLock { state -> Bool in
                        guard state.holdBegin else { return false }
                        state.beginWaiting.append(continuation)
                        return true
                    }
                    if !held { continuation.resume() }
                }
                try self.state.withLock { state in
                    if let error = state.beginError { throw error }
                    state.requests.append(request)
                    state.log.append("begin \(state.requests.count)")
                }
                return .ultra
            },
            append: { _, _ in },
            finish: { id in
                let number = self.number(of: id)
                self.record("finishStart \(number)")
                await withCheckedContinuation { continuation in
                    let held = self.state.withLock { state -> Bool in
                        guard state.holdFinish else { return false }
                        state.waiting.append(continuation)
                        return true
                    }
                    if !held { continuation.resume() }
                }
                let text = self.state.withLock { state in
                    state.log.append("finish \(number)")
                    return state.texts[number] ?? state.defaultText
                }
                return Transcript(
                    text: text, engine: .ultra, language: .en, mode: .batch, audioMilliseconds: 300,
                    decodeMilliseconds: 40)
            },
            cancel: { id in self.record("cancel \(self.number(of: id))") },
            setVocabulary: { request in
                self.state.withLock { state in
                    state.vocabularies.append(request)
                    let number = (state.requests.firstIndex { $0.sessionID == request.sessionID } ?? -1) + 1
                    state.log.append("vocabulary \(number)")
                }
            })
    }

    private func record(_ entry: String) { state.withLock { $0.log.append(entry) } }

    private func number(of id: UUID) -> Int {
        state.withLock { state in (state.requests.firstIndex { $0.sessionID == id } ?? -1) + 1 }
    }
}

/// The AX client for target reads (a focused element per pid) that inserts into the insertion `World`. With `hold()`
/// every read waits until `release()`, then answers the focus it saw when it was asked, like an AX call whose reply
/// is late.
final class FakeTargetAX: AccessibilityClient {
    private struct State {
        var reads: [pid_t: FocusRead] = [:]
        var held = false
        var waiting: [(CheckedContinuation<FocusRead, Never>, FocusRead)] = []
        var targetReads = 0
        var context = ContextRead.empty
        var selection: String?
        var selectionReads = 0
        var contextReads: [(token: ElementToken, window: ElementToken?, options: ContextReadOptions)] = []
        var holdsContext = false
        var waitingContext: [CheckedContinuation<Void, Never>] = []
    }

    let world: World
    private let state = Mutex(State())

    init(world: World) { self.world = world }

    func setFocus(_ read: FocusRead, pid: pid_t) { state.withLock { $0.reads[pid] = read } }
    func hold() { state.withLock { $0.held = true } }
    var targetReads: Int { state.withLock { $0.targetReads } }
    /// The focused element's selected text, for Teach Halo.
    func setSelection(_ text: String?) { state.withLock { $0.selection = text } }
    var selectionReads: Int { state.withLock { $0.selectionReads } }
    /// What the next context reads return.
    func setContext(_ read: ContextRead) { state.withLock { $0.context = read } }
    /// Every context read, with the options it asked for.
    var contextReads: [(token: ElementToken, window: ElementToken?, options: ContextReadOptions)] {
        state.withLock { $0.contextReads }
    }
    /// Context reads that asked for the caret context (add-dictation-cleanup D5, now part of the one context read).
    var caretReads: Int { state.withLock { $0.contextReads.count { $0.options.caret } } }
    /// What the next context reads answer for the caret context.
    func setCaretContext(_ context: CaretContext?) {
        state.withLock { $0.context.caret = context.map { ContextCaret(before: $0.before, after: $0.after) } }
    }

    /// Context reads wait until `releaseContext()`, like a slow AX walk.
    func holdContext() { state.withLock { $0.holdsContext = true } }
    var contextReadsWaiting: Int { state.withLock { $0.waitingContext.count } }

    func releaseContext() {
        let waiting = state.withLock { state in
            state.holdsContext = false
            defer { state.waitingContext = [] }
            return state.waitingContext
        }
        for continuation in waiting { continuation.resume() }
    }

    func release() {
        let waiting = state.withLock { state -> [(CheckedContinuation<FocusRead, Never>, FocusRead)] in
            state.held = false
            defer { state.waiting = [] }
            return state.waiting
        }
        for (continuation, read) in waiting { continuation.resume(returning: read) }
    }

    func focusedTarget(pid: pid_t) async -> FocusRead {
        await withCheckedContinuation { continuation in
            let answer = state.withLock { state -> FocusRead? in
                state.targetReads += 1
                let read = state.reads[pid] ?? .noFocusedElement
                guard state.held else { return read }
                state.waiting.append((continuation, read))
                return nil
            }
            if let answer { continuation.resume(returning: answer) }
        }
    }

    func write(_ text: String, to token: ElementToken, proceed: @escaping @Sendable () -> Bool) async -> Bool {
        await world.write(text, to: token, proceed: proceed)
    }
    func readBack(token: ElementToken) async -> TextState? { await world.readBack(token: token) }
    func readRole(pid: pid_t) async {}

    func selectedText(token: ElementToken) async -> String? {
        state.withLock { state in
            state.selectionReads += 1
            return state.selection
        }
    }

    /// Returns the set context with only the requested fields, as the live walker does.
    func contextRead(token: ElementToken, window: ElementToken?, options: ContextReadOptions) async -> ContextRead {
        await withCheckedContinuation { continuation in
            let held = state.withLock { state in
                state.contextReads.append((token, window, options))
                if state.holdsContext { state.waitingContext.append(continuation) }
                return state.holdsContext
            }
            if !held { continuation.resume() }
        }
        return state.withLock { state in
            let read = state.context
            return ContextRead(
                caret: options.caret ? read.caret : nil, around: options.around ? read.around : nil,
                aroundCaret: options.around ? read.aroundCaret : nil,
                windowTitle: options.screenNames ? read.windowTitle : nil, thread: options.thread ? read.thread : [],
                fieldRegion: options.learn ? read.fieldRegion : nil)
        }
    }
}

/// A focused element: a native text area, a web text field, a password field or a button.
func focus(_ kind: AppClass, token: UInt64 = 1, window: UInt64 = 100, secure: Bool = false, text: Bool = true)
    -> FocusRead
{
    .focused(
        FocusedElement(
            token: ElementToken(rawValue: token), window: ElementToken(rawValue: window),
            role: text ? (kind == .native ? "AXTextArea" : "AXTextField") : "AXButton",
            subrole: secure ? "AXSecureTextField" : nil,
            selectedTextSettable: kind == .native, hasWebAreaAncestor: kind == .web))
}

/// Collects one subscriber's signals.
@MainActor
final class SignalLog {
    private(set) var signals: [DictationSignal] = []
    private var task: Task<Void, Never>?

    init(_ stream: AsyncStream<DictationSignal>) {
        task = Task { [weak self] in
            for await signal in stream { self?.signals.append(signal) }
        }
    }

    var keyDowns: [UUID] {
        signals.compactMap { if case .keyDown(let id, _) = $0 { id } else { nil } }
    }

    var settled: [(id: UUID, outcome: DictationOutcome)] {
        signals.compactMap { if case .settled(let id, let outcome, _, _, _) = $0 { (id, outcome) } else { nil } }
    }

    /// Each settled signal's cleanup model id.
    var cleanupModels: [String?] {
        signals.compactMap { if case .settled(_, _, _, _, let model) = $0 { .some(model) } else { nil } }
    }
}

/// Polls `condition` every 2 ms until it holds or `limit` (5 s by default) passes; the clocks the controller and
/// inserter use are fakes.
@MainActor func eventually(limit: Duration = .seconds(5), _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + waitLimit(limit)
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(2))
    }
    return condition()
}

/// One controller over fakes for every seam (add-dictation design.md D17).
@MainActor
final class DictationRig {
    static let notes = FrontmostApp(pid: 501, bundleID: "com.apple.Notes", name: "Notes", bundleURL: nil)
    static let mail = FrontmostApp(pid: 502, bundleID: "com.apple.mail", name: "Mail", bundleURL: nil)
    /// Halo itself, whose text views take the words on the main actor (`OwnWindowText`).
    static let halo = FrontmostApp(pid: 500, bundleID: "io.github.camkeith.halo", name: "Halo", bundleURL: nil)
    static let pauseChord = SessionHotkey(keyCode: UInt32(kVK_Space), carbonModifiers: UInt32(controlKey | shiftKey))
    static let builtIn = InputDevice(name: "MacBook Pro Microphone", uid: "BuiltIn", transport: .builtIn)
    static let usb = InputDevice(name: "Desk Mic", uid: "USB-1", transport: .wired)

    let suiteName = "io.github.camkeith.halo.tests.controller.\(UUID().uuidString)"
    let settings: DictationSettings
    let cleanupSettings: CleanupSettings
    /// Answers `modelNotReady` (like `DictationCleaner.passThrough`) until a test tells it otherwise.
    let cleanup = FakeCleaner()
    var lowPower = false
    let clock = ManualClock()
    let source = FakeKeySource()
    let hotkeys = FakeHotkeys()
    let microphone = FakeMicrophone()
    let speech = FakeSpeech()
    let world = World()
    let ax: FakeTargetAX
    let snapshotter: FakeSnapshotter
    let pasteboard: FakePasteboard
    let personalization: PersonalizationSettings
    /// The glossary and snippets the controller copies at key-down.
    var appGlossary = AppGlossary.empty
    var snippetSet = SnippetSet.empty
    /// The clipboard text a `{clipboard}` snippet reads.
    var clipboardText: String?
    /// What the controller reported learning from the same field.
    var learnedPairs: [(id: UUID, pairs: [LearnedPair])] = []
    var announcements: [String] = []
    /// The announcer's cached output route and VoiceOver flag, and the tones it played.
    var headphones = true
    var voiceOver = false
    private(set) var tones = 0
    var scope = ControlScope.full
    /// Whether the frontmost app is trusted for Halo (the per-target check the context read needs).
    var trusted = true
    var microphoneAccess = MicrophoneAccess.granted
    var frontmost: FrontmostApp? = DictationRig.notes
    /// Halo's focused text view while `frontmost` is `halo`.
    var ownTextView: NSTextView?
    /// Takes Halo's focus after `reads` more focus reads.
    var nextOwnTextView: (reads: Int, view: NSTextView)?
    var active = false
    /// Key events the controller has handled (it asks whether Halo is active once per event).
    private(set) var handledEvents = 0
    var inputs = InputEnvironment(defaultInput: DictationRig.builtIn, devices: [builtIn, usb], lidClosed: false)
    private var tick: UInt64 = 1_000_000
    /// Reads of the control scope by the controller and the inserter.
    private(set) var scopeReads = 0
    private(set) var inserter: TextInserter!
    private(set) var controller: DictationController!

    init(
        timebase: MachTimebase = MachTimebase(numer: 1, denom: 1), history: DictationHistorySink = .none,
        preferredEngine: (@MainActor () -> SpeechEngineID?)? = nil,
        termsAccepted: @escaping @MainActor () -> Bool = { true }
    ) {
        settings = DictationSettings(defaults: UserDefaults(suiteName: suiteName)!, globe: { .doNothing })
        personalization = PersonalizationSettings(defaults: UserDefaults(suiteName: suiteName)!)
        cleanupSettings = CleanupSettings(defaults: UserDefaults(suiteName: suiteName)!)
        ax = FakeTargetAX(world: world)
        snapshotter = FakeSnapshotter(world: world)
        pasteboard = FakePasteboard(world: world)
        ax.setFocus(focus(.native), pid: Self.notes.pid)
        ax.setFocus(focus(.native, token: 7, window: 200), pid: Self.mail.pid)
        // Weak captures: a controller task can run after its test returned and freed the rig.
        inserter = TextInserter(
            accessibility: ax, pasteboard: pasteboard, snapshotter: snapshotter,
            poster: world.makePoster(), clock: world.clock, scope: { [weak self] in self?.readScope() ?? .notGranted },
            trusted: { _ in true }, pasteKey: { 9 }, inputMode: { false },
            osVersion: OperatingSystemVersion(majorVersion: 26, minorVersion: 1, patchVersion: 0),
            ownWindow: OwnWindowText(pid: Self.halo.pid) { [weak self] in self?.readOwnTextView() })
        controller = DictationController(
            .init(
                source: source,
                hotkeys: { [hotkeys] onPress in
                    hotkeys.onPress = onPress
                    return hotkeys
                },
                shortcuts: .fixed(chords: [.pauseDictation: Self.pauseChord]),
                settings: settings,
                capture: microphone,
                microphoneAccess: { [weak self] in self?.microphoneAccess ?? .denied },
                inputs: { [weak self] in
                    self?.inputs ?? InputEnvironment(defaultInput: nil, devices: [], lidClosed: false)
                },
                transcriber: speech.transcriber,
                cleaner: cleanup.cleaner,
                cleanupSettings: cleanupSettings,
                lowPower: { [weak self] in self?.lowPower ?? false },
                inserter: inserter,
                accessibility: ax,
                scope: { [weak self] in self?.readScope() ?? .notGranted },
                trusted: { [weak self] _ in self?.trusted ?? false },
                // Weak: a session's tasks can outlive a test that already has its answer.
                frontmost: { [weak self] in self?.frontmost },
                isActive: { [weak self] in
                    guard let self else { return false }
                    handledEvents += 1
                    return active
                },
                voiceOverRunning: { false },
                announcer: DictationAnnouncer(
                    post: { [weak self] in self?.announcements.append($0.text) },
                    playTone: { [weak self] in self?.tones += 1 },
                    isVoiceOverEnabled: { [weak self] in self?.voiceOver ?? false },
                    isHeadphones: { [weak self] in MainActor.assumeIsolated { self?.headphones ?? false } },
                    setting: { [settings] in settings.announceListening },
                    language: { [settings] in settings.shownLanguage },
                    clock: clock),
                clock: clock,
                timebase: timebase,
                history: history,
                preferredEngine: preferredEngine,
                personalization: personalization,
                commonWords: SpellCheckerCommonWords(
                    lookup: SpellLookup(
                        languages: { ["en"] }, isCorrect: { word, _ in Self.commonWords.contains(word) })),
                glossary: { [weak self] in self?.appGlossary ?? .empty },
                snippets: { [weak self] in self?.snippetSet ?? .empty },
                snippetClipboard: { [weak self] in self?.clipboardText },
                learned: { [weak self] id, pairs in self?.learnedPairs.append((id, pairs)) },
                termsAccepted: termsAccepted))
    }

    /// The words the fake spell checker knows; every other word is a name.
    static let commonWords: Set<String> = [
        "thanks", "sounds", "good", "hello", "there", "send", "it", "to", "the", "line", "one", "two", "re", "plan",
        "my", "sig", "ask", "about",
    ]

    isolated deinit {
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
    }

    var state: DictationState { controller.state }

    private func readScope() -> ControlScope {
        scopeReads += 1
        return scope
    }

    private func readOwnTextView() -> NSTextView? {
        if let next = nextOwnTextView {
            if next.reads == 0 { ownTextView = next.view }
            nextOwnTextView = next.reads == 0 ? nil : (next.reads - 1, next.view)
        }
        return ownTextView
    }

    /// The machine ticks of the next key event.
    var nextTick: UInt64 { tick + 1_000 }

    /// Time passes for the controller's clock and for the key events after it, whose ticks are nanoseconds here.
    func advance(_ duration: Duration) {
        tick += UInt64(duration / .nanoseconds(1))
        clock.advance(by: duration)
    }

    // MARK: Keys

    func fnDown() { key(down: true, code: 63, bits: .maskSecondaryFn) }
    func fnUp() { key(down: false, code: 63, bits: .maskSecondaryFn) }
    func rightCommandDown() {
        key(down: true, code: 54, bits: CGEventFlags(rawValue: 0x10 | CGEventFlags.maskCommand.rawValue))
    }

    /// Left Control and left Option with their device bits.
    private static let controlBits = CGEventFlags(rawValue: CGEventFlags.maskControl.rawValue | 0x1)
    private static let optionBits = CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x20)

    /// Left Control, then left Option.
    func controlOptionDown() {
        key(down: true, code: CGKeyCode(kVK_Control), bits: Self.controlBits)
        key(down: true, code: CGKeyCode(kVK_Option), bits: Self.optionBits)
    }

    /// Option released first, then Control.
    func controlOptionUp() {
        key(down: false, code: CGKeyCode(kVK_Option), bits: Self.optionBits)
        key(down: false, code: CGKeyCode(kVK_Control), bits: Self.controlBits)
    }

    func controlDown() { key(down: true, code: CGKeyCode(kVK_Control), bits: Self.controlBits) }
    func controlUp() { key(down: false, code: CGKeyCode(kVK_Control), bits: Self.controlBits) }

    func otherKey(_ code: CGKeyCode = CGKeyCode(kVK_LeftArrow)) {
        tick += 1_000
        source.send(.keyDown(keyCode: code, flags: source.flags, isRepeat: false, machTime: tick))
    }

    func escape() { hotkeys.press(.escape) }
    func pause() { hotkeys.press(Self.pauseChord) }

    private func key(down: Bool, code: CGKeyCode, bits: CGEventFlags) {
        tick += 1_000
        source.flags =
            down ? source.flags.union(bits) : CGEventFlags(rawValue: source.flags.rawValue & ~bits.rawValue)
        source.send(.flags(keyCode: code, flags: source.flags, machTime: tick))
    }

    // MARK: Waits

    func waitFor(_ condition: (DictationState) -> Bool) async -> Bool {
        await eventually { condition(controller.state) }
    }

    func waitForListening() async -> Bool {
        await waitFor { if case .listening = $0 { true } else { false } }
    }

    func waitForPaused() async -> Bool {
        await waitFor { if case .paused = $0 { true } else { false } }
    }

    func waitForIdle() async -> Bool { await waitFor { $0 == .idle } }

    /// Waits until the controller has handled `count` key events in all.
    func waitForHandled(_ count: Int) async -> Bool { await eventually { handledEvents >= count } }
}
