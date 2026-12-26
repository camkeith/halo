import Foundation
import HaloCore

/// The onboarding steps (design.md D4, D12). Welcome and Complete are unnumbered. A later change adds a step as
/// one case, one view and one line in the App's flow.
public enum OnboardingStep: String, Sendable, Equatable, CaseIterable, Codable {
    case welcome, microphone, typing, hotkey, tryIt, shortcuts, anywhere, complete
}

/// A permission step's state (DESIGN.md "Row states", design.md D5).
public enum PermissionPhase: String, Sendable, Equatable, CaseIterable {
    case notRequested, waiting, granted, chosenAppsOnly, denied, stale

    /// The permission row's accessibility value and words.
    public var valueText: String {
        switch self {
        case .notRequested: "Not allowed yet"
        case .waiting: "Waiting for macOS"
        case .granted: "Allowed"
        case .chosenAppsOnly: "Chosen apps only"
        case .denied: "Not allowed"
        case .stale: "Not detected yet"
        }
    }

    var status: HealthStatus {
        switch self {
        case .granted, .chosenAppsOnly: .ready
        case .denied: .attention
        case .notRequested, .waiting, .stale: .pending
        }
    }
}

/// The microphone proof after the grant (design.md D10).
public enum MicrophonePhase: String, Sendable, Equatable, CaseIterable {
    case listening, heard, noSound, noDevice
}

/// What the Globe key does on its own; raw values match HaloPlatform's `GlobeKeyAction` (design.md D5, D10).
public enum GlobeKey: String, Sendable, Equatable, CaseIterable {
    case doNothing, changeInputSource, emojiAndSymbols, startDictation, systemDefault
    /// The store edition does not read the setting, so its advice is a check (add-macos-testflight D10).
    case notRead

    /// The Globe key advice Try it and Settings show while the key's action is not Do Nothing; nil for Do Nothing.
    public var advice: String? {
        let action: String
        switch self {
        case .doNothing: return nil
        case .changeInputSource: action = "Your Globe key switches input sources."
        case .emojiAndSymbols: action = "Your Globe key opens Emoji & Symbols."
        case .startDictation: action = "Your Globe key starts Apple Dictation."
        case .systemDefault: action = "Your Globe key may open Emoji or switch input sources."
        case .notRead: return "If Fn opens Emoji or switches input sources, set your Globe key to Do Nothing."
        }
        return "\(action) Set it to Do Nothing to use Fn with Halo."
    }
}

/// Why Try it waits for the speech engine, from the ledger (design.md D10 "Readiness"). `engine` is the display
/// name of the engine Try it will use, so the line matches its ledger row (add-model-self-test D9).
public enum WaitReason: Sendable, Equatable {
    /// How the engine's check failed: `couldNotStart` for a load failure or timeout, `didNotPass` for the rest.
    public enum Failure: Sendable, Equatable, CaseIterable {
        case couldNotStart, didNotPass
    }

    case notDownloaded, queued, downloading, verifying, downloadPaused, languageUnavailable
    case loading(engine: String)
    case downloadFailed, serviceUnavailable
    case engineFailed(engine: String, failure: Failure)

    var headline: String {
        switch self {
        case .notDownloaded: "Set up speech recognition."
        case .downloadPaused: "Speech download paused."
        case .queued: "Speech download queued."
        case .verifying: "Verifying the speech model."
        case .downloading: "Downloading the speech model."
        case .loading: "Getting speech ready."
        case .languageUnavailable: "Language unavailable."
        case .serviceUnavailable: "Speech recognition isn't responding."
        case .downloadFailed, .engineFailed: "The speech model needs another try."
        }
    }

    public var line: String {
        switch self {
        case .notDownloaded: "Download the speech model from Hugging Face to dictate on this Mac, or skip this step."
        case .downloadPaused: "The speech model download is paused."
        case .serviceUnavailable: "Try again to check the speech service on this Mac, or skip this step."
        case .languageUnavailable: "Apple Speech isn't available for this language on this Mac."
        case .queued: "Halo will start the download automatically. You can skip this step."
        case .verifying: "Halo is checking the downloaded files. You can skip this step."
        case .downloading: "You can skip this step while the download continues."
        case .loading(let engine): "\(engine) is starting on this Mac. The first start takes up to a minute."
        case .downloadFailed: "The speech model didn't download. Try Again starts the download again."
        case .engineFailed(let engine, .couldNotStart): "\(engine) couldn't start on this Mac."
        case .engineFailed(let engine, .didNotPass): "\(engine) didn't pass its check on this Mac."
        }
    }
}

/// The Try it step's state (design.md D10, D13).
public enum TryPhase: Sendable, Equatable {
    case microphoneNeeded(denied: Bool)
    /// The Microphone is allowed but no input device is usable, so nothing can record.
    case noInputDevice, inputFailed
    case waitingForModel(WaitReason)
    case ready
    /// `level` in dBFS, `elapsed` in seconds.
    case listening(level: Double, elapsed: Double, handsFree: Bool)
    case writing
    /// `hallmark` from `hallmark(engine:cleanup:seconds:)`; `caption` from `fallbackCaption(engine:)` while
    /// Ultra loads; `spoken` the words as spoken when cleanup changed them, shown under the result (add-dictation-cleanup D15).
    case result(text: String, hallmark: String, caption: String?, spoken: String? = nil)
    /// One of the three message lines below.
    case message(String)

    public static let tooShortMessage = "Hold the key while you speak."
    public static let silenceMessage = "Halo didn't catch any words. Hold a little longer and speak up."
    public static let failureMessage = "Halo couldn't transcribe that. Try again."

    /// "on this Mac · Parakeet Ultra · 0.07 s": place first, then the engine and the measured seconds. `cleanup`
    /// names the cleanup model when its output was used ("on this Mac · Parakeet Ultra · S1-mini · 0.18 s",
    /// add-dictation-cleanup D15); the seconds then cover transcription and cleanup.
    public static func hallmark(engine: String, cleanup: String? = nil, seconds: Double) -> String {
        let models = [engine, cleanup].compactMap { $0 }.joined(separator: " · ")
        return "on this Mac · \(models) · \(String(format: "%.2f", seconds)) s"
    }

    /// The line under a cleaned result: the words before cleanup.
    public static func spokenLine(_ spoken: String) -> String { "You said: \u{201C}\(spoken)\u{201D}" }

    public static func fallbackCaption(engine: String) -> String {
        "Parakeet Ultra is still loading, so \(engine) wrote this. Try again in a moment."
    }

    /// "0:02.4": minutes, seconds and tenths.
    public static func timerText(_ elapsed: Double) -> String {
        let tenths = Int((max(0, elapsed) * 10).rounded(.down))
        return String(format: "%d:%02d.%d", tenths / 600, (tenths / 10) % 60, tenths % 10)
    }
}

/// What the Any app step shows (add-dictation design.md D12, D14): it follows the global dictation in another app.
public enum AnywherePhase: Sendable, Equatable {
    /// The hotkey works: hold the key in another app.
    case ready
    /// `app` is the target's name; `elapsed` in seconds.
    case listening(app: String?, elapsed: Double)
    case writing
    /// `hallmark` from `TryPhase.hallmark(engine:cleanup:seconds:)`; nil when the time was not measured.
    case typed(app: String, verified: Bool, hallmark: String?)
    /// Typing into apps is off, so the words went to the clipboard.
    case copied(app: String)
    case message(AnywhereMessage)
    /// Hotkey listening is not ready: Input Monitoring with the guide.
    case hotkeyOff
    /// Listening reads ready but no key event arrived from another app (D12 "Not noticed").
    case notNoticed
    case microphoneNeeded(denied: Bool)
    case waitingForModel(WaitReason)
}

