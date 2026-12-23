import AppKit
import CoreGraphics
import Foundation
import HaloCore
import Observation
import Synchronization
import os

/// Whether any key event arrived while Halo was not the active app since the listener started (add-dictation
/// design.md D3 "Delivery evidence"). Settings and onboarding's Any app step use it to tell when macOS delivers no
/// keys at all.
public enum BackgroundDelivery: Sendable, Equatable {
    case unknown
    case seen
}

/// The key listener's own state (D13): Diagnostics and Settings show a failure while the permission reads granted.
public enum ListenerState: Sendable, Equatable {
    case off
    case listening
    /// Creating the modifier tap failed.
    case failed
}

/// `mach_timebase_info` as a value: ticks times `numer` over `denom` is nanoseconds (125/3 on Apple silicon).
public struct MachTimebase: Sendable, Equatable {
    public var numer: UInt32
    public var denom: UInt32

    public init(numer: UInt32, denom: UInt32) {
        self.numer = numer
        self.denom = denom
    }

    /// This Mac's timebase.
    public static var live: MachTimebase {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return MachTimebase(numer: info.numer, denom: info.denom)
    }

    public func nanoseconds(_ ticks: UInt64) -> UInt64 {
        let numer = UInt64(numer)
        let denom = UInt64(max(denom, 1))
        return ticks / denom * numer + ticks % denom * numer / denom
    }

    /// Milliseconds from `start` to `end` (both mach ticks), rounded; 0 when `end` is not after `start`.
    public func milliseconds(from start: UInt64, to end: UInt64) -> Int {
        guard end > start else { return 0 }
        return Int((Double(nanoseconds(end - start)) / 1_000_000).rounded())
    }
}

/// The inputs the microphone resolution reads (D6).
public struct InputEnvironment: Sendable, Equatable {
    public var defaultInput: InputDevice?
    public var devices: [InputDevice]
    public var lidClosed: Bool

    public init(defaultInput: InputDevice?, devices: [InputDevice], lidClosed: Bool) {
        self.defaultInput = defaultInput
        self.devices = devices
        self.lidClosed = lidClosed
    }

    /// The default input, every input device and the lid, read from CoreAudio and the IORegistry.
    public static func current() -> InputEnvironment {
        InputEnvironment(
            defaultInput: InputDevice.current(), devices: InputDevice.all(), lidClosed: ClamshellState.read() == .closed
        )
    }
}

/// One dictation from key-down to the result (add-dictation design.md D3, D5, D6, D7, D9, D10, D11, D15): it maps
/// key events through `KeyMapper` into `DictationMachine`, keeps the session-only keys registered exactly while
/// they apply, runs capture, the speech session and the insertion queue, and publishes one observable `state` and a
/// `signals()` stream. Every seam is injected, so the whole pipeline runs with fakes in tests.
///
/// Main actor. It never blocks: AX, the clipboard snapshot, key posting and the speech service are awaited on their
/// own executors. Transcript text lives only in memory (the speech client, `lastTranscript`, the pasteboard item)
/// and never reaches a log line.
@MainActor @Observable public final class DictationController {
    /// Everything the controller drives. The app passes the live pieces; tests pass fakes.
    public struct Dependencies {
        public var source: any KeyEventSource
        /// Makes the session-key registrar's seam with the press handler (live: `CarbonSessionHotkeys`).
        public var hotkeys: @MainActor (@escaping @MainActor (SessionHotkey) -> Void) -> any HotkeyRegistering
        public var shortcuts: ShortcutLookup
        public var settings: DictationSettings
        public var capture: any MicrophoneCapturing
        public var microphoneAccess: @MainActor () -> MicrophoneAccess
        public var inputs: @MainActor () -> InputEnvironment
        public var transcriber: DictationTranscriber
        /// The speech service's model host (add-dictation-cleanup D9); `.passThrough` where cleanup is not used.
        public var cleaner: DictationCleaner
        public var cleanupSettings: CleanupSettings
        /// Low Power Mode is on (`ProcessInfo.isLowPowerModeEnabled`); cleanup then takes the rules.
        public var lowPower: @MainActor () -> Bool
        public var inserter: TextInserter
        public var accessibility: any AccessibilityClient
        public var scope: @MainActor () -> ControlScope
        public var trusted: @MainActor (String) -> Bool
        public var frontmost: @MainActor () -> FrontmostApp?
        /// Halo is the active app (for `backgroundDelivery`).
        public var isActive: @MainActor () -> Bool
        public var voiceOverRunning: @MainActor () -> Bool
        /// The one poster of capture announcements (improve-notch-island D18).
        public var announcer: DictationAnnouncer
        /// Timers, the outcome display and the cleanup deadline (add-dictation-cleanup D9).
        public var clock: any InsertionClock
        public var timebase: MachTimebase
        /// The hand-off to dictation history (add-dictation-history D3).
        public var history: DictationHistorySink
        /// The engine prewarm and each session ask for: the stored pin, or the app's route-around past a model that
        /// failed its self-test (add-model-self-test D9).
        public var preferredEngine: @MainActor () -> SpeechEngineID?
        /// Use names on screen and Learn from my corrections (add-personalization D16).
        public var personalization: PersonalizationSettings
        /// The common-word answers snap and screen names use (D5).
        public var commonWords: SpellCheckerCommonWords
        /// The app glossary as last published, with its term words' answers; copied at key-down (D3).
        public var glossary: @MainActor () -> AppGlossary
        /// The snippets as last published; copied at key-down (D14).
        public var snippets: @MainActor () -> SnippetSet
        /// The clipboard's plain text for a snippet's `{clipboard}`, nil when the clipboard policy skips the read or
        /// the item is concealed or transient (D14).
        public var snippetClipboard: @MainActor () -> String?
        /// Pairs learned from the same field at the next dictation, for the store to record (D12).
        public var learned: @MainActor (UUID, [LearnedPair]) -> Void
        /// False until the current terms are accepted. The app passes the preferences record. Tests and the G0
        /// runner leave the default, which allows a session (update-legal-terms OD-15).
        public var termsAccepted: @MainActor () -> Bool

        public init(
            source: any KeyEventSource,
            hotkeys: @escaping @MainActor (@escaping @MainActor (SessionHotkey) -> Void) -> any HotkeyRegistering,
            shortcuts: ShortcutLookup,
            settings: DictationSettings,
            capture: any MicrophoneCapturing,
            microphoneAccess: @escaping @MainActor () -> MicrophoneAccess,
            inputs: @escaping @MainActor () -> InputEnvironment,
            transcriber: DictationTranscriber,
            cleaner: DictationCleaner,
            cleanupSettings: CleanupSettings,
            lowPower: @escaping @MainActor () -> Bool,
            inserter: TextInserter,
            accessibility: any AccessibilityClient,
            scope: @escaping @MainActor () -> ControlScope,
            trusted: @escaping @MainActor (String) -> Bool,
            frontmost: @escaping @MainActor () -> FrontmostApp?,
            isActive: @escaping @MainActor () -> Bool,
            voiceOverRunning: @escaping @MainActor () -> Bool,
            announcer: DictationAnnouncer,
            clock: any InsertionClock,
            timebase: MachTimebase = .live,
            history: DictationHistorySink = .none,
            preferredEngine: (@MainActor () -> SpeechEngineID?)? = nil,
            personalization: PersonalizationSettings,
            commonWords: SpellCheckerCommonWords,
            glossary: @escaping @MainActor () -> AppGlossary = { .empty },
            snippets: @escaping @MainActor () -> SnippetSet = { .empty },
            snippetClipboard: @escaping @MainActor () -> String? = { nil },
            learned: @escaping @MainActor (UUID, [LearnedPair]) -> Void = { _, _ in },
            termsAccepted: @escaping @MainActor () -> Bool = { true }
        ) {
            self.source = source
            self.hotkeys = hotkeys
            self.shortcuts = shortcuts
            self.settings = settings
            self.capture = capture
            self.microphoneAccess = microphoneAccess
            self.inputs = inputs
            self.transcriber = transcriber
            self.cleaner = cleaner
            self.cleanupSettings = cleanupSettings
            self.lowPower = lowPower
            self.inserter = inserter
            self.accessibility = accessibility
            self.scope = scope
            self.trusted = trusted
            self.frontmost = frontmost
            self.isActive = isActive
            self.voiceOverRunning = voiceOverRunning
            self.announcer = announcer
            self.clock = clock
            self.timebase = timebase
            self.history = history
            self.preferredEngine = preferredEngine ?? { settings.speechPin }
            self.personalization = personalization
            self.commonWords = commonWords
            self.glossary = glossary
            self.snippets = snippets
            self.snippetClipboard = snippetClipboard
            self.learned = learned
            self.termsAccepted = termsAccepted
        }
    }

    /// How long the last insertion is remembered for learning from the same field (add-personalization D12).
    public static let learnWindow: Duration = .seconds(600)
    /// The UTF-16 units of text kept on each side of an insertion to find it again.
    static let anchorLength = 40