/// The Any app step's messages (D14). `key` is the dictation key's name ("Fn", or "Control and Option").
public enum AnywhereMessage: Sendable, Equatable {
    case noTextField, ownWindow, secureField, couldNotType
    case appNotAllowed(app: String)
    case tooShort, nothingHeard, transcriptionFailed
    /// The status item's notices (D14) for the words held for Paste Last and the waiting failures.
    case focusChanged, pausedTooLong, interrupted, pasteboardRejected, quitting, microphoneUnavailable, noEngine

    public func text(key: String) -> String {
        switch self {
        case .noTextField:
            "Halo didn't find a text field there. Click into one, then hold \(key) again. Your words are on the "
                + "clipboard."
        case .ownWindow:
            "That was Halo's own window. Switch to another app, click into a text field, then hold \(key)."
        case .secureField: "That's a password field, so Halo didn't type your words there or keep them."
        case .couldNotType where HaloEdition.isAppStore: "Halo copied your words. Press ⌘V to paste."
        case .couldNotType: "Halo couldn't type there, so it copied your words. Press ⌘V to paste."
        case .appNotAllowed(let app):
            "\(app) isn't one of the apps Halo may type into, so Halo copied your words. Press ⌘V to paste."
        case .tooShort: TryPhase.tooShortMessage
        case .nothingHeard: TryPhase.silenceMessage
        case .transcriptionFailed: TryPhase.failureMessage
        case .focusChanged: "Not inserted: you switched apps. Use Paste Last Transcript."
        case .pausedTooLong: "Paused too long, so not inserted. Use Paste Last Transcript."
        case .interrupted: "Interrupted by sleep. Use Paste Last Transcript."
        case .pasteboardRejected: "Couldn't write to the clipboard. Use Paste Last Transcript."
        case .quitting: "Halo was quitting, so not inserted. Use Paste Last Transcript."
        case .microphoneUnavailable: "Microphone unavailable."
        case .noEngine: "The speech model isn't ready yet."
        }
    }
}

/// The guide panel in its Any app mode (D12, D14): the step's phase line, the hallmark after a typed dictation,
/// and Back to Halo. `listening` sets the line's leading "Listening" in gold.
public struct AnywherePanelContent: Sendable, Equatable {
    public var line: String
    public var listening: Bool
    public var hallmark: String?

    public init(line: String, listening: Bool = false, hallmark: String? = nil) {
        self.line = line
        self.listening = listening
        self.hallmark = hallmark
    }

    public static let backToHaloTitle = "Back to Halo"
}

/// One model on the plate's ledger (design.md D8; the check states are add-model-self-test D8).
public struct LedgerRow: Sendable, Equatable, Identifiable {
    public enum Phase: Sendable, Equatable {
        case notDownloaded(totalBytes: Int64)
        /// The download is queued.
        case queued(totalBytes: Int64)
        case downloading(completed: Int64, total: Int64, bytesPerSecond: Double?, secondsLeft: Double?)
        case verifying
        /// Verified, waiting for its check on this Mac.
        case checkQueued
        /// The check's own work began at `since`.
        case checking(since: Date)
        case ready(hallmark: String)
        /// The download failed: Try Again downloads again.
        case failed(message: String)
        /// The files are verified but the model did not pass its check: Check Again, and the fallback button when
        /// `fallbackTitle` is set. `fallbackChecking` is when the fallback's own check began, while it runs.
        case checkFailed(message: String, fallbackTitle: String?, fallbackChecking: Date?)
    }

    /// The model id, passed back to `retryModel`, `toggleModel`, `checkModelAgain` and `useFallback`.
    public var id: String
    public var name: String
    public var phase: Phase
    /// A short job name ("Dictation", "Cleanup"). Empty on rows built before a role was known.
    public var role: String
    /// Whether this not-yet-downloaded model is in the checklist selection.
    public var checked: Bool
    /// Seconds a passed check measured on this Mac; nil when nothing was measured.
    public var seconds: Double?
    /// The check timed the cleanup model's answer rather than end of speech to text.
    public var cleanup: Bool
    /// The row keeps its sentence but shows no Check Again or fallback button, because the step's own buttons
    /// offer them (Try it while it waits on this row's failed check).
    public var actionsHidden = false

    public init(
        id: String, name: String, phase: Phase, role: String = "", checked: Bool = true, seconds: Double? = nil,
        cleanup: Bool = false
    ) {
        self.id = id
        self.name = name
        self.phase = phase
        self.role = role
        self.checked = checked
        self.seconds = seconds
        self.cleanup = cleanup
    }

    /// "0.07 s": the measured time of a ready row.
    public var measured: String? {
        guard case .ready = phase, let seconds else { return nil }
        return ModelCheckCopy.seconds(seconds)
    }

    /// The help tag of a ready row with a measured time.
    public var help: String? {
        guard case .ready = phase, let seconds else { return nil }
        return ModelCheckCopy.passedHelp(seconds: seconds, cleanup: cleanup)
    }

    /// When the row draws the check track: its own check, or its fallback's while that runs.
    public var checkingSince: Date? {
        switch phase {
        case .checking(let since): since
        case .checkFailed(_, _, let fallback?): fallback
        default: nil
        }
    }

    /// The control on the row's trailing side: a failed download offers Try Again (download again), a failed
    /// check offers Check Again and never Try Again, and a model on this Mac offers removal, with the check glyph
    /// once it is ready.
    public enum Control: Sendable, Equatable {
        case none, tryAgain, checkAgain
        /// The glyph says where the model stands: the ready check only once its check passed, the pending glyph while
        /// it waits or is checked.
        case remove(HealthStatus)
    }

    public var control: Control {
        if actionsHidden { return .none }
        return switch phase {
        case .failed: .tryAgain
        case .checkFailed: .checkAgain
        case .ready: .remove(.ready)
        case .checkQueued, .checking: .remove(.pending)
        case .notDownloaded, .queued, .downloading, .verifying: .none
        }
    }

    /// The fallback button's title, while no fallback check is running.
    public var fallbackTitle: String? {
        guard !actionsHidden, case .checkFailed(_, let title?, nil) = phase else { return nil }
        return title
    }

    /// A checkbox row: the model is not downloaded yet, so the list button is its only download control.
    public var showsCheckbox: Bool {
        if case .notDownloaded = phase { return true }
        return false
    }

    /// Role and size for a checkbox row, in one ink-2 line.
    public var checkDetail: String? {
        guard case .notDownloaded(let total) = phase else { return nil }
        let size = ModelDownloadCopy.size(total)
        if role.isEmpty { return size }
        return "\(role) · \(size)"
    }

    /// "632.1 MB" (decimal megabytes, one decimal).
    public static func megabytes(_ bytes: Int64) -> String {
        String(format: "%.1f MB", Double(bytes) / 1_000_000)
    }

    /// "0:05", or "1:02:05" past an hour.
    public static func duration(_ seconds: Double) -> String {
        let total = Int(max(0, seconds).rounded())
        let (hours, minutes, secs) = (total / 3600, (total / 60) % 60, total % 60)
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs) : String(format: "%d:%02d", minutes, secs)
    }

    /// The Martian Mono status line: "ready · 0.07 s" (or "ready") over the hallmark; nil while the view supplies
    /// the live check timer or the row shows a failure sentence instead.
    public var statusText: String? {
        switch phase {
        case .notDownloaded(let total): Self.megabytes(total)
        case .queued(let total): "queued · \(Self.megabytes(total))"
        case .downloading(let completed, let total, _, _):
            "\(String(format: "%.1f", Double(completed) / 1_000_000)) / \(Self.megabytes(total))"
        case .verifying: "verifying SHA-256"
        case .ready: measured.map { "ready · \($0)" } ?? "ready"
        case .checkQueued: "waiting to check"
        case .checking, .failed, .checkFailed: nil
        }
    }

    /// "38.2 MB/s · 0:05 left" once the meter has a rate.
    public var rateText: String? {
        guard case .downloading(_, _, let rate?, let left) = phase else { return nil }
        let speed = String(format: "%.1f MB/s", rate / 1_000_000)
        guard let left else { return speed }
        return "\(speed) · \(Self.duration(left)) left"
    }

    /// The download's fraction, for the 2 pt bar.
    public var progress: Double? {
        guard case .downloading(let completed, let total, _, _) = phase, total > 0 else { return nil }
        return min(1, max(0, Double(completed) / Double(total)))
    }

    public var accessibilityValue: String {
        switch phase {
        case .notDownloaded(let total): "Not downloaded, \(Self.megabytes(total))"
        case .queued(let total): "Queued, \(Self.megabytes(total))"
        case .downloading: [statusText, rateText].compactMap { $0 }.joined(separator: ", ")
        case .verifying: "Verifying SHA-256"
        case .checkQueued: ModelCheckCopy.waiting
        case .checking: ModelCheckCopy.checking
        case .ready(let hallmark): help ?? hallmark
        case .failed(let message): message
        case .checkFailed(let message, _, _): message
        }
    }

    /// The files are on this Mac: verified, waiting for or in their check, or ready.
    public var isDownloaded: Bool {
        switch phase {
        case .ready, .checkQueued, .checking, .checkFailed: true
        default: false
        }
    }

    /// The icon-only remove control's tooltip; the ellipsis says a confirmation follows.
    public var removeHelp: String { "Remove \(name)\u{2026}" }

    /// Posted when the row changes to it: completion, a passed check and failures.
    public var announcement: String? {
        switch phase {
        case .ready: "\(name) is ready."
        case .failed(let message), .checkFailed(let message, _, _): message
        default: nil
        }
    }
}

/// One line of the Complete step (design.md D13).
public struct CompletionRow: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        /// Words with a state glyph.
        case status(HealthStatus)
        /// A model's provenance hallmark.
        case hallmark
        /// A measured figure in Martian Mono.
        case figure
        /// The "Your shortcuts" block (add-onboarding-shortcuts D9); the status and value are the key listener's.
        case shortcuts(HealthStatus)
    }

    public var name: String
    public var value: String
    public var kind: Kind
    public var id: String { name }

    public init(name: String, value: String, kind: Kind) {
        self.name = name
        self.value = value
        self.kind = kind
    }
}

/// A Try it language (synthesis D25); `id` is the dictation language code.
public struct LanguageOption: Sendable, Equatable, Hashable, Identifiable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// Every button the onboarding window can show, with its title (design.md D13).
public enum OnboardingButton: String, Sendable, Equatable, CaseIterable {
    case getStarted, downloadLater, allowMicrophone, waitingForMacOS, `continue`, openSoundSettings
    case openSystemSettings, notNow, chooseApp, quitAndReopen, skip, tryAgain, openHalo
    case holdToTalk, openKeyboardSettings, downloadModels, openPracticeNote, allowTyping
    /// Try it's engine failed its check (add-model-self-test D9). `useFallback` shows the fallback's own title
    /// ("Use Apple Speech") through `primaryTitle`.
    case checkAgain, useFallback

    public var title: String {
        switch self {
        case .getStarted: "Get Started"
        case .downloadLater: "Download Later"
        case .allowMicrophone: "Allow Microphone"
        case .waitingForMacOS: "Waiting for macOS"
        case .continue: "Continue"
        case .openSoundSettings: "Open Sound Settings"
        case .openSystemSettings: "Open System Settings"
        case .notNow: "Not Now"
        case .chooseApp: "Choose an App…"
        case .quitAndReopen: "Quit and Reopen"
        case .skip: "Skip"
        case .tryAgain: "Try Again"
        case .openHalo: "Open Halo"
        case .holdToTalk: "Hold to Talk"
        case .openKeyboardSettings: "Open Keyboard Settings"
        case .downloadModels: "Download Models"
        case .openPracticeNote: "Open a Practice Note"
        case .allowTyping: HaloEdition.isAppStore ? "Allow Pasting" : "Allow Typing"
        case .checkAgain: ModelCheckCopy.checkAgainTitle
        case .useFallback: "Use Another Engine"
        }
    }
}

/// What the onboarding window shows, as values; the App's pure state builder makes it and the views read only
/// its computed copy and accessibility strings (design.md D12, D13, D14).
public struct OnboardingViewState: Sendable, Equatable {
    public var currentStep: OnboardingStep
    /// The numbered steps in order (no Welcome or Complete).
    public var numberedSteps: [OnboardingStep]
    /// Steps the user passed with Not Now or Skip; the plate never marks them done.
    public var skippedSteps: Set<OnboardingStep>
    /// The typing permission's list as the running macOS names it ("Accessibility", "Device Control and Data
    /// Access" or "System & App Protection Override").
    public var typingListName: String
    /// macOS 27.3 and later: typing is System & App Protection Override and Input Monitoring is its own step.
    public var protectionOverride: Bool
    public var typingScope: DictationSettingsViewState.Typing
    /// The name macOS shows in its lists.
    public var appName: String
    /// The current permission step's state.
    public var permission: PermissionPhase
    public var microphonePhase: MicrophonePhase
    public var deviceName: String?
    public var bluetoothInput: Bool
    /// The microphone step's level in dBFS.
    public var level: Double
    /// The Microphone step's level verdict, nil before one exists (onboarding-live-mark D6).
    public var levelVerdict: LevelVerdict?
    public var tryPhase: TryPhase
    public var languages: [LanguageOption]
    /// The chosen language's id.
    public var language: String
    public var globeKey: GlobeKey
    /// The Any app step's phase (add-dictation D12).
    public var anywherePhase: AnywherePhase
    /// A dictation typed or copied on the Any app step, so its primary is Continue.
    public var anywhereDone: Bool
    /// The name of the key Halo tells the user to press (add-onboarding-shortcuts D20): "Fn", "Right Option",
    /// "Right Command" or "Control and Option".
    public var dictationKey: String
    public var dictationKeyBlockedByVoiceOver: Bool
    /// The Microphone step's picker (add-dictation D12); no devices hides it.
    public var microphoneChoice: MicrophoneChoice
    public var ledger: [LedgerRow]
    public var modelDownloadsOffline: Bool
    /// Ids that stay checked while the recommendation line is showing. Compared with the checkbox rows.
    public var recommendedIDs: Set<String>
    /// False when `hw.memsize` could not be read.
    public var memoryKnown: Bool
    public var completion: [CompletionRow]
    /// The written path to the current step's pane (the Settings guide's lines), empty when none applies.
    public var guideLines: [String]
    /// The mark's one turn on the window's first appearance in a process (design.md D9).
    public var animateTurn: Bool
    /// The Shortcuts step (add-onboarding-shortcuts D1); nil on the other steps.
    public var shortcuts: ShortcutsStepState?
    /// The sheet Complete's "Your shortcuts" block reads (add-onboarding-shortcuts D9).
    public var completionSheet: ShortcutSheet?
    /// Complete's "Open Halo at login" checkbox (add-startup-setting D2).
    public var openAtLogin: Bool