    /// Browsers whose own text fields (address and search bars, outside any web page) the context read skips, so
    /// it never reads a page address (add-personalization D8).
    public static let browserBundleIDs: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.google.Chrome", "com.google.Chrome.beta",
        "com.google.Chrome.canary", "company.thebrowser.Browser", "org.mozilla.firefox",
        "org.mozilla.firefoxdeveloperedition",
        "com.microsoft.edgemac", "com.brave.Browser", "com.operasoftware.Opera", "com.vivaldi.Vivaldi",
        "com.kagi.kagimacOS", "app.zen-browser.zen", "com.duckduckgo.macos.browser",
    ]

    /// The messaging apps whose conversation the context read walks for names (add-personalization D8).
    public static let threadApps: Set<String> = [
        "com.apple.mail", "com.apple.MobileSMS", "com.tinyspeck.slackmacgap", "com.microsoft.teams2",
    ]

    /// How long an inserted or failed outcome stays the state before `idle` (D10).
    public static let outcomeDisplay: Duration = .milliseconds(1_500)
    /// The listening push-to-talk session's flags check (D3 "Reconcile").
    public static let reconcileInterval: Duration = .milliseconds(250)

    // MARK: Published

    /// The one observable dictation state (D10).
    public private(set) var state = DictationState.idle
    /// How the last session ended or a Paste Last write was rejected (by the clipboard, or by a quit that was then
    /// cancelled). Remains readable after `state` returns to idle.
    public private(set) var lastOutcome: DictationOutcome?
    @ObservationIgnored public private(set) var lastOutcomeSessionID: UUID?
    /// When `lastOutcome` was set.
    public private(set) var lastOutcomeDate: Date?
    /// Identifies the latest rejected clipboard write, including repeated Paste Last attempts, and the latest Paste
    /// Last a quit kept from writing, once the quit was cancelled (no session settles either, so the App posts their
    /// notice from this).
    public private(set) var pasteboardRejectionID: UUID?
    /// The most recent transcript (D9); in memory only.
    public private(set) var lastTranscript: LastTranscript?
    /// Display eligibility follows the buffered transcript, not a subsequent session's outcome.
    public enum TranscriptDisposition: Equatable, Sendable { case pending, available, passwordField }
    public private(set) var lastTranscriptDisposition: TranscriptDisposition = .pending
    /// The target read at the current or last session's key-down (add-notch-island D3 input 4).
    public private(set) var target: InsertionTarget?
    public private(set) var backgroundDelivery = BackgroundDelivery.unknown
    public private(set) var listener = ListenerState.off
    /// The last session's key-down to first audio, in milliseconds (D6).
    public private(set) var keyToAudioMilliseconds: Int?
    /// The personalization counts of the last `dictation done` line (add-personalization D18).
    public private(set) var lastPersonalization: PersonalizationCounts?
    /// While true (onboarding's Try it is visible, D12) key events, session keys and shortcuts are ignored and no
    /// session key is registered; the tap stays alive.
    public var suspended = false {
        didSet { if suspended != oldValue { afterTransition() } }
    }

    /// The capture's smoothed level in dBFS, for a display link; not observable at display rate (D10).
    public var level: Double { capture.level }

    /// The session-key chords registered right now, which onboarding's conflict probe skips
    /// (add-onboarding-shortcuts D7).
    public var sessionHotkeys: Set<SessionHotkey> { registrar?.registeredHotkeys ?? [] }

    /// Dual-band levels, gate-open edge and digital silence (add-notch-island D3 inputs 2 and 3).
    public var meterReading: CaptureMeterReading { capture.meterReading }

    /// Runs on the main actor at the start of `startCapture`, before the microphone starts (add-notch-island D4).
    public var beforeCapturePaint: (@MainActor () -> Void)?

    /// Halo's own focused text field (the Ask composer), nil when none has focus. Consulted synchronously, before
    /// any await, ahead of every `InsertionTarget.capture`, so a non-activating panel's field is never mistaken for
    /// the frontmost app's (add-ask D13). It reads a stored flag and never walks the responder chain.
    public var inProcessTarget: (@MainActor () -> InProcessTarget?)?

    /// What shows the session: `.composer` from the key-down of a session into Halo's own field until the state is
    /// idle again, when the floating bar and the island stay hidden (add-ask D13).
    public private(set) var presenter = DictationPresenter.system

    /// The field latched by the session being presented, not whichever editor gains focus later.
    public var composerFieldID: UUID? {
        guard let number = presentedSession else { return nil }
        return sessions[number]?.composer?.id
    }

    private var presentedSession: SessionNumber? {
        let snapshot = machine.snapshot
        return snapshot.active?.id ?? snapshot.finalizing.first
    }

    /// The session being presented is a voice command (add-voice-commands D14).
    public private(set) var isCommand = false

    /// Every session that became a command since Halo started, so what follows a settled session can tell it from a
    /// dictation. A newer command can begin before an older one settles, so the latest alone is not enough.
    @ObservationIgnored public private(set) var commandIDs: Set<UUID> = []

    /// A hold became a voice command, while its keys are still down; the app reads what the command is about here.
    @ObservationIgnored public var onCommandBegan: (@MainActor (UUID) -> Void)?

    /// A command's words, just before it settles as `.command`.
    @ObservationIgnored public var onCommand: (@MainActor (CommandUtterance) -> Void)?

    /// A command ended without words to run: cancelled, discarded, refused, or failed like a dictation.
    @ObservationIgnored public var onCommandEnded: (@MainActor (UUID, DictationOutcome) -> Void)?

    /// Forwards the gate-open edge to a realtime-safe wake (the island's paused meter link).
    public func setGateOpenedHook(_ hook: (@Sendable () -> Void)?) {
        capture.setGateOpenedHook(hook)
    }

    /// Focused field, app name and secure flag taken at the hotkey (D3 input 4).
    public private(set) var hotkeyFocus: HotkeyFocusSnapshot?

    /// Key-release and paste-dispatch times plus the inserted text (D3 input 5; AX read-back is F2).
    public private(set) var insertionTiming = InsertionTiming()

    /// Measured real-time factor times audio length for the processing wing (D3 input 6).
    public private(set) var processingEstimate: ProcessingEstimate?

    /// Warming progress 0...1 while the speech engine loads (D3 input 1).
    public private(set) var warming = WarmingFraction(0)

    /// Hide and presenting choice for the island and the floating bar (D3 input 7).
    public private(set) var hideState: CaptureHideState = .shown

    /// Menu bar capture-dot kind (D3 input 7).
    public private(set) var captureDot: CaptureDotKind = .idle

    /// Sets Hide / presenting for the active session (D3 input 7).
    public func setHideState(_ state: CaptureHideState) {
        hideState = state
        refreshCaptureDot()
    }

    // MARK: State

    @MainActor private final class Session {
        let number: SessionNumber
        let id = UUID()
        var mode: DictationMode
        let language: DictationLanguage
        let keyMachTime: UInt64
        /// `InsertionQueue.quitsCancelled` at key-down: a quit cancelled since leaves Halo in front (notes audit 2).
        var quitsAtStart = 0
        var targetRead: Task<InsertionTarget?, Never>?
        /// The cleaned transcript, for the done line's cleanup codes.
        var cleaned: CleanedTranscript?
        var forward: Task<Bool, Never>?
        var beginError: (any Error)?
        var engine: SpeechEngineID?
        var samples = 0
        var captureLost = false
        var snapshot: PendingSnapshot?
        var snapshotTimer: Task<Void, Never>?
        var stoppedAt: Duration?
        var landedAt: Duration?
        var pauses = 0
        /// Esc ended it while it was finishing: the transcript is kept for Paste Last only.
        var cancelled = false
        /// Its target was a password field: nothing is kept, and a late Esc does not relabel it
        /// (fix-secure-field-history D1).
        var refusedSecure = false
        /// The password field check at key release: the secure target it found, after discarding the journal at once
        /// (fix-secure-field-history D7).
        var releaseCheck: Task<InsertionTarget?, Never>?
        /// Where the session is in its history hand-off (add-dictation-history D3).
        var journal = JournalPhase.none
        /// Samples handed to `history.audio` while recording.
        var journaled = 0
        /// The capture tee: journals each chunk, then relays it to `forward`.
        var tee: Task<Void, Never>?
        /// Read from the AX queue and the poster queue. False as soon as Esc cancels, including
        /// while an insert is already awaited, so that call does not write.
        let insertionAllowed = OSAllocatedUnfairLock(initialState: true)
        /// Its result goes through the insertion queue, which logs the done line.
        var delivering = false
        var appName: String?
        var keyToAudio: OSSignpostIntervalState?
        var endToInsert: OSSignpostIntervalState?
        /// The app glossary at key-down plus this session's names on screen (add-personalization D3, D9).
        var glossary = Glossary.empty
        var commonWords = CommonWords()
        var snippets = SnippetSet.empty
        /// The one context read (D8), after the target read.
        var contextRead: Task<ContextRead?, Never>?
        /// The context read ended or was skipped, so the session glossary is complete.
        var glossaryComplete = false
        /// Key-up or a cancel: no vocabulary is sent after it (D6).
        var vocabularyClosed = false
        /// The vocabulary send; `transcribe` waits for it before `finish`, so it reaches the service first.
        var vocabulary: Task<Void, Never>?
        var counts = PersonalizationCounts()
        /// The element the context read read and what it found, for the insertion record (D12).
        var readToken: ElementToken?
        var readResult: ContextRead?
        /// Halo's own field at key-down (add-ask D13): no target read, context read or clipboard snapshot.
        var composer: InProcessTarget?
        /// A voice command: its words go to `onCommand` and nowhere else (add-voice-commands D2).
        var isCommand = false

        init(number: SessionNumber, mode: DictationMode, language: DictationLanguage, keyMachTime: UInt64) {
            self.number = number
            self.mode = mode
            self.language = language
            self.keyMachTime = keyMachTime
        }
    }

    /// A session's history events so far: `began`, then `transcribed`, then one terminal (D3).
    private enum JournalPhase {
        case none, recording, transcribed, ended
    }

    /// A finished speech session.
    private enum SessionResult {
        case transcript(Transcript)
        case failure(DictationFailure)
    }

    @ObservationIgnored private let source: any KeyEventSource
    @ObservationIgnored private let shortcuts: ShortcutLookup
    @ObservationIgnored private let settings: DictationSettings
    @ObservationIgnored private let capture: any MicrophoneCapturing
    @ObservationIgnored private let microphoneAccess: @MainActor () -> MicrophoneAccess
    @ObservationIgnored private let inputs: @MainActor () -> InputEnvironment
    @ObservationIgnored private let transcriber: DictationTranscriber
    @ObservationIgnored private let cleaner: DictationCleaner
    @ObservationIgnored private let cleanupSettings: CleanupSettings
    @ObservationIgnored private let lowPower: @MainActor () -> Bool
    @ObservationIgnored private let inserter: TextInserter
    @ObservationIgnored private let accessibility: any AccessibilityClient
    @ObservationIgnored private let scope: @MainActor () -> ControlScope
    @ObservationIgnored private let trusted: @MainActor (String) -> Bool
    @ObservationIgnored private let frontmost: @MainActor () -> FrontmostApp?
    @ObservationIgnored private let isActive: @MainActor () -> Bool
    @ObservationIgnored private let voiceOverRunning: @MainActor () -> Bool
    /// Posts each capture change once, whichever surface draws it (improve-notch-island D18).
    @ObservationIgnored public let announcer: DictationAnnouncer
    @ObservationIgnored private let clock: any InsertionClock
    @ObservationIgnored private let timebase: MachTimebase
    @ObservationIgnored private let history: DictationHistorySink
    @ObservationIgnored private let preferredEngine: @MainActor () -> SpeechEngineID?
    @ObservationIgnored private let personalization: PersonalizationSettings
    @ObservationIgnored private let commonWords: SpellCheckerCommonWords
    @ObservationIgnored private let glossary: @MainActor () -> AppGlossary
    @ObservationIgnored private let snippets: @MainActor () -> SnippetSet
    @ObservationIgnored private let snippetClipboard: @MainActor () -> String?
    @ObservationIgnored private let learned: @MainActor (UUID, [LearnedPair]) -> Void
    /// The terms gate. False keeps the hotkey listener off and refuses a new session (OD-15).
    @ObservationIgnored private let termsAccepted: @MainActor () -> Bool
    /// The last verified insertion, in memory only and never logged (D12).
    @ObservationIgnored private var insertionRecord: InsertionRecord?
    /// The final period Halo last left out, so a dictation that goes on in the same place puts it back. A hash and a
    /// count, never text (add-writing-styles-and-languages D4).
    @ObservationIgnored private var droppedPeriod: DroppedPeriodMemo?

    @ObservationIgnored private var registrar: SessionKeyRegistrar?
    @ObservationIgnored private var mapper = KeyMapper()
    @ObservationIgnored private var machine = DictationMachine()
    @ObservationIgnored private var sessions: [SessionNumber: Session] = [:]
    @ObservationIgnored private var inputQueue: [MachineInput] = []
    @ObservationIgnored private var feeding = false
    @ObservationIgnored private var keyTapRunning = false
    /// The notch dial is pinned (improve-notch-island D17): its six keys are registered and the listen-only key tap
    /// runs, so the first other key-down unpins it.
    @ObservationIgnored public private(set) var dialPinned = false
    /// A pinned dial's key: an arrow, Return, Esc, or `.close` for any other key-down (D17).
    @ObservationIgnored public var onDialKey: (@MainActor (DialKey) -> Void)?
    /// The key-down event of the session the next `beginSession` effect creates.
    @ObservationIgnored private var pendingKeyMachTime: UInt64?
    /// The latest key-down: when it was handled, and its event's own time.
    @ObservationIgnored private var press: (handled: Duration, ticks: UInt64)?
    /// The app a menu start targets.
    @ObservationIgnored private var pendingFrontmost: FrontmostApp?
    /// Halo's own field read at the key-down's `startCapture`, for the `beginSession` that follows it (add-ask D13).
    @ObservationIgnored private var pendingComposer: InProcessTarget?
    /// Whether the last `startCapture` effect started capture.
    @ObservationIgnored private var captureStarted = false
    /// The session capture records for, nil when the engine is only prepared.
    @ObservationIgnored private var capturing: SessionNumber?
    /// The default input's UID when capture was last prepared.
    @ObservationIgnored private var preparedDefaultUID: String??
    /// The last speech-service step; the next session begins after it (add-speech-service K7).
    @ObservationIgnored private var serviceTail: Task<Void, Never>?
    /// The last queued insertion; results insert one at a time in session order (D7).
    @ObservationIgnored private var insertionTail: Task<Void, Never>?
    @ObservationIgnored private var fieldGroups = DictationFieldGroups()
    private final class PastePermit: Sendable {
        let open = Mutex(true)
    }
    @ObservationIgnored private var pendingPastes: [UUID: (session: UUID?, permit: PastePermit)] = [:]
    /// Pastes that have not finished; tests read it.
    var pendingPasteCount: Int { pendingPastes.count }
    @ObservationIgnored private var shownOutcome: DictationState?
    @ObservationIgnored private var outcomeTimer: Task<Void, Never>?
    @ObservationIgnored private var capTimer: Task<Void, Never>?
    @ObservationIgnored private var pauseTimer: Task<Void, Never>?
    @ObservationIgnored private var reconcileTask: Task<Void, Never>?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private var captureEventsTask: Task<Void, Never>?
    @ObservationIgnored private var subscribers: [UUID: AsyncStream<DictationSignal>.Continuation] = [:]
    /// Lets the app close background-work admission before handing the session to the journal.
    @ObservationIgnored public var onBackgroundWorkSignal: (@MainActor (DictationSignal) -> Void)?
    /// Recheck waiting work after the last possible modifier press was mapped or ignored.
    @ObservationIgnored public var onBackgroundInputDrained: (@MainActor () -> Void)?
    /// Last measured transcription real-time factor; seeds the processing estimate (D3 input 6).
    @ObservationIgnored private var measuredRealtimeFactor = 0.4

    public init(_ dependencies: Dependencies) {
        source = dependencies.source
        shortcuts = dependencies.shortcuts
        settings = dependencies.settings
        capture = dependencies.capture
        microphoneAccess = dependencies.microphoneAccess
        inputs = dependencies.inputs
        transcriber = dependencies.transcriber
        cleaner = dependencies.cleaner
        cleanupSettings = dependencies.cleanupSettings
        lowPower = dependencies.lowPower
        inserter = dependencies.inserter
        accessibility = dependencies.accessibility
        scope = dependencies.scope
        trusted = dependencies.trusted
        frontmost = dependencies.frontmost
        isActive = dependencies.isActive
        voiceOverRunning = dependencies.voiceOverRunning
        announcer = dependencies.announcer
        clock = dependencies.clock
        timebase = dependencies.timebase
        history = dependencies.history
        preferredEngine = dependencies.preferredEngine
        personalization = dependencies.personalization
        commonWords = dependencies.commonWords
        glossary = dependencies.glossary
        snippets = dependencies.snippets
        snippetClipboard = dependencies.snippetClipboard
        learned = dependencies.learned
        termsAccepted = dependencies.termsAccepted
        let registering = dependencies.hotkeys { [weak self] hotkey in self?.sessionHotkeyPressed(hotkey) }
        registrar = SessionKeyRegistrar(registering, pauseChord: nil)
    }

    isolated deinit {
        if source.workAdmission?.finishListening() == true { onBackgroundInputDrained?() }
        for task in [eventsTask, captureEventsTask, reconcileTask, capTimer, pauseTimer, outcomeTimer] {
            task?.cancel()
        }
        registrar?.apply([])
        for continuation in subscribers.values { continuation.finish() }
    }

    // MARK: Lifecycle

    /// Creates the key listener (when the health monitor reports hotkey listening ready, D3), starts consuming its
    /// events and the capture's events, and prepares capture. Does nothing until the current terms are accepted.
    public func startListening() {
        guard termsAccepted() else { return }
        if eventsTask == nil {
            eventsTask = Task { [weak self, events = source.events, admission = source.workAdmission] in
                for await event in events {
                    self?.handle(event)
                    if admission?.finishHandling(event) == true { self?.onBackgroundInputDrained?() }
                }
                if admission?.finishListening() == true { self?.onBackgroundInputDrained?() }
            }
        }
        if captureEventsTask == nil {
            captureEventsTask = Task { [weak self, events = capture.events] in
                for await event in events { self?.handle(event) }
            }
        }
        if listener != .listening {
            do {
                try source.start()
                listener = .listening
                backgroundDelivery = .unknown
            } catch {
                listener = .failed
            }
        }
        prepareCapture()
    }

    /// Removes the key listener (hotkey listening went off). Sessions in progress end through the reconcile.
    public func stopListening() {
        source.stop()
        keyTapRunning = false
        listener = .off
    }

    /// Resolves the microphone and prepares the capture engine without starting it, so the indicator stays off (D6).
    /// Runs only while Microphone is granted and no session records. Call it on launch, wake, the grant, a settings
    /// change, a device change and a lid change.
    public func prepareCapture() {
        guard microphoneAccess() == .granted, capturing == nil else { return }
        let environment = inputs()
        let resolution = settings.microphone.resolve(
            defaultInput: environment.defaultInput, devices: environment.devices, lidClosed: environment.lidClosed,
            lastKnownName: settings.microphoneName)
        capture.select(deviceUID: resolution.device?.uid)
        do {
            try capture.prepare()
            preparedDefaultUID = .some(environment.defaultInput?.uid)
        } catch {
            preparedDefaultUID = nil
        }
    }

    /// The Mac is going to sleep: a running session ends without inserting (`notInserted(.interrupted)`).
    public func systemWillSleep() {
        insertionRecord = nil
        feed(.sleep)
    }

    /// Drops the learning record (add-personalization D12) unless it was kept for the app with `pid`: the app calls
    /// it with the newly active app's pid on every app change, and with nil when the screen locks or learning is
    /// turned off.
    public func dropInsertionRecord(unlessIn pid: pid_t? = nil) {
        guard let record = insertionRecord, record.pid != pid else { return }
        insertionRecord = nil
    }

    // MARK: Signals

    /// A new stream per subscriber: every `keyDown` is followed by exactly one `settled` for the same session id,
    /// delivered in order from the main actor (D10), with one exception: a dictation the user cancelled with Esc and
    /// Halo then refused at a password field settles as cancelled first and as `notInserted(.secureField)` after it
    /// (fix-secure-field-history D1, D15). DictationGuard (synthesis row 13) subscribes here. A late meeting
    /// subscriber can replay key-downs for sessions still listening, paused or finalizing; the meeting consumers treat
    /// a second `settled` for one session as a no-op.
    public func signals(replayingUnsettled: Bool = false) -> AsyncStream<DictationSignal> {
        let (stream, continuation) = AsyncStream.makeStream(of: DictationSignal.self)
        let key = UUID()
        subscribers[key] = continuation
        if replayingUnsettled {
            let snapshot = machine.snapshot
            var unsettled = snapshot.finalizing
            if let active = snapshot.active { unsettled.append(active.id) }
            for number in unsettled {
                if let session = sessions[number] { continuation.yield(keyDownSignal(for: session)) }
            }
        }
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.subscribers[key] = nil }
        }
        return stream
    }

    // MARK: Commands

    /// Start Dictation in the status item menu: a toggle session into the app that is frontmost (status item menus
    /// do not activate Halo).
    public func startFromMenu() {
        guard termsAccepted(), !suspended, machine.snapshot.active == nil else { return }
        pendingFrontmost = frontmost()
        feed(.toggle)
        pendingFrontmost = nil
    }

    /// Cancel dictation from the menu or the dial. Same path as Escape.
    public func cancelFromMenu() {
        feed(.escape)
    }

    /// Read live authorization without requesting permission or starting capture.
    public var hasMicrophoneAccess: Bool { microphoneAccess() == .granted }

    /// Apply the same language and engine selection as the next dictation session.
    public func canDictate(using status: SpeechServiceStatus) -> Bool {
        status.engine(for: settings.language, preferred: settings.speechPin) != nil
    }

    /// Start only when the clicked editor is the in-process target. Never fall back to another app.
    public func startFromComposer(fieldID: UUID) {
        guard termsAccepted() else { return }
        let snapshot = machine.snapshot
        guard !suspended, !feeding, snapshot.active == nil, snapshot.finalizing.isEmpty,
            let target = inProcessTarget?(), target.id == fieldID
        else { return }
        composerCommandTarget = target
        defer { composerCommandTarget = nil }
        feed(.toggle)
    }

    public func finishFromComposer(fieldID: UUID) {
        guard let active = machine.snapshot.active, sessions[active.id]?.composer?.id == fieldID else { return }
        feed(.finishComposer)
    }

    public func cancelFromComposer(fieldID: UUID) {
        guard let number = presentedSession, sessions[number]?.composer?.id == fieldID else { return }
        feed(.cancelComposer(number))
    }

    /// Stop Dictation in the status item menu: ends a locked session and inserts.
    public func stop() {
        guard machine.snapshot.active != nil else { return }
        feed(.toggle)
    }

    /// Pause or Resume Dictation in the status item menu (locked sessions only).
    public func togglePause() {
        feed(.pause)
    }

    /// Record Meeting's shortcut (Option-Cmd-R by default): the app's meeting coordinator starts or stops a meeting
    /// (add-meeting-capture D18). It fires even while dictation is suspended, because meetings are not dictation.
    @ObservationIgnored public var onRecordMeeting: (@MainActor () -> Void)?

    /// The notch dial was pinned or unpinned (D17). Registers or unregisters the dial's keys before returning.
    public func setDialPinned(_ pinned: Bool) {
        guard pinned != dialPinned else { return }
        dialPinned = pinned
        applySessionKeys()
        updateKeyTap()
    }
    /// A recorded shortcut fired (KeyboardShortcuts' always-on handlers, `DictationShortcuts.live.install`).
    public func shortcutPressed(_ action: ShortcutAction) {
        if action == .recordMeeting {
            onRecordMeeting?()
            return
        }
        guard !suspended else { return }
        switch action {
        case .toggleDictation:
            guard machine.snapshot.active != nil || termsAccepted() else { return }
            feed(.toggle)
        case .pasteLastTranscript: pasteLast()
        case .copyLastTranscript: copyLast()
        case .pauseDictation: break  // registered by Halo itself, only during a locked session
        case .recordMeeting: break  // handled above
        // The App's own actions (improve-notch-island D20), dispatched by `ShortcutHandlers`.
        case .showHaloControls, .hideWhilePresenting, .undoAIEdit, .openDictations: break
        case .switchLanguage: break  // the app runs `LanguageSwitch` (add-writing-styles-and-languages D7)
        case .teachHalo: break  // the app runs `TeachHalo` with the store (add-personalization D13)
        case .openToday: break  // the App opens today's note (add-notes-editor D16)
        case .quickAsk: break  // registered and handled by `QuickAskShortcut` (add-ask D12)
        case .markMoment: break  // registered and handled by `MarkMomentShortcut` (add-notch-meetings D14)
        }
    }

    /// Inserts the last transcript into the current field through the insertion engine, with no focus-change rule
    /// (D9), or into Halo's own focused text view in process (add-notes-editor D8). Does nothing when none is stored.
    /// `asSpoken` inserts the raw words instead of the cleaned text (the status menu's Option alternate,
    /// add-dictation-cleanup D9).
    public func pasteLast(asSpoken: Bool = false) {
        guard let last = lastTranscript else { return }
        let text = asSpoken ? last.rawText : last.text
        let id = UUID()
        let permit = PastePermit()
        pendingPastes[id] = (last.sessionID, permit)
        let previous = insertionTail
        // Halo's own field first, before any await (add-ask D13): no AX read, no pasteboard.
        if let composer = inProcessTarget?() {
            insertionTail = Task { [weak self] in
                await previous?.value
                guard let self else { return }
                defer { pendingPastes[id] = nil }
                guard permit.open.withLock({ $0 }), let current = inProcessTarget?(), current.id == composer.id
                else { return }
                _ = current.insert(text, [])
            }
            return
        }
        guard let app = frontmost() else { return }
        let quits = inserter.queue.quitsCancelled
        insertionTail = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            defer { pendingPastes[id] = nil }
            guard permit.open.withLock({ $0 }) else { return }
            // A quit cancelled since the press leaves Halo in front (a cancel is a click in its alert): words for
            // another app never go into Halo's field or get its paste chord, and say so instead (notes audit 2).
            let quitting = DictationFailure.notInserted(.quitting, appName: app.name)
            if keptOutOfHalo(app, since: quits) { return await rejectKeptOut(quitting, permit: permit) }
            if inserter.insertInProcess(text) != nil { return }
            // One job on the insertion queue: after a voice command's write and its restore, never during them
            // (add-voice-commands round 2). The target is read once its turn comes.
            await inserter.queue.enter(.pasteLast)
            guard permit.open.withLock({ $0 }) else {
                inserter.queue.leave()
                return
            }
            if keptOutOfHalo(app, since: quits) {
                inserter.queue.leave()
                return await rejectKeptOut(quitting, permit: permit)
            }
            let target = await InsertionTarget.capture(
                app: app, readFocus: typingAllowed(app), accessibility: accessibility,
                ownWindow: inserter.ownWindow)
            if keptOutOfHalo(app, since: quits) {
                inserter.queue.leave()
                return await rejectKeptOut(quitting, permit: permit)
            }
            let result = await inserter.insert(text, into: target, proceed: { permit.open.withLock { $0 } })
            inserter.queue.leave()
            guard case .failed(let failure) = result.outcome else { return }
            switch failure {
            case .notInserted(.pasteboardRejected, _): showRejection(failure)
            case .notInserted(.quitting, _):
                // Refused during Halo's quit: it says so only if the quit is cancelled, as a dictation does, after it
                // left the queue (notes audit 1).
                await inserter.queue.waitForQuitCancel()
                guard permit.open.withLock({ $0 }) else { return }
                showRejection(failure)
            default: return
            }
        }
    }

    /// A Paste Last pressed in `app`, another app, that waited through a quit cancelled since `quits`, with Halo in
    /// front or its own field focused now (notes audit 2).
    private func keptOutOfHalo(_ app: FrontmostApp, since quits: Int) -> Bool {
        let own = inserter.ownWindow.pid
        return inserter.queue.quitsCancelled != quits && app.pid != own
            && (inserter.ownTarget() != nil || frontmost()?.pid == own)
    }

    /// Says that a Paste Last was kept out of Halo, called once out of the queue. While another quit drains, it waits
    /// for that quit's answer first, as a refused job does, so a quit that goes on shows nothing; words deleted
    /// meanwhile, or during the target read, show nothing either (notes audit 3, N4).
    private func rejectKeptOut(_ failure: DictationFailure, permit: PastePermit) async {
        if inserter.queue.refusesInsertions { await inserter.queue.waitForQuitCancel() }
        guard permit.open.withLock({ $0 }) else { return }
        showRejection(failure)
    }

    /// Revoke in-memory words and pending explicit pastes only for rows the user actually deleted.
    public func forgetDictations(_ sessions: Set<UUID>) {
        for (session, permit) in pendingPastes.values {
            if let session, sessions.contains(session) { permit.open.withLock { $0 = false } }
        }
        if let session = lastTranscript?.sessionID, sessions.contains(session) { lastTranscript = nil }
        if let session = lastOutcomeSessionID, sessions.contains(session) {
            lastOutcomeSessionID = nil
            lastOutcome = nil
            lastOutcomeDate = nil
        }
    }

    /// Puts the last transcript on the clipboard as a normal string (D9). Does nothing when none is stored.
    /// `asSpoken` copies the raw words instead of the cleaned text. Returns true only after an accepted write. A copy
    /// the clipboard refused shows the same notice as a refused Paste Last; VoiceOver hears "Copied" when it worked.
    @discardableResult public func copyLast(asSpoken: Bool = false) -> Bool {
        guard let last = lastTranscript else { return false }
        guard inserter.copy(asSpoken ? last.rawText : last.text) else {
            showRejection(.notInserted(.pasteboardRejected, appName: nil))
            return false
        }
        announcer.post(DictationAnnouncer.Announcement("Copied", priority: .medium))
        return true
    }

    /// Shows a rejected clipboard write from Paste Last or Copy Last, or a Paste Last a quit kept from writing, once the
    /// quit was cancelled. No session owns this outcome; an identical retry is still a fresh attempt with a new rejection
    /// ID.
    private func showRejection(_ failure: DictationFailure) {
        recordOutcome(.failed(failure), session: nil)
        show(.failed(failure))
        refreshState()
    }

    // MARK: Events

    private func handle(_ event: KeyEvent) {
        if !isActive(), backgroundDelivery == .unknown { backgroundDelivery = .seen }
        // A key-down that is not one of the pinned dial's keys reaches the frontmost app and closes the dial (D17).
        if dialPinned, case .keyDown(let keyCode, let flags, _, _) = event,
            !SessionKeys.isPinnedDialKey(keyCode: keyCode, flags: flags)
        {
            setDialPinned(false)
            onDialKey?(.close)
        }
        guard !suspended else { return }
        mapper.key = settings.key
        mapper.controlOption = settings.controlOption
        mapper.voiceOverRunning = voiceOverRunning()
        mapper.commandsEnabled = settings.commands
        let machTime = event.machTime ?? mach_absolute_time()
        // Before mapping: inside the tap callback the session flags lag by the current event (task 3.4). Not before the
        // command key: its event says what was held when it went down, and on a stalled main thread the hold may have
        // ended since. The events after it and the 250 ms check end that hold (add-voice-commands D1).
        if !mapper.joinsCommand(event) { releaseKeys(at: machTime, before: event) }
        switch mapper.map(event) {
        case .none:
            break
        case .input(let input):
            if case .keyDown(let time, _) = input { pendingKeyMachTime = time }
            feed(input)
            pendingKeyMachTime = nil
            if case .keyDown(let time, _) = input, mapper.commandHeld { feed(.commandJoined(at: time)) }
        case .reconcile:
            releaseKeys(at: machTime, before: event)
        }
        updateKeyTap()
    }

    private func handle(_ event: MicrophoneCaptureEvent) {
        guard event == .noInputDevice, let number = capturing else { return }
        sessions[number]?.captureLost = true
        feed(.captureLost)
    }

    private func sessionHotkeyPressed(_ hotkey: SessionHotkey) {
        guard !suspended, let key = registrar?.key(for: hotkey) else { return }
        switch SessionKeys.route(key, dialPinned: dialPinned) {
        case .lockHandsFree: feed(.space)
        case .cancel: feed(.escape)
        case .pause: feed(.pause)
        case .dial(let dialKey): onDialKey?(dialKey)
        }
    }

    /// The 250 ms check while a hold listens.
    private func reconcile() {
        releaseKeys(at: mach_absolute_time())
        updateKeyTap()
    }

    /// Releases what `currentFlags()` no longer reports held. Not while a modifier press waits behind `event` on a
    /// stalled main thread: it may be the command key of a hold that has ended since, and the waiting events say what
    /// was held when (add-voice-commands D1). The last of them and the 250 ms check look again.
    private func releaseKeys(at machTime: UInt64, before event: KeyEvent? = nil) {
        let flags = source.currentFlags()
        guard source.workAdmission?.hasPending(behind: event) != true else { return }
        for input in mapper.reconcile(flags: flags, at: machTime) { feed(input) }
    }

    /// The key tap exists only while the dictation key or the chord is held (D3), or while the notch dial is pinned
    /// (improve-notch-island D17). It is listen-only either way.
    private func updateKeyTap() {
        let wanted = (mapper.isHeld || dialPinned) && listener == .listening
        guard wanted != keyTapRunning else { return }
        keyTapRunning = wanted
        if wanted { source.startKeyTap() } else { source.stopKeyTap() }
    }

    // MARK: Machine

    private func feed(_ input: MachineInput) {
        inputQueue.append(input)
        guard !feeding else { return }
        feeding = true
        while !inputQueue.isEmpty {
            let next = inputQueue.removeFirst()
            machine.configuration.keyBehavior = settings.keyBehavior
            machine.configuration.fnSpace = settings.keySpace
            for effect in machine.handle(next, at: time(of: next)) { perform(effect) }
        }
        feeding = false
        afterTransition()
    }

    /// When the machine takes an input to have come: as it is handled, since that is how long the microphone was open.
    /// Only the command key counts from the key-down by the two events' own times. A stalled main thread handles it
    /// late, and words meant as a command must never be typed (add-voice-commands D1).
    private func time(of input: MachineInput) -> Duration {
        switch input {
        case .keyDown(let ticks, _):
            press = (clock.now, ticks)
        case .commandJoined(let ticks):
            guard let press else { break }
            let elapsed = ticks > press.ticks ? ticks - press.ticks : 0
            return press.handled + .nanoseconds(timebase.nanoseconds(elapsed))
        default: break
        }
        return clock.now
    }

    private func perform(_ effect: MachineEffect) {
        switch effect {
        case .startCapture: startCapture()
        case .prewarm:
            let language = settings.language
            let preferred = preferredEngine()
            Task { [transcriber] in await transcriber.prewarm(language, preferred) }
        case .beginSession(let number, let mode): beginSession(number, mode: mode)
        case .beginCommand(let number): beginCommand(number)
        case .pauseCapture(let number):
            guard let session = sessions[number] else { return }
            capture.pauseInput()
            session.pauses += 1
            HaloLog.app.notice("dictation pause")
        case .resumeCapture:
            do {
                try capture.start()
                HaloLog.app.notice("dictation resume")
            } catch {
                if let number = capturing { sessions[number]?.captureLost = true }
                inputQueue.append(.captureLost)
            }
        case .cancel(let number): cancel(number)
        case .cancelKeepingTranscript(let number): cancelKeepingTranscript(number)
        case .finish(let number, let holding): finish(number, holding: holding)
        case .signal(.keyDown(let number)): keyDownSignal(number)
        case .signal(.settled(let number, let outcome)): settledSignal(number, outcome: outcome)
        case .scheduleCap(let after):
            capTimer?.cancel()
            capTimer = timer(after: after, feeding: .capReached)
        case .schedulePauseExpiry(let after):
            pauseTimer?.cancel()
            pauseTimer = timer(after: after, feeding: .pauseExpired)
        case .cancelTimers:
            capTimer?.cancel()
            pauseTimer?.cancel()
            capTimer = nil
            pauseTimer = nil
        }
    }

    private func timer(after duration: Duration, feeding input: MachineInput) -> Task<Void, Never> {
        Task { [weak self, clock] in
            await clock.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.feed(input)
        }
    }

    /// After every transition: the published state, the session keys and the reconcile check.
    private func afterTransition() {
        refreshState()
        applySessionKeys()
        let listening = machine.snapshot.active.map { $0.mode == .pushToTalk && !$0.isPaused } ?? false
        if listening, reconcileTask == nil {
            reconcileTask = Task { [weak self, clock] in
                while !Task.isCancelled {
                    await clock.sleep(for: Self.reconcileInterval)
                    guard !Task.isCancelled else { return }
                    self?.reconcile()
                }
            }
        } else if !listening, let task = reconcileTask {
            task.cancel()
            reconcileTask = nil
        }
    }

    /// Registers exactly the session keys the machine and the pinned dial need now.
    private func applySessionKeys() {
        registrar?.pauseChord = shortcuts.chord(.pauseDictation)
        let desired = SessionKeys.desired(
            for: machine.snapshot, keySpace: settings.keySpace, key: settings.key, chordHeld: mapper.chordHeld,
            dialPinned: dialPinned)
        registrar?.apply(suspended ? [] : desired)
    }

    private func refreshState() {
        let snapshot = machine.snapshot
        let next: DictationState
        if let active = snapshot.active, let session = sessions[active.id] {
            session.mode = active.mode
            next =
                active.isPaused
                ? .paused(active.mode, sessionID: session.id) : .listening(active.mode, sessionID: session.id)
        } else if let first = snapshot.finalizing.first, let session = sessions[first] {
            next = .finalizing(sessionID: session.id)
        } else {
            next = shownOutcome ?? .idle
        }
        let command = presentedSession.flatMap { sessions[$0]?.isCommand } ?? false
        if isCommand != command { isCommand = command }
        guard next != state else {
            refreshCaptureDot()
            return
        }
        let previous = state
        state = next
        switch next {
        case .listening, .paused: warming = WarmingFraction(1)
        case .idle, .inserted, .failed: warming = WarmingFraction(0)
        case .finalizing: break
        }
        if next == .idle { presenter = .system }
        refreshCaptureDot()
        announcer.stateChanged(from: previous, to: next)
    }

    private func refreshCaptureDot() {
        if hideState != .shown {
            captureDot = .idle
            return
        }
        switch state {
        case .listening: captureDot = .listening
        case .paused, .finalizing: captureDot = .attention
        case .failed: captureDot = .attention
        case .idle, .inserted: captureDot = .idle
        }
    }

    // MARK: Session effects

    private var composerCommandTarget: InProcessTarget?

    private func startCapture() {
        // Read before the island paints, so a session into Halo's own field never shows the bar or island (D13).
        pendingComposer = composerCommandTarget ?? inProcessTarget?()
        composerCommandTarget = nil
        presenter = pendingComposer == nil ? .system : .composer
        history.willCapture()
        beforeCapturePaint?()
        captureStarted = false
        guard microphoneAccess() == .granted else { return }
        // A default input that changed since the engine was prepared: rebuild on the newly resolved device.
        let defaultUID = inputs().defaultInput?.uid
        if capturing == nil, preparedDefaultUID != .some(defaultUID) {
            prepareCapture()
            HaloLog.app.notice("capture rebuilt")
        }
        do {
            try capture.start()
            captureStarted = true
        } catch {
            captureStarted = false
        }
    }

    private func beginSession(_ number: SessionNumber, mode: DictationMode) {
        let session = Session(
            number: number, mode: mode, language: settings.language,
            keyMachTime: pendingKeyMachTime ?? mach_absolute_time())
        session.quitsAtStart = inserter.queue.quitsCancelled
        sessions[number] = session
        onBackgroundWorkSignal?(keyDownSignal(for: session))
        HaloLog.app.notice(
            "dictation start mode=\(mode.rawValue, privacy: .public) language=\(session.language.rawValue, privacy: .public)"
        )
        let composer = pendingComposer
        pendingComposer = nil
        session.composer = composer
        let app = composer?.app ?? pendingFrontmost ?? frontmost()
        if captureStarted {
            capturing = number
            history.began(
                DictationHistoryStart(
                    id: session.id, startedAt: Date(), mode: mode, language: session.language, appName: app?.name,
                    bundleID: app?.bundleID))
            session.journal = .recording
            let chunks = tee(session, capture.beginRecording())
            let signposter = HaloLog.signposter
            session.keyToAudio = signposter.beginInterval("keyToAudio", id: signposter.makeSignpostID())
            session.forward = forward(session, chunks: chunks)
        } else {
            session.captureLost = true
            inputQueue.append(.captureLost)
        }
        // Halo's own field needs no target read; with no target the context read is skipped too (D13).
        session.targetRead = Task { [weak self] in
            guard composer == nil, let app, let self else { return nil }
            let target = await InsertionTarget.capture(
                app: app, readFocus: typingAllowed(app), accessibility: accessibility,
                ownWindow: inserter.ownWindow)
            targetRead(target, for: session)
            return target
        }
        let appGlossary = glossary()
        session.glossary = appGlossary.glossary
        session.commonWords = appGlossary.termWords
        session.snippets = snippets()
        let pendingTarget = session.targetRead
        session.contextRead = Task { [weak self] in
            let target = await pendingTarget?.value
            guard let self else { return nil }
            return await contextRead(session, target: target)
        }
        if composer != nil {
            // No clipboard snapshot: the words never pass through the pasteboard (D13).
        } else if mode == .pushToTalk {
            session.snapshotTimer = Task { [weak self, clock] in
                await clock.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, let self, machine.snapshot.active?.id == number, session.snapshot == nil
                else { return }
                session.snapshot = inserter.beginSnapshot()
            }
        } else {
            session.snapshot = inserter.beginSnapshot()
        }
    }

    /// The hold became a voice command (add-voice-commands D2): its journal goes at once, its words never pass the
    /// clipboard, and a session that began in Halo's own field is shown by the bar or the island.
    private func beginCommand(_ number: SessionNumber) {
        guard let session = sessions[number] else { return }
        session.isCommand = true
        commandIDs.insert(session.id)
        historyEnded(session, keepingAudio: false)
        session.snapshotTimer?.cancel()
        session.snapshot?.cancel()
        session.composer = nil
        presenter = .system
        HaloLog.app.notice("command start")
        onCommandBegan?(session.id)
    }

    /// Hands each captured chunk to history as it arrives, whether or not the speech session has begun, then relays
    /// it to `forward` (D3 "The capture tee"). The relay ends when the capture's stream ends.
    private func tee(_ session: Session, _ captured: AsyncStream<[Float]>) -> AsyncStream<[Float]> {
        let (chunks, relay) = AsyncStream.makeStream(of: [Float].self)
        session.tee = Task { [history] in
            for await chunk in captured {
                if session.journal == .recording {
                    history.audio(session.id, chunk)
                    session.journaled += chunk.count
                }
                relay.yield(chunk)
            }
            relay.finish()
        }
        return chunks
    }

    /// Begins the speech session after the previous one's reply and streams the chunks in order (D7).
    private func forward(_ session: Session, chunks: AsyncStream<[Float]>) -> Task<Bool, Never> {
        let predecessor = serviceTail
        let request = SpeechSessionRequest(
            sessionID: session.id, language: session.language, preferredEngine: preferredEngine())
        return Task { [weak self, transcriber] in
            await predecessor?.value
            guard !Task.isCancelled else { return false }
            do {
                session.engine = try await transcriber.begin(request)
            } catch {
                session.beginError = error
                return false
            }
            self?.sendVocabulary(session)
            for await chunk in chunks {
                if session.samples == 0 { self?.firstAudio(session) }
                session.samples += chunk.count
                await transcriber.append(session.id, chunk)
            }
            return true
        }
    }

    private func firstAudio(_ session: Session) {
        if let state = session.keyToAudio {
            HaloLog.signposter.endInterval("keyToAudio", state)
            session.keyToAudio = nil
        }
        guard let hostTime = capture.firstBufferHostTime else { return }
        let milliseconds = timebase.milliseconds(from: session.keyMachTime, to: hostTime)
        keyToAudioMilliseconds = milliseconds
        HaloLog.app.notice("dictation audio keyToAudioMs=\(milliseconds, privacy: .public)")
    }

    private func targetRead(_ read: InsertionTarget, for session: Session) {
        target = read
        hotkeyFocus = HotkeyFocusSnapshot(
            hasTextField: read.hasTextField, appName: read.app.name, isSecure: read.isSecure)
        if read.isSecure { feed(.secureFieldDetected(session.number)) }
    }

    /// Stops capture for `session`, then prepares it again off the hotkey path. With `tail` (a stop that keeps the
    /// audio) the recording first ends once it holds the audio up to the key release (add-capture-hub D7). A later
    /// session that took the capture over is left alone.
    private func stopCapture(_ session: Session, tail: Bool) {
        guard capturing == session.number else { return }
        guard tail else { return releaseCapture() }
        let number = session.number
        let instant = insertionTiming.keyReleaseHostTime ?? mach_absolute_time()
        Task { [weak self, capture] in
            await capture.finishRecording(through: instant)
            guard let self, capturing == number else { return }
            releaseCapture()
        }
    }

    private func releaseCapture() {
        capture.stop()
        capturing = nil
        prepareCapture()
    }

    /// Ends the session and drops everything: the audio, the speech session and the snapshot.
    private func cancel(_ number: SessionNumber) {
        guard let session = sessions[number] else { return }
        session.vocabularyClosed = true
        session.snapshotTimer?.cancel()
        session.snapshot?.cancel()
        stopCapture(session, tail: false)
        historyEnded(session, keepingAudio: false)
        let forward = session.forward
        forward?.cancel()
        let id = session.id
        serviceTail = Task { [transcriber] in
            if await forward?.value == true { await transcriber.cancel(id) }
        }
    }

    /// Esc after 300 ms or while finishing: the result is finished in the background and kept for Paste Last,
    /// flagged cancelled, never inserted (D5, D9). A password field at key-down or at the Esc keeps nothing
    /// (fix-secure-field-history D15).
    private func cancelKeepingTranscript(_ number: SessionNumber) {
        guard let session = sessions[number] else { return }
        session.cancelled = true
        session.vocabularyClosed = true
        session.insertionAllowed.withLock { $0 = false }
        session.snapshotTimer?.cancel()
        session.snapshot?.cancel()
        stopCapture(session, tail: false)
        // A finishing session's queued delivery keeps the transcript.
        guard !session.delivering else { return }
        let check = passwordFieldCheck(session)
        let completion = transcribe(session)
        serviceTail = Task { _ = await completion.value }
        Task { [weak self] in
            if let secure = await check.value {
                guard let self else { return }
                // The Esc settled the session as cancelled; the refusal replaces that outcome and its notice (D15).
                publishSettled(session, outcome: refuseSecure(session, secure))
                refreshState()
                return
            }
            let result = await completion.value
            guard let self else { return }
            switch result {
            case .transcript(let transcript):
                let words = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !words.isEmpty else { return historyEnded(session, keepingAudio: false) }
                let start = await session.targetRead?.value
                let personalized = await personalize(
                    session, transcript, bundleID: (start?.app ?? session.composer?.app)?.bundleID, context: nil)
                historyTranscribed(session, transcript, words: words, personalized: personalized)
                keep(personalized, language: transcript.language, session: session, cancelled: true)
                historySettled(session, .cancelled)
            case .failure:
                historyEnded(session, keepingAudio: true)
            }
        }
    }

    /// Reads the key-down target and the focus now, and discards the journal at once when either is a password field
    /// (fix-secure-field-history D7, D15). Returns that field.
    private func passwordFieldCheck(_ session: Session) -> Task<InsertionTarget?, Never> {
        Task { [weak self] in
            let start = await session.targetRead?.value
            guard let self else { return nil }
            let released = await releaseTarget(start: start)
            guard let secure = [released, start].compactMap({ $0 }).first(where: \.isSecure) else { return nil }
            historyEnded(session, keepingAudio: false)
            return secure
        }
    }

    /// Stops listening and queues the result for insertion in session order (D7).
    private func finish(_ number: SessionNumber, holding: HoldReason?) {
        guard let session = sessions[number] else { return }
        session.snapshotTimer?.cancel()
        session.stoppedAt = clock.now
        session.vocabularyClosed = true
        insertionTiming.keyReleaseHostTime = mach_absolute_time()
        let audioSeconds = Double(session.samples) / 16_000
        processingEstimate = ProcessingEstimate.make(
            audioSeconds: audioSeconds, realtimeFactor: measuredRealtimeFactor)
        let signposter = HaloLog.signposter
        session.endToInsert = signposter.beginInterval("endOfSpeechToInserted", id: signposter.makeSignpostID())
        stopCapture(session, tail: true)
        session.delivering = true
        // A password field at key release (or a key-down read that found one late) discards the journal now, not
        // after this transcription and any earlier delivery, so a quit or crash meanwhile leaves nothing to recover
        // (fix-secure-field-history D7).
        session.releaseCheck = passwordFieldCheck(session)
        let completion = transcribe(session)
        serviceTail = Task { _ = await completion.value }
        let previous = insertionTail
        insertionTail = Task { [weak self] in
            await previous?.value
            let result = await completion.value
            await self?.deliver(session, holding: holding, result: result)
        }
    }

    /// Finishes the speech session once its audio has been sent.
    private func transcribe(_ session: Session) -> Task<SessionResult, Never> {
        let forward = session.forward
        return Task { [transcriber] in
            guard let forward else { return .failure(.microphoneUnavailable) }
            guard await forward.value else {
                // Every chunk reaches the journal before the failure is reported (D3).
                await session.tee?.value
                if case SpeechServiceError.noEngine? = session.beginError { return .failure(.noSpeechEngine) }
                return .failure(.transcriptionFailed)
            }
            // The vocabulary, when one was sent, reaches the service before `finish` (add-personalization D6).
            await session.vocabulary?.value
            if session.captureLost, session.samples == 0 {
                await transcriber.cancel(session.id)
                return .failure(.microphoneUnavailable)
            }
            do {
                return .transcript(try await transcriber.finish(session.id))
            } catch SpeechServiceError.noEngine {
                return .failure(.noSpeechEngine)
            } catch {
                return .failure(.transcriptionFailed)
            }
        }
    }

    /// Inserts, copies or holds a finished session's words, then settles it and logs its done line. A password field
    /// at key-down or at release refuses the words first, before caret context, cleanup, history text and Paste Last
    /// (fix-secure-field-history D1).
    private func deliver(_ session: Session, holding: HoldReason?, result: SessionResult) async {
        defer { sessions[session.number] = nil }
        if session.isCommand { return await deliverCommand(session, result: result) }
        var insertion: InsertionResult?
        var outcome: DictationOutcome
        // Whether this dictation holds the insertion queue; it lets go after its insertion, restore included.
        var queued = false
        // Kept out of Halo after a cancelled quit (notes audit 2).
        var keptOut = false
        switch result {
        case .failure(let failure):
            // A password field at either read keeps no audio to transcribe later (fix-secure-field-history D1).
            if let secure = await session.releaseCheck?.value {
                outcome = refuseSecure(session, secure)
            } else {
                historyEnded(session, keepingAudio: true)
                outcome = .failed(failure)
            }
        case .transcript(let transcript):
            session.engine = transcript.engine
            let words = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if words.isEmpty {
                if let secure = await session.releaseCheck?.value {
                    outcome = refuseSecure(session, secure)
                } else {
                    historyEnded(session, keepingAudio: false)
                    outcome = .failed(.nothingHeard)
                }
            } else {
                let start = await session.targetRead?.value
                let startApp = start?.app ?? session.composer?.app
                // The release target is read before cleanup, so the caret context is checked against it. It is read
                // for the password field check even when Esc or a hold means nothing is inserted, and becomes the
                // insertion target only when neither was set before the read (fix-secure-field-history D1).
                let inserting = !session.cancelled && holding == nil
                let secureAtRelease = await session.releaseCheck?.value
                // Halo's own field is asked first (add-ask D13). A session started in the composer must never retarget
                // to another app, so only the password field check sees that app's target.
                var composer = inserting ? inProcessTarget?() : nil
                // A note editor of Halo's own takes the words in process (add-notes-editor D8): no insertion target,
                // no caret context and no planner. `releaseTarget` reads nothing while the note has the focus (M22);
                // the password field check for this route is `ownWindow.focus()` below. A hands-free session that
                // started in another app's text field is refused, as for the Ask composer (M27).
                let inProcess = inserting && composer == nil && session.composer == nil && inserter.ownTarget() != nil
                let released = await releaseTarget(start: start)
                var now = inserting && !inProcess && composer == nil && session.composer == nil ? released : nil
                // A quit cancelled since key-down leaves Halo in front, since a cancel is a click in its alert. Words
                // for another app never go into Halo's own field or get its paste chord then: they end
                // `notInserted(.quitting)`, kept for Paste Last, and are not cleaned for Halo. Checked here, at each
                // read again below and once more before the write (notes audit 2).
                let own = inserter.ownWindow.pid
                func haloInFront() -> Bool {
                    inserter.queue.quitsCancelled != session.quitsAtStart && startApp?.pid != own
                        && (composer != nil || inProcess || now?.app.pid == own || frontmost()?.pid == own)
                }
                var intoHalo = inserting && haloInFront()
                if intoHalo {
                    composer = nil
                    now = nil
                }
                // A password field at key release, at this read or at key-down refuses the words before anything
                // sees them, and wins over the hands-free focus rule and a late Esc. The key-down read counts too: it
                // can return after release, when the machine no longer cancels for it (fix-secure-field-history D1,
                // D2, D7).
                if let secure = secureAtRelease ?? [released, start].compactMap({ $0 }).first(where: \.isSecure) {
                    outcome = refuseSecure(session, secure)
                } else {
                    // Personalization waits for the session's one context read, so names on screen apply and the
                    // caret context comes from the same read (add-personalization D1, D21).
                    let context = await caretContext(of: session, insertingInto: now)
                    var personalized = await personalize(
                        session, transcript, bundleID: (composer?.app ?? now?.app ?? startApp)?.bundleID,
                        context: context)
                    // A model request can take the deadline and its grace, so the target is read again after it.
                    // When the focus moved meanwhile, the words go to the new target: the hands-free focus rule
                    // below sees it, and push-to-talk cleans again for the new app without the old element's caret
                    // context. A web leaf rebuilt in the same window is the same target and is not cleaned twice. A
                    // password field at this read (another element, or the same one turned secure in place)
                    // refuses the words, whether or not Esc came meanwhile (D1).
                    var refusal: DictationOutcome?
                    let asked = session.cleaned.map(Self.askedTheModel) ?? false
                    // Words for another app go on the insertion queue, one writer of the clipboard at a time
                    // (add-voice-commands round 2). With nothing ahead the dictation takes it at once, with no await;
                    // behind a voice command or Paste Last it waits its turn, then reads its target again below as
                    // after a model request: a password field refuses, the hands-free focus rule applies, and
                    // push-to-talk cleans again for a new app.
                    var waited = false
                    if now != nil {
                        queued = true
                        if !inserter.queue.tryEnter(.dictation) {
                            waited = true
                            await waitForTurn()
                        }
                    }
                    let reread = asked || waited
                    // Refused during Halo's quit (the insert below ends `notInserted(.quitting)`): the target is still
                    // read again, so a password field refuses the words and history never gets them, but they are not
                    // cleaned again or moved to another field, Halo's own composer included (rounds 5 to 7). The
                    // refusal is read where it is used: the quit's cap can lift it during the target read below.
                    if reread, let field = inProcessTarget?() {
                        // The focus moved into Halo's own field during the request (add-ask D13).
                        if now != nil, !session.cancelled, !inserter.queue.refusesInsertions, haloInFront() {
                            now = nil
                            intoHalo = true
                        } else if now != nil, !session.cancelled, !inserter.queue.refusesInsertions {
                            now = nil
                            composer = field
                            if session.mode == .pushToTalk {
                                personalized = await personalize(
                                    session, transcript, bundleID: field.app.bundleID, context: nil)
                                if let cleaned = session.cleaned, Self.askedTheModel(cleaned),
                                    let last = await releaseTarget(start: start), last.isSecure
                                {
                                    refusal = refuseSecure(session, last)
                                }
                            }
                        }
                    } else if reread, released != nil || composer != nil, let app = frontmost() ?? start?.app {
                        let fresh = await InsertionTarget.capture(
                            app: app, readFocus: typingAllowed(app), accessibility: accessibility,
                            ownWindow: inserter.ownWindow)
                        if fresh.isSecure {
                            refusal = refuseSecure(session, fresh)
                        } else if now != nil, !session.cancelled, !inserter.queue.refusesInsertions, haloInFront() {
                            now = nil
                            intoHalo = true
                        } else if now != nil, !session.cancelled, !inserter.queue.refusesInsertions,
                            let before = released,
                            fresh.app.pid != before.app.pid || fresh.element?.token != before.element?.token
                        {
                            now = fresh
                            if session.mode == .pushToTalk, Self.targetMoved(from: before, to: fresh) {
                                personalized = await personalize(
                                    session, transcript, bundleID: fresh.app.bundleID, context: nil)
                                // A second model request is as long as the first, so a password field after it
                                // refuses the words too (D1).
                                if let cleaned = session.cleaned, Self.askedTheModel(cleaned) {
                                    let app = frontmost() ?? fresh.app
                                    let last = await InsertionTarget.capture(
                                        app: app, readFocus: typingAllowed(app), accessibility: accessibility,
                                        ownWindow: inserter.ownWindow)
                                    if last.isSecure { refusal = refuseSecure(session, last) }
                                }
                            }
                        }
                    }
                    // In Halo's own window the words go where the focus is when they are written, not to the target
                    // read above, so its focus is checked once more. Nothing suspends between this and that write
                    // (D14). Words for the Ask composer get the same check: its focus can move to the Exa key field.
                    if !intoHalo, inserting, !session.cancelled, haloInFront() {
                        intoHalo = true
                        composer = nil
                        now = nil
                    }
                    if refusal == nil, !intoHalo,
                        composer != nil || inProcess || now?.app.pid == inserter.ownWindow.pid,
                        case .focused(let element) = inserter.ownWindow.focus(), element.isSecure
                    {
                        refusal = refuseSecure(session, now)
                    }
                    if let refusal {
                        outcome = refusal
                    } else {
                        // History gets the raw and cleaned words just after cleanup, before insertion and every
                        // cancelled, holding or focus check (add-dictation-cleanup D11, add-personalization D23); a
                        // password field was refused above, so it never gets them (fix-secure-field-history D1).
                        historyTranscribed(session, transcript, words: words, personalized: personalized)
                        let text = personalized.text
                        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            // A filler-only dictation: nothing to insert; history keeps the raw words.
                            outcome = .failed(.nothingHeard)
                        } else if session.cancelled {
                            keep(personalized, language: transcript.language, session: session, cancelled: true)
                            outcome = .cancelled
                        } else {
                            keep(personalized, language: transcript.language, session: session, cancelled: false)
                            if let holding {
                                outcome = .failed(.notInserted(holding, appName: startApp?.name))
                            } else if intoHalo {
                                outcome = .failed(.notInserted(.quitting, appName: startApp?.name))
                                keptOut = true
                            } else if inProcess, session.mode != .pushToTalk, start?.hasTextField == true,
                                start?.app.pid != inserter.ownWindow.pid
                            {
                                // The words were meant for the field the hands-free session started in, not the
                                // note that has the focus now (D7's focus-change rule, M27).
                                outcome = .failed(.notInserted(.focusChanged, appName: startApp?.name))
                            } else if inProcess, let inserted = inserter.insertInProcess(text) {
                                session.snapshot?.cancel()
                                session.appName = frontmost()?.name
                                insertionTiming.pasteDispatchHostTime = mach_absolute_time()
                                insertionTiming.insertedText = text
                                droppedPeriod = nil
                                landed(session, outcome: inserted.outcome)
                                insertion = inserted
                                outcome = inserted.outcome
                            } else if let composer {
                                let lockedInOtherApp =
                                    session.mode != .pushToTalk && session.composer == nil
                                    && start?.hasTextField == true
                                // Cleanup can suspend. Recheck the focused field synchronously before writing to it.
                                let dispatchTime = mach_absolute_time()
                                if !lockedInOtherApp, (session.composer?.id ?? composer.id) == composer.id,
                                    let current = inProcessTarget?(), current.id == composer.id,
                                    // The id as the library writes it.
                                    current.insert(
                                        text, personalized.origins(dictationID: session.id.uuidString.lowercased()))
                                {
                                    session.appName = composer.app.name
                                    insertionTiming.pasteDispatchHostTime = dispatchTime
                                    insertionTiming.insertedText = text
                                    droppedPeriod = nil
                                    outcome = .inserted(.verified)
                                    landed(session, outcome: outcome)
                                } else {
                                    outcome = .failed(
                                        .notInserted(.focusChanged, appName: startApp?.name ?? composer.app.name))
                                }
                            } else if let now {
                                if session.mode != .pushToTalk, Self.focusChanged(from: start, to: now) {
                                    outcome = .failed(.notInserted(.focusChanged, appName: startApp?.name))
                                } else {
                                    session.appName = now.app.name
                                    // The period goes back in front of what is typed only: history, Paste Last and
                                    // the last transcript keep the text without it (D4).
                                    let typed = session.cleaned?.periodRepaired == true ? "." + text : text
                                    insertionTiming.pasteDispatchHostTime = mach_absolute_time()
                                    insertionTiming.insertedText = typed
                                    let allowed = session.insertionAllowed
                                    let inserted = await inserter.insert(
                                        typed, into: now, snapshot: session.snapshot,
                                        onLanded: { landed(session, outcome: $0) },
                                        proceed: { allowed.withLock { $0 } })
                                    insertion = inserted
                                    outcome = inserted.outcome
                                    remember(session, words: typed, target: now, outcome: inserted.outcome)
                                    if case .inserted = inserted.outcome {
                                        droppedPeriod =
                                            session.cleaned?.droppedFinalPeriod == true
                                            ? now.element.flatMap {
                                                DroppedPeriodMemo.make(
                                                    inserted: typed, elementToken: String($0.token.rawValue))
                                            } : nil
                                    }
                                }
                            } else {
                                outcome = .failed(
                                    .notInserted(.focusChanged, appName: session.composer?.app.name))
                            }
                        }
                    }
                }
            }
        }
        if queued { inserter.queue.leave() }
        // Refused by the inserter during Halo's quit: the words wait for Paste Last, and the dictation settles only if
        // the quit is cancelled. A quit that goes on ends Halo with it still waiting, so its notice never shows (notes
        // audit 1). One kept out of Halo after a cancelled quit settles at once, unless another quit is draining now:
        // then it waits for that quit's answer the same way. It is never let through while refusing, since the composer
        // and in-process routes would write into Halo (notes audit 3).
        if case .failed(.notInserted(.quitting, _))? = insertion?.outcome {
            await inserter.queue.waitForQuitCancel()
        } else if keptOut, inserter.queue.refusesInsertions {
            await inserter.queue.waitForQuitCancel()
        }
        if insertion == nil { session.snapshot?.cancel() }
        // A late Esc must not relabel an insertion that already landed. A cancel that never wrote,
        // including one that arrived inside the AX or paste call, still flags the kept transcript.
        let insertedWords: Bool
        if case .inserted = insertion?.outcome {
            insertedWords = true
        } else {
            insertedWords = false
        }
        // A refusal at a password field wins over a late Esc: the previous transcript stays as it was (D1, D4). The
        // Esc already settled the session as cancelled in the machine, which ignores the settle below, so the
        // refusal is published here and replaces the cancelled outcome and notice.
        if session.cancelled, session.refusedSecure {
            settledSignal(session.number, outcome: outcome)
        }
        if session.cancelled, !insertedWords, !session.refusedSecure {
            if let current = lastTranscript, !current.cancelled {
                lastTranscript = LastTranscript(
                    text: current.text, rawText: current.rawText, language: current.language, time: current.time,
                    cancelled: true, sessionID: current.sessionID)
            }
            outcome = .cancelled
        }
        historySettled(session, outcome, field: insertion?.confirmedField)
        if session.landedAt == nil { feed(.settled(session.number, outcome)) }
        logDone(session, outcome: outcome, insertion: insertion)
    }

    /// Hands a command's words to the app, spelled with the session's glossary, and settles it (add-voice-commands
    /// D2). No cleanup, snippet, history, Last Transcript, learning or insertion. A password field at key-down or
    /// release refuses it, and a late Esc drops the words.
    private func deliverCommand(_ session: Session, result: SessionResult) async {
        let secure = await session.releaseCheck?.value
        _ = await session.contextRead?.value
        var outcome = DictationOutcome.command
        if session.cancelled {
            outcome = .cancelled
        } else if let secure {
            outcome = refuseSecure(session, secure)
        } else {
            switch result {
            case .failure(let failure):
                outcome = .failed(failure)
            case .transcript(let transcript):
                session.engine = transcript.engine
                let heard = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let answers = commonWords.answers(for: SnapPass.lookupWords(heard), language: session.language)
                let words = SnapPass.apply(
                    heard, glossary: session.glossary, commonWords: session.commonWords.merging(answers)
                ).text
                if words.isEmpty {
                    outcome = .failed(.nothingHeard)
                } else {
                    onCommand?(CommandUtterance(sessionID: session.id, words: words, language: session.language))
                }
            }
        }
        feed(.settled(session.number, outcome))
        logDone(session, outcome: outcome, insertion: nil)
    }

    /// Waits for the jobs ahead on the insertion queue (a voice command's write, Paste Last), then holds it. Logs codes
    /// and milliseconds only.
    private func waitForTurn() async {
        let started = clock.now
        await inserter.queue.enter(.dictation)
        let waited = clock.now - started
        let milliseconds = waited.components.seconds * 1000 + waited.components.attoseconds / 1_000_000_000_000_000
        HaloLog.app.notice("dictation insert waited reason=queue ms=\(milliseconds, privacy: .public)")
    }

    /// Refuses a dictation whose target is a password field (fix-secure-field-history D1): history gets `discarded`,
    /// never the words, and the last transcript stays as it was.
    private func refuseSecure(_ session: Session, _ target: InsertionTarget?) -> DictationOutcome {
        session.refusedSecure = true
        historyEnded(session, keepingAudio: false)
        return .failed(.notInserted(.secureField, appName: target?.app.name))
    }

    /// The frontmost target at release or Esc (or the key-down app's, when nothing is frontmost), read for the password field
    /// check (fix-secure-field-history D1). Nil while Halo's own field has the focus: the words go there and it is never
    /// a password field, so the app under Quick Ask is not read (add-ask D44).
    private func releaseTarget(start: InsertionTarget?) async -> InsertionTarget? {
        // A focused note editor of Halo's own is never a password field and takes no target read (add-notes-editor D8).
        guard inProcessTarget?() == nil, inserter.ownTarget() == nil, let app = frontmost() ?? start?.app else {
            return nil
        }
        return await InsertionTarget.capture(
            app: app, readFocus: typingAllowed(app), accessibility: accessibility, ownWindow: inserter.ownWindow)
    }

    /// Whether cleanup sent a model request, the only step long enough for the focus to move before insertion.
    static func askedTheModel(_ cleaned: CleanedTranscript) -> Bool {
        cleaned.route == .model
            || [.guardTripped, .deadline, .modelFailed, .serviceUnavailable].contains(cleaned.reason)
    }

    /// Keeps the text Halo inserts and the raw words for Paste Last and the "as Spoken" alternates.
    private func keep(
        _ personalized: PersonalizedText, language: DictationLanguage, session: Session, cancelled: Bool
    ) {
        let text = personalized.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        lastTranscriptDisposition = cancelled ? .available : .pending
        lastTranscript = LastTranscript(
            text: text, rawText: personalized.rawText, language: language, time: Date(), cancelled: cancelled,
            sessionID: session.id)
    }

    /// Cleans the snapped text for the app it goes to (add-dictation-cleanup D9) with the session's glossary for
    /// snap 2, the glossary lock and the casing pass (add-personalization D7), and keeps the result for the done line.
    private func clean(
        _ text: String, language: DictationLanguage, session: Session, bundleID: String?, context: CaretContext?,
        glossary: Glossary, commonWords: CommonWords
    ) async -> CleanedTranscript {
        // Halo took the period off the text this dictation goes on from: cleanup reads it as if it were there.
        let repaired = context.flatMap { caret in
            droppedPeriod.flatMap { $0.repairs(context: caret, newText: text) ? $0.repaired(caret) : nil }
        }
        var cleaned = await DictationCleanup.run(
            text: text, language: language, bundleID: bundleID, context: repaired ?? context,
            settings: cleanupSettings, cleaner: cleaner, lowPower: lowPower(), clock: clock, glossary: glossary,
            commonWords: commonWords)
        cleaned.periodRepaired = repaired != nil
        session.cleaned = cleaned
        return cleaned
    }

    /// The D5 conditions for the caret context in the one context read: cleanup and Match the text around the cursor
    /// are on, typing is allowed for the target, the field is not secure, and the target is neither a terminal nor a
    /// rules-only app.
    private func readsCaretContext(_ target: InsertionTarget) -> Bool {
        guard cleanupSettings.enabled, cleanupSettings.matchContext, typingAllowed(target.app),
            let element = target.element, !element.isSecure, target.appClass != .terminal
        else { return false }
        return !CleanupRouting.isRulesOnly(
            bundleID: target.app.bundleID, effectiveList: cleanupSettings.effectiveRulesOnly)
    }

    /// The caret context of the session's context read, only when it was read from the element the text goes to.
    private func caretContext(of session: Session, insertingInto target: InsertionTarget?) async -> CaretContext? {
        guard let token = target?.element?.token, let read = await session.contextRead?.value, let caret = read.caret,
            session.readToken == token
        else { return nil }
        return CaretContext(before: caret.before, after: caret.after, elementToken: String(token.rawValue))
    }

    /// Swaps the last transcript's text when it came from session `id`, so Paste Last pastes the text the user chose
    /// in Dictations (add-dictation-history D7). Language, time and the cancelled flag stay.
    public func replaceLastTranscript(id: UUID, text: String) {
        guard lastTranscript?.sessionID == id else { return }
        lastTranscript?.text = text
    }

    /// A retry result is current only while its own failure is still the last outcome and no dictation is active.
    public func canFinishRetry(sessionID: UUID) -> Bool {
        machine.snapshot.isIdle && lastOutcomeSessionID == sessionID && lastOutcome == .failed(.transcriptionFailed)
    }

    /// Acknowledge adoption only after the retried words become the last transcript for Paste Last.
    public func adoptRetriedTranscript(_ transcript: LastTranscript) -> Bool {
        guard let session = transcript.sessionID, canFinishRetry(sessionID: session) else { return false }
        lastTranscriptDisposition = .available
        lastTranscript = transcript
        lastOutcome = nil
        lastOutcomeDate = nil
        lastOutcomeSessionID = nil
        return true
    }

    // MARK: Personalization (add-personalization D1, D6, D8, D9)

    /// The one context read, after the target read and only behind D8's gates; then, on the main actor, the names on
    /// screen join the session glossary. Ends by marking the glossary complete, which may send the vocabulary.
    private func contextRead(_ session: Session, target: InsertionTarget?) async -> ContextRead? {
        defer {
            session.glossaryComplete = true
            sendVocabulary(session)
        }
        // Halo's own text view takes the words in process with no context read (add-notes-editor D8). A command's
        // words go to no field, so it reads nothing (add-voice-commands D2).
        guard !session.isCommand, let target, let element = target.element, inserter.ownTarget() == nil else {
            return nil
        }
        let record = learningRecord(for: target)
        var options = contextOptions(for: target)
        guard !options.isEmpty else { return nil }
        options.learn = record != nil
        if record != nil { insertionRecord = nil }
        session.counts.contextRead = true
        let signposter = HaloLog.signposter
        let interval = signposter.beginInterval("contextRead", id: signposter.makeSignpostID())
        let read = await accessibility.contextRead(token: element.token, window: element.window, options: options)
        signposter.endInterval("contextRead", interval)
        if session.isCommand {
            // It became a command during the read: the result is dropped, and the record waits for the next dictation.
            insertionRecord = insertionRecord ?? record
            return nil
        }
        session.readToken = element.token
        session.readResult = read
        if options.screenNames {
            let candidates = ScreenNames.candidates(
                windowTitle: read.windowTitle, around: read.around, thread: read.thread)
            let answers = commonWords.answers(for: candidates, language: session.language)
            let names = ScreenNames.extract(
                windowTitle: read.windowTitle, around: read.around, thread: read.thread, commonWords: answers)
            session.glossary = session.glossary.adding(screenNames: names)
            session.commonWords = session.commonWords.merging(answers)
        }
        if let record, let region = read.fieldRegion { learn(session, from: region, record: record) }
        return read
    }

    /// The insertion record when this key-down is in the same app and element, within the window, with learning on;
    /// a record for another app, an expired one or one kept while learning is off is dropped (D12).
    private func learningRecord(for target: InsertionTarget) -> InsertionRecord? {
        guard let record = insertionRecord else { return nil }
        guard personalization.learn, clock.now - record.time <= Self.learnWindow, record.pid == target.app.pid else {
            insertionRecord = nil
            return nil
        }
        return record.token == target.element?.token ? record : nil
    }

    /// Finds the inserted text again between its anchors and reports what the user changed in it (D12).
    private func learn(_ session: Session, from region: String, record: InsertionRecord) {
        session.counts.learnRead = true
        guard let edited = LearnRules.locate(record: record.text, fieldRegion: region) else { return }
        cleanupSettings.reportStyle(
            of: record.dictationID, inserted: record.text.inserted, edited: edited, style: record.style)
        let words = SnapPass.lookupWords(record.text.inserted).union(SnapPass.lookupWords(edited))
        let answers = commonWords.answers(for: words, language: session.language)
        let pairs = LearnRules.pairs(
            inserted: record.text.inserted, edited: edited, commonWords: answers,
            tombstones: session.glossary.tombstones)
        if !pairs.isEmpty { learned(record.dictationID, pairs) }
    }

    /// Keeps the one insertion record after a verified insertion into the element the context read read, with the
    /// text around the caret as anchors (D12).
    private func remember(_ session: Session, words: String, target: InsertionTarget, outcome: DictationOutcome) {
        guard case .inserted(.verified) = outcome, personalization.learn, let token = session.readToken,
            token == target.element?.token, let read = session.readResult, let around = read.around,
            let caret = read.aroundCaret
        else { return }
        let units = Array(around.utf16)
        let caretAt = min(max(caret, 0), units.count)
        let before = ContextReadWalker.whole(
            Array(units[max(0, caretAt - Self.anchorLength)..<caretAt]), caretAt: 0)
        let after = ContextReadWalker.whole(
            Array(units[caretAt..<min(units.count, caretAt + Self.anchorLength)]), caretAt: 0)
        insertionRecord = InsertionRecord(
            dictationID: session.id, pid: target.app.pid, token: token,
            text: LearnRecord(inserted: words, anchorBefore: before.text, anchorAfter: after.text), time: clock.now,
            style: cleanupSettings.insertedStyle(
                session.cleaned, language: session.language, snippets: session.counts.snippets))
    }

    /// D8's gates: typing is allowed, not a password field, a terminal, Halo or a browser's own fields (its address
    /// and search bars, outside any web page). Cleanup's caret context follows D5's conditions; the other fields need
    /// a trusted target and their settings on.
    private func contextOptions(for target: InsertionTarget) -> ContextReadOptions {
        let app = target.app
        guard let bundleID = app.bundleID, typingAllowed(app), !target.isSecure, target.appClass != .terminal,
            app.pid != inserter.ownWindow.pid,
            !Self.browserBundleIDs.contains(bundleID) || target.element?.hasWebAreaAncestor == true
        else { return ContextReadOptions() }
        let caret = readsCaretContext(target)
        guard trusted(bundleID) else { return ContextReadOptions(caret: caret) }
        let names = personalization.screenNames
        return ContextReadOptions(
            caret: caret, around: names || personalization.learn, screenNames: names,
            thread: names && Self.threadApps.contains(bundleID))
    }

    /// Sends the boost vocabulary once the session glossary is complete and the service has begun the session, and
    /// never after key-up (D6). English with a boostable dictionary term only.
    private func sendVocabulary(_ session: Session) {
        guard session.glossaryComplete, session.engine != nil, !session.vocabularyClosed, session.vocabulary == nil
        else { return }
        let terms = BoostVocabulary.make(glossary: session.glossary, language: session.language)
        guard !terms.isEmpty else { return }
        session.counts.boosted = terms.count
        let request = BoostVocabularyRequest(sessionID: session.id, terms: terms)
        session.vocabulary = Task { [transcriber] in await transcriber.setVocabulary(request) }
    }

    /// D1 steps 3 to 7 on the main actor: waits for the context read so names on screen apply, looks up the
    /// transcript's words, then reverts tombstoned CTC changes, snaps, cleans for `bundleID` with the caret context
    /// and the session glossary (D7, D21), and expands snippets. The `snap` interval spans all of it; cleanup has its
    /// own `cleanup` interval inside.
    private func personalize(
        _ session: Session, _ transcript: Transcript, bundleID: String?, context: CaretContext?
    ) async -> PersonalizedText {
        _ = await session.contextRead?.value
        // A moved target is cleaned again, and a snippet alone is not cleaned at all: neither keeps an earlier repair.
        session.cleaned = nil
        let signposter = HaloLog.signposter
        let interval = signposter.beginInterval("snap", id: signposter.makeSignpostID())
        let lookups =
            session.glossary.isEmpty
            ? CommonWords()
            : commonWords.answers(for: SnapPass.lookupWords(transcript.text), language: session.language)
        let (glossary, words, language) = (session.glossary, session.commonWords.merging(lookups), transcript.language)
        let result = await DictationPersonalization.run(
            transcript: transcript, glossary: glossary, commonWords: words, snippets: session.snippets,
            variables: SnippetVariables(date: Date(), clipboard: nil), clipboard: snippetClipboard
        ) { [weak self] text in
            guard let self else { return CleanStep.identity(text) }
            let cleaned = await clean(
                text, language: language, session: session, bundleID: bundleID, context: context,
                glossary: glossary, commonWords: words)
            return CleanStep(text: cleaned.text, ruleText: cleaned.ruleText, modelRan: cleaned.route == .model)
        }
        signposter.endInterval("snap", interval)
        session.counts.ctcHits = result.ctcHits
        session.counts.snapHits = result.snapHits
        session.counts.snippets = result.snippets
        session.counts.snippetFallback = result.snippetFallback
        return result
    }

    // MARK: History hand-off (add-dictation-history D3)

    /// The session's non-empty raw words and their cleanup, before insertion (add-dictation-cleanup D11): the cleaned
    /// text is the text Halo inserts, with the raw text and the replacement log (add-personalization D10, D23). A
    /// dictation that cleans to nothing keeps its raw words as the text.
    private func historyTranscribed(
        _ session: Session, _ transcript: Transcript, words: String, personalized: PersonalizedText
    ) {
        guard session.journal == .recording else { return }
        session.journal = .transcribed
        var kept = transcript
        kept.text = words
        let fields = session.cleaned?.historyFields
        let shown = personalized.text.trimmingCharacters(in: .whitespacesAndNewlines)
        history.transcribed(
            session.id,
            DictationHistoryText(
                transcript: kept, cleanedText: shown.isEmpty ? personalized.rawText : shown,
                cleanupModel: fields?.cleanupModel, cleanupMilliseconds: fields?.cleanupMilliseconds,
                rawText: personalized.rawText, replacements: personalized.replacements))
    }

    /// How a transcribed session ended.
    private func historySettled(_ session: Session, _ outcome: DictationOutcome, field: DictationField? = nil) {
        guard session.journal == .transcribed else { return }
        session.journal = .ended
        let group = fieldGroups.record(field, session: session.number)
        history.settledWithFieldGroup(session.id, outcome, group)
    }

    /// A session with no words: its journaled audio is kept to transcribe later when `keepingAudio` (a failure),
    /// otherwise dropped.
    private func historyEnded(_ session: Session, keepingAudio: Bool) {
        guard session.journal == .recording else { return }
        session.journal = .ended
        _ = fieldGroups.record(nil, session: session.number)
        if keepingAudio, session.journaled > 0 {
            history.untranscribed(session.id)
        } else {
            history.discarded(session.id)
        }
    }

    /// The words reached the field (or the clipboard): the state shows it at once, before an unverified restore's
    /// wait.
    private func landed(_ session: Session, outcome: DictationOutcome) {
        session.landedAt = clock.now
        if let stopped = session.stoppedAt, let landed = session.landedAt, session.samples > 0 {
            let audioSeconds = Double(session.samples) / 16_000
            let elapsed =
                Double((landed - stopped).components.seconds)
                + Double((landed - stopped).components.attoseconds) / 1e18
            if audioSeconds > 0, elapsed > 0 {
                measuredRealtimeFactor = elapsed / audioSeconds
            }
        }
        if let state = session.endToInsert {
            HaloLog.signposter.endInterval("endOfSpeechToInserted", state)
            session.endToInsert = nil
        }
        feed(.settled(session.number, outcome))
    }

    /// D7's focus-change rule for a locked session: with no text element at the start there is nothing to protect;
    /// web and Chromium compare the app and the window (their leaf elements are rebuilt); others the app and the
    /// element.
    static func focusChanged(from start: InsertionTarget?, to now: InsertionTarget) -> Bool {
        guard let start, start.hasTextField else { return false }
        guard start.app.pid == now.app.pid else { return true }
        switch start.appClass {
        case .web, .chromium: return start.element?.window != now.element?.window
        case .native, .terminal, .other: return start.element?.token != now.element?.token
        }
    }

    /// Whether the target moved during a model request: another app, or (by D7's rule) another window for web and
    /// Chromium, whose leaf elements are rebuilt in place, and another element elsewhere.
    static func targetMoved(from before: InsertionTarget, to fresh: InsertionTarget) -> Bool {
        guard before.app.pid == fresh.app.pid else { return true }
        switch before.appClass {
        case .web, .chromium: return before.element?.window != fresh.element?.window
        case .native, .terminal, .other: return before.element?.token != fresh.element?.token
        }
    }

    /// Typing is allowed for this app: every app, or a chosen app on 27.3 (D8).
    private func typingAllowed(_ app: FrontmostApp) -> Bool {
        switch scope() {
        case .full: true
        case .chosenAppsOnly: app.bundleID.map(trusted) ?? false
        case .notGranted: false
        }
    }

    // MARK: Signals and outcomes

    private func keyDownSignal(_ number: SessionNumber) {
        guard let session = sessions[number] else { return }
        outcomeTimer?.cancel()
        outcomeTimer = nil
        shownOutcome = nil
        announcer.keyDown()
        publish(keyDownSignal(for: session))
    }

    private func keyDownSignal(for session: Session) -> DictationSignal {
        .keyDown(sessionID: session.id, uptimeNanoseconds: timebase.nanoseconds(session.keyMachTime))
    }

    private func settledSignal(_ number: SessionNumber, outcome: DictationOutcome) {
        guard let session = sessions[number] else { return }
        publishSettled(session, outcome: outcome)
        guard !session.delivering else { return }
        logDone(session, outcome: outcome, insertion: nil)
        sessions[number] = nil
    }

    /// Publishes the settle and shows its outcome.
    private func publishSettled(_ session: Session, outcome: DictationOutcome) {
        if lastTranscript?.sessionID == session.id {
            if case .failed(.notInserted(.secureField, _)) = outcome {
                lastTranscriptDisposition = .passwordField
            } else {
                lastTranscriptDisposition = .available
            }
        }
        let endToInsert = endToInsertMilliseconds(session)
        let signal = DictationSignal.settled(
            sessionID: session.id, outcome: outcome, endToInsertMilliseconds: endToInsert, engine: session.engine,
            cleanupModel: session.cleaned?.modelID)
        onBackgroundWorkSignal?(signal)
        publish(signal)
        if session.isCommand, outcome != .command { onCommandEnded?(session.id, outcome) }
        // A command leaves the last dictation's outcome, which Paste Last and the dial read, as it was.
        if !session.isCommand { recordOutcome(outcome, session: session.id) }
        switch outcome {
        case .inserted(let verification): show(.inserted(verification, appName: session.appName))
        case .failed(let failure): show(.failed(failure))
        case .cancelled: announcer.cancelled()
        case .discarded, .command: break
        }
    }

    /// `session` is nil for a rejected Paste Last write, which no dictation session owns.
    private func recordOutcome(_ outcome: DictationOutcome, session: UUID?) {
        lastOutcome = outcome
        lastOutcomeDate = Date()
        lastOutcomeSessionID = session
        switch outcome {
        case .failed(.notInserted(.pasteboardRejected, _)): pasteboardRejectionID = UUID()
        case .failed(.notInserted(.quitting, _)) where session == nil: pasteboardRejectionID = UUID()
        default: break
        }
    }

    /// Shows an inserted or failed outcome for 1.5 s (D10).
    private func show(_ outcome: DictationState) {
        shownOutcome = outcome
        outcomeTimer?.cancel()
        outcomeTimer = Task { [weak self, clock] in
            await clock.sleep(for: Self.outcomeDisplay)
            guard !Task.isCancelled, let self else { return }
            shownOutcome = nil
            outcomeTimer = nil
            refreshState()
        }
    }

    private func publish(_ signal: DictationSignal) {
        for continuation in subscribers.values { continuation.yield(signal) }
    }

    private func endToInsertMilliseconds(_ session: Session) -> Int? {
        guard let stoppedAt = session.stoppedAt, let landedAt = session.landedAt else { return nil }
        let parts = (landedAt - stoppedAt).components
        return Int((Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15).rounded())
    }

    // MARK: Logging (D15)

    /// One line per session, public codes only: never text, its length, app names, bundle ids or device names.
    private func logDone(_ session: Session, outcome: DictationOutcome, insertion: InsertionResult?) {
        // Intervals a session never reached (no audio, nothing landed) end with it.
        if let state = session.keyToAudio { HaloLog.signposter.endInterval("keyToAudio", state) }
        if let state = session.endToInsert { HaloLog.signposter.endInterval("endOfSpeechToInserted", state) }
        session.keyToAudio = nil
        session.endToInsert = nil
        // Codes only: how long a command was says something about its words (add-voice-commands D15).
        if session.isCommand {
            let codes = Self.codes(outcome)
            HaloLog.app.notice(
                "command heard outcome=\(codes.outcome, privacy: .public) reason=\(codes.reason, privacy: .public)")
            return
        }
        lastPersonalization = session.counts
        let line = Self.doneLine(
            mode: session.mode, outcome: Self.codes(outcome), insertion: insertion, engine: session.engine,
            audioMilliseconds: session.samples / 16, endToInsertMilliseconds: endToInsertMilliseconds(session),
            pauses: session.pauses, cleanup: session.cleaned, personalization: session.counts)
        HaloLog.app.notice("\(line, privacy: .public)")
    }

    /// The D15 `dictation done` line from codes and numbers only; the Debug insert-after-transcribe run
    /// (`SpeechDebugTrigger`) logs the same line. The cleanup codes are `none` when no transcript was cleaned
    /// (add-dictation-cleanup D9).
    public static func doneLine(
        mode: DictationMode, outcome: (outcome: String, reason: String), insertion: InsertionResult?,
        engine: SpeechEngineID?, audioMilliseconds: Int, endToInsertMilliseconds: Int?, pauses: Int,
        cleanup: CleanedTranscript? = nil, personalization: PersonalizationCounts = PersonalizationCounts()
    ) -> String {
        "dictation done mode=\(mode.rawValue) outcome=\(outcome.outcome) reason=\(outcome.reason)"
            + " route=\(insertion?.route.code ?? "none") class=\(insertion?.appClass.rawValue ?? "none")"
            + " verify=\(insertion?.verify.rawValue ?? "none") restore=\(insertion?.restore.rawValue ?? "none")"
            + " receipt=\(insertion?.receipt == true ? "yes" : "no") engine=\(engine?.rawValue ?? "none")"
            + " audioMs=\(audioMilliseconds) endToInsertMs=\(endToInsertMilliseconds.map(String.init) ?? "none")"
            + " pauses=\(pauses) cleanup=\(cleanup?.route.rawValue ?? "none")"
            + " cleanupReason=\(cleanup?.reason.rawValue ?? "none") cleanupTrip=\(cleanup?.trip?.rawValue ?? "none")"
            + " cleanupMs=\(cleanup?.milliseconds.map(String.init) ?? "none") "
            + personalization.doneFields + " " + (cleanup?.styleFields ?? "kind=none period=none")
    }

    /// The `outcome=` and `reason=` codes.
    public static func codes(_ outcome: DictationOutcome) -> (outcome: String, reason: String) {
        switch outcome {
        case .inserted: ("inserted", "none")
        case .cancelled: ("cancelled", "none")
        case .discarded: ("discarded", "none")
        case .command: ("command", "none")
        case .failed(.copiedInstead(let reason, _)): ("copied", reason.rawValue)
        case .failed(.notInserted(let reason, _)): ("notInserted", reason.rawValue)
        case .failed(.microphoneUnavailable): ("failed", "microphoneUnavailable")
        case .failed(.noSpeechEngine): ("failed", "noSpeechEngine")
        case .failed(.transcriptionFailed): ("failed", "transcriptionFailed")
        case .failed(.nothingHeard): ("failed", "nothingHeard")
        }
    }
}