    public init(
        currentStep: OnboardingStep,
        numberedSteps: [OnboardingStep],
        skippedSteps: Set<OnboardingStep> = [],
        typingListName: String,
        protectionOverride: Bool = false,
        typingScope: DictationSettingsViewState.Typing = .clipboardOnly,
        appName: String,
        permission: PermissionPhase = .notRequested,
        microphonePhase: MicrophonePhase = .listening,
        deviceName: String? = nil,
        bluetoothInput: Bool = false,
        level: Double = -.infinity,
        levelVerdict: LevelVerdict? = nil,
        tryPhase: TryPhase = .ready,
        languages: [LanguageOption] = [],
        language: String = "en",
        globeKey: GlobeKey = .doNothing,
        anywherePhase: AnywherePhase = .ready,
        anywhereDone: Bool = false,
        dictationKey: String = "Fn",
        dictationKeyBlockedByVoiceOver: Bool = false,
        microphoneChoice: MicrophoneChoice = MicrophoneChoice(),
        ledger: [LedgerRow] = [],
        modelDownloadsOffline: Bool = false,
        recommendedIDs: Set<String> = [],
        memoryKnown: Bool = true,
        completion: [CompletionRow] = [],
        guideLines: [String] = [],
        animateTurn: Bool = false,
        shortcuts: ShortcutsStepState? = nil,
        completionSheet: ShortcutSheet? = nil,
        openAtLogin: Bool = false
    ) {
        self.currentStep = currentStep
        self.numberedSteps = numberedSteps
        self.skippedSteps = skippedSteps
        self.typingListName = typingListName
        self.protectionOverride = protectionOverride
        self.typingScope = typingScope
        self.appName = appName
        self.permission = permission
        self.microphonePhase = microphonePhase
        self.deviceName = deviceName
        self.bluetoothInput = bluetoothInput
        self.level = level
        self.levelVerdict = levelVerdict
        self.tryPhase = tryPhase
        self.languages = languages
        self.language = language
        self.globeKey = globeKey
        self.anywherePhase = anywherePhase
        self.anywhereDone = anywhereDone
        self.dictationKey = dictationKey
        self.dictationKeyBlockedByVoiceOver = dictationKeyBlockedByVoiceOver
        self.microphoneChoice = microphoneChoice
        self.ledger = ledger
        self.modelDownloadsOffline = modelDownloadsOffline
        self.recommendedIDs = recommendedIDs
        self.memoryKnown = memoryKnown
        self.completion = completion
        self.guideLines = guideLines
        self.animateTurn = animateTurn
        self.shortcuts = shortcuts
        self.completionSheet = completionSheet
        self.openAtLogin = openAtLogin
    }

    // MARK: Step index

    /// The plate's name for a numbered step.
    public func name(of step: OnboardingStep) -> String {
        switch step {
        case .welcome: "Welcome"
        case .microphone: "Microphone"
        case .typing: HaloEdition.isAppStore ? "Pasting" : typingListName
        case .hotkey: "Input Monitoring"
        case .tryIt: "Try it"
        case .shortcuts: "Shortcuts"
        case .anywhere: "Any app"
        case .complete: "Complete"
        }
    }

    /// 1-based position among the numbered steps, nil for Welcome and Complete.
    public func number(of step: OnboardingStep) -> Int? {
        numberedSteps.firstIndex(of: step).map { $0 + 1 }
    }

    /// Whether a numbered step other than the current one was passed with Not Now or Skip.
    public func isSkipped(_ step: OnboardingStep) -> Bool {
        step != currentStep && skippedSteps.contains(step)
    }

    /// Whether a numbered step is behind the current one and was not skipped.
    public func isDone(_ step: OnboardingStep) -> Bool {
        if isSkipped(step) { return false }
        if currentStep == .complete { return true }
        guard let index = numberedSteps.firstIndex(of: step), let current = numberedSteps.firstIndex(of: currentStep)
        else { return false }
        return index < current
    }

    /// The step index as one accessibility element: "Step 2 of 4, Accessibility", with the skipped steps named
    /// ("3 of 4 steps done, Accessibility skipped" on Complete).
    public var stepIndexLabel: String {
        let total = numberedSteps.count
        let skipped = numberedSteps.filter(isSkipped).map { name(of: $0) }
        let skippedText = skipped.isEmpty ? "" : ", \(skipped.joined(separator: ", ")) skipped"
        if let number = number(of: currentStep) {
            return "Step \(number) of \(total), \(name(of: currentStep))\(skippedText)"
        }
        let names = numberedSteps.map { name(of: $0) }.joined(separator: ", ")
        guard currentStep == .complete else { return "\(total) steps: \(names)" }
        return skipped.isEmpty
            ? "All \(total) steps done: \(names)" : "\(total - skipped.count) of \(total) steps done\(skippedText)"
    }

    // MARK: Copy (design.md D13)

    private var microphoneDoesLine: String {
        "Halo listens only when you ask it to: while you hold its key or test it here. The audio stays on this Mac."
    }

    private var microphoneShowsProof: Bool {
        currentStep == .microphone && permission == .granted
    }

    /// The hotkey step's and the Any app step's privacy line while the idle listener sees modifier changes only
    /// (add-dictation D3, D12, D14), naming Fn.
    public static let modifiersOnlyLine = modifiersOnlyLine(key: "Fn")

    /// The privacy line with the dictation key as its example (add-onboarding-shortcuts D19).
    public static func modifiersOnlyLine(key: String) -> String {
        "When you're not dictating, Halo sees only modifier keys like \(key), never the letters you type."
    }

    /// The already-resolved key name. Globe advice does not change which key Halo tells the user to press.
    public var keyName: String { dictationKey }

    /// "Fn key", or "Control and Option keys".
    private var keyNoun: String {
        keyName == "Control and Option" ? "Control and Option keys" : "\(keyName) key"
    }

    /// The hotkey step's object (add-onboarding-shortcuts D19): "the Right Option key", or "Control and Option".
    private var hotkeyObject: String {
        if dictationKeyBlockedByVoiceOver { return "dictation shortcuts" }
        return keyName == "Control and Option" ? keyName : "the \(keyName) key"
    }

    public var headline: String {
        switch currentStep {
        case .welcome:
            return "Your voice, written on this Mac."
        case .microphone:
            switch permission {
            case .granted:
                switch microphonePhase {
                case .noDevice: return "Connect a microphone."
                case .noSound: return "Halo can't hear anything yet."
                case .listening, .heard: return "Halo can hear you."
                }
            case .denied: return "Halo can't hear you yet."
            default: return "Let Halo hear you."
            }
        case .typing:
            switch permission {
            case .granted where HaloEdition.isAppStore: return "Halo can paste for you."
            case .granted: return "Halo can type into every app."
            case .chosenAppsOnly: return "Halo can type into the apps you chose."
            case _ where HaloEdition.isAppStore && protectionOverride: return "Paste your dictation."
            default: return HaloEdition.isAppStore ? "Let Halo paste for you." : "Let Halo type for you."
            }
        case .hotkey:
            return permission == .granted ? "Halo can notice \(hotkeyObject)." : "Let Halo notice \(hotkeyObject)."
        case .tryIt:
            if case .microphoneNeeded = tryPhase { return "Halo can't hear you yet." }
            if tryPhase == .noInputDevice { return "Connect a microphone." }
            if tryPhase == .inputFailed { return "Halo couldn't start the microphone." }
            if case .waitingForModel(let reason) = tryPhase { return reason.headline }
            if dictationKeyBlockedByVoiceOver { return "Try dictation here." }
            return "Hold \(keyName) and say hello."
        case .shortcuts:
            return "Your shortcuts."
        case .anywhere:
            switch anywherePhase {
            case .typed(let app, _, _): return HaloEdition.isAppStore ? "Pasted into \(app)." : "Typed into \(app)."
            case .copied(let app): return "Copied for \(app)."
            case .hotkeyOff:
                return dictationKeyBlockedByVoiceOver
                    ? "Let Halo notice dictation shortcuts." : "Let Halo notice the \(keyNoun)."
            case .notNoticed: return "Halo didn't notice the \(keyNoun)."
            case .microphoneNeeded: return "Halo can't hear you yet."
            case .ready where dictationKeyBlockedByVoiceOver: return "VoiceOver uses Control and Option."
            case .waitingForModel(let reason): return reason.headline
            case .ready, .listening, .writing, .message: return "Now try it in any app."
            }
        case .complete:
            return "Setup is complete."
        }
    }

    public var paragraph: String? {
        switch currentStep {
        case .welcome:
            return "Halo turns speech into text with models that run on your Mac. There's no account, "
                + "and nothing leaves without asking."
        case .microphone:
            switch permission {
            case .granted:
                switch microphonePhase {
                case .noDevice: return "No microphone is connected. Halo picks one up here as soon as you connect it."
                case .noSound: return "The mark hasn't moved. Check the input in Sound Settings, then say something."
                case .listening, .heard: return "Say something. The mark fills when Halo hears you."
                }
            case .denied:
                return "Turn on \(appName) under Microphone in System Settings."
            default:
                return "Speech becomes text on this Mac, so the microphone is the one permission Halo can't work "
                    + "without."
            }
        case .typing:
            switch permission {
            case .granted: return nil
            case .chosenAppsOnly: return "Elsewhere it copies your words so you can press ⌘V."
            case _ where HaloEdition.isAppStore && protectionOverride:
                return "Halo copies your words. Press ⌘V to paste them into the app you’re using."
            case _ where HaloEdition.isAppStore:
                return "Halo copies your words, then presses ⌘V in the app you're using. macOS lists this permission "
                    + "under \(typingListName)."
            case _ where protectionOverride:
                return "Choose the app where you want Halo to type. macOS calls this permission \(typingListName)."
            default:
                return "Halo types your words into the app you're using. macOS calls this permission "
                    + "\(typingListName)."
            }
        case .hotkey:
            if permission == .granted { return nil }
            if dictationKeyBlockedByVoiceOver {
                return "Input Monitoring lets Halo listen for dictation shortcuts. VoiceOver uses Control and Option."
            }
            return protectionOverride || HaloEdition.isAppStore
                ? "Input Monitoring lets Halo start dictation when you hold \(keyName) in any app."
                : "Typing is off, so Halo needs Input Monitoring to notice when you hold \(keyName) in other apps."
        case .tryIt:
            switch tryPhase {
            case .microphoneNeeded: return "Try it records a few seconds on this Mac, so it needs the microphone."
            case .inputFailed: return "Your microphone is connected. Try again or skip this step."
            case .noInputDevice: return "No microphone is connected. Try it is ready as soon as you connect one."
            case .waitingForModel(let reason): return speechWaitLine(reason)
            case .message(let message): return message
            case .result: return nil
            case .ready where dictationKeyBlockedByVoiceOver:
                return "VoiceOver uses Control and Option. Activate Hold to Talk to start, then activate Stop."
            case .ready, .listening, .writing: return "Halo writes what you say right here, on this Mac, and times it."
            }
        case .shortcuts:
            return nil
        case .anywhere:
            switch anywherePhase {
            case .ready where dictationKeyBlockedByVoiceOver:
                return anywhereDone
                    ? "Choose another key in Halo Settings › Dictation."
                    : "Skip this test and choose another key in Halo Settings › Dictation."
            case .ready:
                let instruction =
                    switch typingScope {
                    case .clipboardOnly: "Press ⌘V to paste your words."
                    case .chosenApps: "Halo types in the apps you chose. In other apps, press ⌘V to paste."
                    case .everyApp:
                        HaloEdition.isAppStore ? "Halo pastes your words there." : "Halo types your words there."
                    }
                return
                    "Click into a text field in another app, like Notes or Mail. Hold \(keyName), speak, and let go. "
                    + instruction
            case .listening: return "Let go when you're done."
            case .writing: return nil
            case .typed: return "Halo waits in the menu bar for your next dictation."
            case .copied:
                return HaloEdition.isAppStore
                    ? "Your words are on the clipboard. Press ⌘V to paste them."
                    : "Halo put your words on the clipboard. Press ⌘V to paste them."
            case .message(let message): return message.text(key: keyName)
            case .hotkeyOff, .notNoticed:
                if dictationKeyBlockedByVoiceOver {
                    return "Halo needs Input Monitoring to listen for shortcuts. VoiceOver uses Control and Option."
                }
                return "To start dictation in other apps, Halo needs Input Monitoring."
            case .microphoneNeeded: return "To type what you say in other apps, Halo needs the microphone."
            case .waitingForModel(let reason): return speechWaitLine(reason)
            }
        case .complete:
            if dictationKeyBlockedByVoiceOver {
                return "VoiceOver uses Control and Option. Choose another key in Halo Settings › Dictation."
            }
            return "Here's what's set up on this Mac. Diagnostics shows each of these and how to fix it."
        }
    }

    private func speechWaitLine(_ reason: WaitReason) -> String {
        let done = currentStep == .anywhere && anywhereDone
        if modelDownloadsOffline, [.notDownloaded, .downloadPaused, .downloadFailed].contains(reason) {
            return done
                ? "Halo is offline. You can continue setup and download speech later."
                : "Halo is offline. Skip this step and download the speech model later in Settings › Models."
        }
        if done {
            switch reason {
            case .notDownloaded, .serviceUnavailable, .queued, .verifying, .downloading:
                return "You've already tried dictation. You can continue setup."
            default: break
            }
        }
        return reason.line
    }

    /// The line saying what Halo does and does not do, in `callout` `ink2`.
    public var doesLine: String? {
        switch currentStep {
        case .welcome:
            // The checked selection, so unchecking a model changes the figure; nothing to say when none is checked
            // or every model is already on this Mac.
            let chosen = checkedDownloadBytes
            guard !chosen.isEmpty, !modelDownloadsOffline else { return nil }
            let size = ModelDownloadCopy.size(chosen.reduce(0, +))
            return chosen.count == 1
                ? "Get Started downloads the checked model (\(size), once) from Hugging Face. Setup continues while "
                    + "it downloads."
                : "Get Started downloads the checked models (\(size), once) from Hugging Face. Setup continues "
                    + "while they download."
        case .microphone:
            return permission == .granted ? nil : microphoneDoesLine
        case .typing:
            switch permission {
            case .granted, .chosenAppsOnly: return nil
            case _ where HaloEdition.isAppStore && protectionOverride: return nil
            case .stale: return "Already turned it on? macOS applies it after Halo reopens."
            case _ where HaloEdition.isAppStore:
                return "Halo uses it only to press ⌘V after you dictate. It never reads your screen or what you type."
            default:
                return "Halo uses it to type and to read the text next to your cursor. It never records your screen "
                    + "or what you type."
            }
        case .hotkey:
            guard permission != .granted, !dictationKeyBlockedByVoiceOver else { return nil }
            return Self.modifiersOnlyLine(key: keyName)
        case .tryIt:
            switch tryPhase {
            case .microphoneNeeded: return microphoneDoesLine
            case .ready where dictationKeyBlockedByVoiceOver: return nil
            case .ready:
                // The key is chosen on the next step (add-onboarding-shortcuts D1); Try it uses the stored one.
                return "Or click the button to start and click again to stop."
            default: return nil
            }
        case .shortcuts:
            return nil
        case .anywhere:
            switch anywherePhase {
            case .ready where dictationKeyBlockedByVoiceOver: return nil
            case .ready:
                return HaloEdition.isAppStore
                    ? "Your words stay on the clipboard, so you can always press ⌘V."
                    : "Halo never records your screen."
            case .hotkeyOff, .notNoticed:
                return dictationKeyBlockedByVoiceOver ? nil : Self.modifiersOnlyLine(key: keyName)
            case .microphoneNeeded: return microphoneDoesLine
            default: return nil
            }
        case .complete:
            return nil
        }
    }

    /// A smaller note under the does line.
    public var caption: String? {
        switch (currentStep, permission) {
        case (.typing, .notRequested), (.typing, .waiting), (.typing, .denied):
            if HaloEdition.isAppStore && protectionOverride { return nil }
            return protectionOverride
                ? "You can skip this step. In other apps, press ⌘V to paste your words."
                : "Without it, Halo copies your words and you press ⌘V."
        case (.typing, .chosenAppsOnly):
            return "While Halo types, macOS shows a blue indicator in the menu bar. That's expected."
        case (.typing, .granted) where protectionOverride && !HaloEdition.isAppStore:
            return "While Halo types, macOS shows a blue indicator in the menu bar. That's expected."
        case (.hotkey, .stale):
            return "Already turned it on? macOS applies it after Halo reopens."
        case (.anywhere, _):
            guard case .typed(let app, false, _) = anywherePhase else { return nil }
            return HaloEdition.isAppStore
                ? "If your words aren't there, press ⌘V. They're still on the clipboard."
                : "\(app) doesn't let Halo read its text back, so check that your words are there."
        default:
            return nil
        }
    }

    /// Try it's Globe key advice, while the key's action is not Do Nothing (design.md D10, K7).
    public var globeLine: String? {
        guard globeKey != .doNothing else { return nil }
        switch currentStep {
        case .tryIt:
            guard dictationKey == "Fn" else { return nil }
            switch tryPhase {
            case .ready, .waitingForModel, .message: return globeKey.advice
            default: return nil
            }
        case .anywhere:
            guard dictationKey == "Fn" else { return nil }
            switch anywherePhase {
            case .ready, .message: return globeKey.advice
            default: return nil
            }
        default:
            return nil
        }
    }

    // MARK: Microphone proof (design.md D10)

    /// The input device line, shown after the grant.
    public var deviceLine: String? {
        guard microphoneShowsProof, microphonePhase != .noDevice else { return nil }
        return deviceName
    }

    /// The line under the device: why the device in use is not simply the one picked (add-dictation D12), else
    /// the Bluetooth quality notice while a Bluetooth input is in use.
    public var bluetoothLine: String? {
        guard microphoneShowsProof, microphonePhase != .noDevice else { return nil }
        if let line = microphoneChoice.note.line { return line }
        guard bluetoothInput else { return nil }
        return "AirPods and other Bluetooth mics switch to call quality while Halo listens. "
            + "A wired or built-in mic sounds better."
    }

    /// The Microphone step's picker shows after the grant while a device is connected (add-dictation D12).
    public var showsMicrophonePicker: Bool {
        showsMicrophoneMeter && !microphoneChoice.devices.isEmpty
    }

    /// "Heard you" or the no-sound line.
    public var proofLine: String? {
        guard microphoneShowsProof else { return nil }
        switch microphonePhase {
        case .heard: return "Heard you"
        case .noSound: return "No sound from \(deviceName ?? "this microphone"). Check that it isn't muted."
        case .listening, .noDevice: return nil
        }
    }

    public var showsMicrophoneMeter: Bool {
        microphoneShowsProof && microphonePhase != .noDevice
    }

    // MARK: Permission row

    /// The permission the current step is about, nil when the step has none.
    public var permissionName: String? {
        switch currentStep {
        case .microphone: return "Microphone"
        case .typing: return typingListName
        case .hotkey: return "Input Monitoring"
        case .tryIt:
            if case .microphoneNeeded = tryPhase { return "Microphone" }
            return nil
        case .anywhere:
            switch anywherePhase {
            case .microphoneNeeded: return "Microphone"
            case .hotkeyOff, .notNoticed: return "Input Monitoring"
            default: return nil
            }
        case .welcome, .shortcuts, .complete: return nil
        }
    }

    /// The permission row's value ("Allowed", "Waiting for macOS").
    public var permissionValue: String? {
        guard permissionName != nil else { return nil }
        if permission == .waiting { return permission.valueText }
        if currentStep == .tryIt, case .microphoneNeeded(let denied) = tryPhase {
            return (denied ? PermissionPhase.denied : .notRequested).valueText
        }
        if currentStep == .anywhere {
            switch anywherePhase {
            case .microphoneNeeded(let denied): return (denied ? PermissionPhase.denied : .notRequested).valueText
            case .notNoticed: return PermissionPhase.stale.valueText
            default: return PermissionPhase.notRequested.valueText
            }
        }
        return permission.valueText
    }

    public var permissionStatus: HealthStatus {
        if currentStep == .tryIt, case .microphoneNeeded(let denied) = tryPhase {
            return denied ? .attention : .pending
        }
        if currentStep == .anywhere {
            switch anywherePhase {
            case .microphoneNeeded(let denied): return denied ? .attention : .pending
            case .notNoticed: return .attention
            default: return .pending
            }
        }
        return permission.status
    }

    // MARK: Buttons

    /// The trailing primary button; `.holdToTalk` is the Hold to Talk control.
    public var primaryButton: OnboardingButton? {
        switch currentStep {
        case .welcome:
            return .getStarted
        case .microphone:
            switch permission {
            case .waiting: return .waitingForMacOS
            case .granted: return microphonePhase == .noDevice ? .openSoundSettings : .continue
            case .denied: return .openSystemSettings
            default: return .allowMicrophone
            }
        case .typing, .hotkey:
            switch permission {
            case .granted, .chosenAppsOnly: return .continue
            case _ where currentStep == .typing && protectionOverride && HaloEdition.isAppStore: return .continue
            case .stale: return .quitAndReopen
            case _ where currentStep == .typing && protectionOverride: return .chooseApp
            default: return .openSystemSettings
            }
        case .tryIt:
            switch tryPhase {
            case .microphoneNeeded(let denied):
                if permission == .waiting { return .waitingForMacOS }
                return denied ? .openSystemSettings : .allowMicrophone
            case .noInputDevice: return .openSoundSettings
            case .inputFailed, .waitingForModel(.serviceUnavailable): return .tryAgain
            case .waitingForModel(.engineFailed): return tryFallback == nil ? .checkAgain : .useFallback
            case .waitingForModel(.downloadFailed), .message: return .tryAgain
            case .waitingForModel(.notDownloaded), .waitingForModel(.downloadPaused): return .downloadModels
            case .result: return .continue
            case .waitingForModel, .ready, .listening, .writing: return .holdToTalk
            }
        case .shortcuts:
            return .continue
        case .anywhere:
            switch anywherePhase {
            case .microphoneNeeded(let denied):
                if permission == .waiting { return .waitingForMacOS }
                return denied ? .openSystemSettings : .allowMicrophone
            case .hotkeyOff, .notNoticed: return .openSystemSettings
            case .waitingForModel(.engineFailed), .waitingForModel(.downloadFailed),
                .waitingForModel(.serviceUnavailable):
                return .tryAgain
            case .waitingForModel(.notDownloaded), .waitingForModel(.downloadPaused): return .downloadModels
            case .typed, .copied: return .continue
            case .ready, .listening, .writing, .message, .waitingForModel: return anywhereDone ? .continue : .skip
            }
        case .complete:
            return .openHalo
        }
    }

    public var primaryEnabled: Bool {
        switch primaryButton {
        case .waitingForMacOS: return false
        case .holdToTalk:
            switch tryPhase {
            case .ready, .listening: return true
            default: return false
            }
        case .downloadModels: return !modelDownloadsOffline
        case .tryAgain:
            if currentStep == .tryIt, tryPhase == .waitingForModel(.downloadFailed) { return !modelDownloadsOffline }
            if currentStep == .anywhere, anywherePhase == .waitingForModel(.downloadFailed) {
                return !modelDownloadsOffline
            }
            return true
        default: return true
        }
    }

    /// The leading plain buttons, in order.
    public var secondaryButtons: [OnboardingButton] {
        switch currentStep {
        case .welcome:
            // With nothing checked to download, Download Later would do the same as Get Started.
            return checkedDownloadBytes.isEmpty ? [] : [.downloadLater]
        case .microphone:
            switch permission {
            case .waiting: return []
            case .granted:
                switch microphonePhase {
                case .noDevice: return [.continue]
                case .noSound: return [.openSoundSettings]
                case .listening, .heard: return []
                }
            default: return [.notNow]
            }
        case .typing, .hotkey:
            switch permission {
            case .granted, .chosenAppsOnly: return []
            case _ where currentStep == .typing && protectionOverride && HaloEdition.isAppStore: return []
            default: return [.notNow]
            }
        case .tryIt:
            switch tryPhase {
            case .listening, .writing: return []
            case .result: return [.tryAgain]
            case .waitingForModel(.engineFailed) where tryFallback != nil: return [.skip, .checkAgain]
            default: return [.skip]
            }
        case .shortcuts:
            return []
        case .anywhere:
            switch anywherePhase {
            case .ready: return dictationKeyBlockedByVoiceOver ? [] : [.openPracticeNote]
            case .listening, .writing, .waitingForModel(.loading), .waitingForModel(.downloading),
                .waitingForModel(.queued), .waitingForModel(.verifying), .waitingForModel(.languageUnavailable):
                return []
            case .message(.appNotAllowed) where protectionOverride && !HaloEdition.isAppStore:
                return [.tryAgain, .chooseApp]
            case .typed, .message: return [.tryAgain]
            case .copied where protectionOverride: return HaloEdition.isAppStore ? [] : [.chooseApp]
            case .copied: return [.allowTyping]
            case .hotkeyOff, .notNoticed, .microphoneNeeded, .waitingForModel: return [anywhereDone ? .continue : .skip]
            }
        case .complete:
            return []
        }
    }

    /// A secondary button inside the step body: Open Keyboard Settings under the Globe line while it shows, and Open System Settings under the written path on a stale typing or Input Monitoring
    /// step (its actions row already holds Quit and Reopen and Not Now).
    public var inlineButton: OnboardingButton? {
        if globeLine != nil { return .openKeyboardSettings }
        if currentStep == .typing && protectionOverride {
            return !guideLines.isEmpty ? .openSystemSettings : nil
        }
        if currentStep == .typing || currentStep == .hotkey, permission == .stale { return .openSystemSettings }
        return nil
    }

    /// The primary button's title, which the actions row shows: the Hold to Talk control's title, the download
    /// with its size, or the button's own title.
    public var primaryTitle: String? {
        switch primaryButton {
        case .holdToTalk: holdToTalkTitle
        case .downloadModels: speechDownloadTitle
        case .useFallback: tryFallback?.fallbackTitle
        default: primaryButton?.title
        }
    }

    /// The ledger row whose fallback Try it offers: the row of the engine Try it waits on, when its check failed
    /// and a fallback button is offered (add-model-self-test D9). Its fallback is then Try it's primary action.
    public var tryFallback: LedgerRow? {
        guard currentStep == .tryIt, case .waitingForModel(.engineFailed(let engine, _)) = tryPhase else { return nil }
        return ledger.first { $0.name == engine && $0.fallbackTitle != nil }
    }

    /// The ledger as the plate draws it. While Try it waits on a failed check, its footer offers Check Again and the
    /// fallback, so that row keeps its sentence and drops its own buttons: each action shows once.
    public var plateLedger: [LedgerRow] {
        guard currentStep == .tryIt, case .waitingForModel(.engineFailed(let engine, _)) = tryPhase else {
            return ledger
        }
        return ledger.map { row in
            guard row.name == engine, case .checkFailed = row.phase else { return row }
            var row = row
            row.actionsHidden = true
            return row
        }
    }

    /// The Hold to Talk control's title: "Stop" while a hands-free recording runs.
    public var holdToTalkTitle: String {
        if case .listening(_, _, handsFree: true) = tryPhase { return "Stop" }
        return OnboardingButton.holdToTalk.title
    }

    /// The Hold to Talk control's accessibility value: "Recording" while it records, else none.
    public var holdToTalkValue: String? {
        if case .listening = tryPhase { return "Recording" }
        return nil
    }

    /// "Recommended for this Mac." while the checkbox rows still match the tier. Nil after a check changes.
    /// When memory could not be read, the same spot says the recommendation is unavailable.
    public var recommendationLine: String? {
        let boxes = ledger.filter(\.showsCheckbox)
        let checked = Set(boxes.filter(\.checked).map(\.id))
        let recommended = recommendedIDs.intersection(boxes.map(\.id))
        guard checked == recommended else { return nil }
        // Fixtures with no checklist and no tier ids do not invent a recommendation.
        guard !boxes.isEmpty || !recommendedIDs.isEmpty else { return nil }
        // Every model is already on this Mac, so there is nothing to recommend.
        guard ledger.contains(where: { !$0.isDownloaded }) else { return nil }
        return memoryKnown ? ModelDownloadCopy.recommendationLine : ModelDownloadCopy.unavailableLine
    }

    /// The checklist can include cleanup even when the exercise offers speech alone.
    public var ledgerDownloadTitle: String? {
        guard currentStep != .welcome else { return nil }
        let boxes = ledger.filter(\.showsCheckbox)
        guard !boxes.isEmpty else { return nil }
        return selectedDownloadTitle
    }

    public var ledgerDownloadEnabled: Bool {
        currentStep != .welcome && !modelDownloadsOffline && ledger.contains { $0.showsCheckbox && $0.checked }
    }

    public var modelDownloadNotice: String? {
        guard modelDownloadsOffline,
            ledger.contains(where: { row in
                if case .failed = row.phase { return true }
                return row.showsCheckbox
            })
        else { return nil }
        return ModelDownloadCopy.offlineLine
    }

    private var speechDownloadTitle: String {
        let paused =
            currentStep == .tryIt
            ? tryPhase == .waitingForModel(.downloadPaused) : anywherePhase == .waitingForModel(.downloadPaused)
        return paused ? "Resume Speech Download" : "Download Speech Model"
    }

    private var selectedDownloadTitle: String {
        let chosen = checkedDownloadBytes
        return ModelDownloadCopy.title(count: chosen.count, bytes: chosen.reduce(0, +))
    }

    /// The size of each checked model that is not downloaded yet.
    private var checkedDownloadBytes: [Int64] {
        ledger.compactMap { row in
            guard row.checked, case .notDownloaded(let size) = row.phase else { return nil }
            return size
        }
    }

    // MARK: Announcements (design.md D14)

    /// Posted to VoiceOver when it changes.
    public var announcement: String? {
        switch currentStep {
        case .microphone where microphoneShowsProof:
            // While Too loud holds the step the status row says so; "Heard you" waits until it clears (D6).
            if microphonePhase == .heard, levelVerdict == .tooLoud { return headline }
            return proofLine ?? headline
        case .tryIt:
            switch tryPhase {
            case .listening: return "Listening"
            case .writing: return "Writing"
            case .result(let text, _, _, _): return text
            case .message(let message): return message
            default: return headline
            }
        case .typing, .hotkey:
            return permission == .granted ? "Allowed. \(headline)" : headline
        case .anywhere:
            // The dictation controller announces listening, the insertion and the copy (add-dictation D11).
            switch anywherePhase {
            case .listening, .writing, .typed, .copied: return nil
            case .message(let message): return message.text(key: keyName)
            default: return headline
            }
        default:
            return headline
        }
    }

    // MARK: Any app panel (add-dictation D12)

    /// The guide panel's Any app mode mirrors the phase; nil where the panel does not show (the permission and
    /// waiting phases, which keep their own guide).
    public var anywherePanel: AnywherePanelContent? {
        guard currentStep == .anywhere else { return nil }
        switch anywherePhase {
        case .ready, .copied: return AnywherePanelContent(line: headline)
        case .listening(let app, _):
            return AnywherePanelContent(line: Self.listeningLine(app: app), listening: true)
        case .writing: return AnywherePanelContent(line: "Writing")
        case .typed(_, _, let hallmark): return AnywherePanelContent(line: headline, hallmark: hallmark)
        case .message(let message): return AnywherePanelContent(line: message.text(key: keyName))
        case .hotkeyOff, .notNoticed, .microphoneNeeded, .waitingForModel: return nil
        }
    }

    /// "Listening in Notes", or "Listening" when the app is not known.
    public static func listeningLine(app: String?) -> String {
        app.map { "Listening in \($0)" } ?? "Listening"
    }
}

/// The onboarding window's actions (design.md D12). `primary` and `secondary` are the step's own actions; the
/// others are named. Defaults do nothing, for fixtures.
public struct OnboardingActions: Sendable {
    public var primary: @MainActor @Sendable () -> Void
    public var secondary: @MainActor @Sendable () -> Void
    public var notNow: @MainActor @Sendable () -> Void
    public var quitAndReopen: @MainActor @Sendable () -> Void
    public var openKeyboardSettings: @MainActor @Sendable () -> Void
    public var openSoundSettings: @MainActor @Sendable () -> Void
    public var controlDown: @MainActor @Sendable () -> Void
    public var controlUp: @MainActor @Sendable () -> Void
    public var toggleRecording: @MainActor @Sendable () -> Void
    public var cancelRecording: @MainActor @Sendable () -> Void
    public var tryAgain: @MainActor @Sendable () -> Void
    /// A ledger row's Try Again after a failed download: downloads the model again.
    public var retryModel: @MainActor @Sendable (String) -> Void
    /// A ledger row's Check Again after a failed check (add-model-self-test D8).
    public var checkModelAgain: @MainActor @Sendable (String) -> Void
    /// The fallback button of the failed model with this id (add-model-self-test D9).
    public var useFallback: @MainActor @Sendable (String) -> Void
    /// Confirmed removal of a downloaded model.
    public var removeModel: @MainActor @Sendable (String) -> Void
    /// The speech exercise downloads only its required model.
    public var downloadSpeech: @MainActor @Sendable () -> Void
    public var downloadModels: @MainActor @Sendable () -> Void
    /// The whole checkbox row. Persists the selection.
    public var toggleModel: @MainActor @Sendable (String) -> Void
    public var setLanguage: @MainActor @Sendable (String) -> Void
    /// The Microphone step's picker: a device UID, or nil for Automatic (add-dictation D12).
    public var setMicrophone: @MainActor @Sendable (String?) -> Void
    public var setOpenAtLogin: @MainActor @Sendable (Bool) -> Void
    /// Welcome's Terms and Privacy Policy, both opened inside Halo.
    public var openTerms: @MainActor @Sendable () -> Void
    public var openPrivacy: @MainActor @Sendable () -> Void
    /// The Shortcuts step and Complete's Keyboard Shortcuts button (add-onboarding-shortcuts D17).
    public var shortcuts: ShortcutsStepActions
    /// The live level in dBFS for the plate's mark, read on its display link (onboarding-live-mark D9).
    public var level: (@MainActor @Sendable () -> Double)?

    public init(
        primary: @escaping @MainActor @Sendable () -> Void = {},
        secondary: @escaping @MainActor @Sendable () -> Void = {},
        notNow: @escaping @MainActor @Sendable () -> Void = {},
        quitAndReopen: @escaping @MainActor @Sendable () -> Void = {},
        openKeyboardSettings: @escaping @MainActor @Sendable () -> Void = {},
        openSoundSettings: @escaping @MainActor @Sendable () -> Void = {},
        controlDown: @escaping @MainActor @Sendable () -> Void = {},
        controlUp: @escaping @MainActor @Sendable () -> Void = {},
        toggleRecording: @escaping @MainActor @Sendable () -> Void = {},
        cancelRecording: @escaping @MainActor @Sendable () -> Void = {},
        tryAgain: @escaping @MainActor @Sendable () -> Void = {},
        retryModel: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        checkModelAgain: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        useFallback: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        removeModel: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        downloadSpeech: @escaping @MainActor @Sendable () -> Void = {},
        downloadModels: @escaping @MainActor @Sendable () -> Void = {},
        toggleModel: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        setLanguage: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        setMicrophone: @escaping @MainActor @Sendable (String?) -> Void = { _ in },
        setOpenAtLogin: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        openTerms: @escaping @MainActor @Sendable () -> Void = {},
        openPrivacy: @escaping @MainActor @Sendable () -> Void = {},
        level: (@MainActor @Sendable () -> Double)? = nil,
        shortcuts: ShortcutsStepActions = ShortcutsStepActions()
    ) {
        self.primary = primary
        self.secondary = secondary
        self.notNow = notNow
        self.quitAndReopen = quitAndReopen
        self.openKeyboardSettings = openKeyboardSettings
        self.openSoundSettings = openSoundSettings
        self.controlDown = controlDown
        self.controlUp = controlUp
        self.toggleRecording = toggleRecording
        self.cancelRecording = cancelRecording
        self.tryAgain = tryAgain
        self.retryModel = retryModel
        self.checkModelAgain = checkModelAgain
        self.useFallback = useFallback
        self.removeModel = removeModel
        self.downloadSpeech = downloadSpeech
        self.downloadModels = downloadModels
        self.toggleModel = toggleModel
        self.setLanguage = setLanguage
        self.setMicrophone = setMicrophone
        self.setOpenAtLogin = setOpenAtLogin
        self.openTerms = openTerms
        self.openPrivacy = openPrivacy
        self.shortcuts = shortcuts
        self.level = level
    }

    /// Runs a button's action: named buttons run their own action, the rest the step's primary or secondary.
    /// Try it's Check Again runs `tryAgain`, which checks the engine Try it waits on again; `useFallback` needs
    /// the failed model's id (`OnboardingViewState.tryFallback`).
    @MainActor public func perform(_ button: OnboardingButton, asPrimary: Bool, modelID: String? = nil) {
        switch button {
        case .notNow, .skip: notNow()
        case .quitAndReopen: quitAndReopen()
        case .openSoundSettings: openSoundSettings()
        case .openKeyboardSettings: openKeyboardSettings()
        case .tryAgain, .checkAgain: tryAgain()
        case .useFallback: if let modelID { useFallback(modelID) }
        case .holdToTalk: toggleRecording()
        case .downloadModels: asPrimary ? downloadSpeech() : downloadModels()
        case .waitingForMacOS: break
        default: asPrimary ? primary() : secondary()
        }
    }
}
