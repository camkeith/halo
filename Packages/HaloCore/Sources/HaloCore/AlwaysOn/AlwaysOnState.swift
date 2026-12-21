import Foundation

/// Why Always-on is paused (add-always-on D4). `owner` and `restartNeedsResume` come from the owner; every other
/// reason comes from the Mac and clears by itself when its cause ends. The case order is the precedence order: the
/// first reason present is the one every surface shows.
public enum PauseReason: String, CaseIterable, Sendable, Comparable {
    /// Halo found Always-on on after an exit that was not clean. Only a click on Resume clears it.
    case restartNeedsResume
    /// The owner chose Pause.
    case owner
    /// A meeting is recording or paused.
    case meeting
    /// A call plays through the speakers, not headphones.
    case callOnSpeakers
    case locked
    case displayAsleep
    case asleep
    /// The login session is not the active one (fast user switching).
    case sessionInactive
    /// The lid is closed and the input is the built-in microphone.
    case lidClosed
    /// An app has secure typing on, as password fields do.
    case secureInput
    /// The input is a Bluetooth microphone.
    case bluetoothMicrophone
    /// No microphone: permission missing, no device, or the input was lost.
    case microphoneUnavailable
    /// No engine serves the language, the voice detector is missing or failed, or the speech service was lost.
    case speechUnavailable
    /// Less than 2 GB free.
    case diskLow
    /// On battery at 10 % or less, or the thermal state is critical.
    case batteryLow
    /// The library is closed or a journal write failed.
    case libraryUnavailable

    /// True for the reasons only the owner clears.
    public var isOwnerReason: Bool { self == .owner || self == .restartNeedsResume }

    /// The words every surface shows for this reason (D4).
    public var words: String {
        switch self {
        case .restartNeedsResume: "Paused after Halo quit unexpectedly"
        case .owner: "Paused"
        case .meeting: "Paused during your meeting"
        case .callOnSpeakers: "Paused during a call on speakers"
        case .locked: "Paused while your Mac is locked"
        case .displayAsleep: "Paused while your display is asleep"
        case .asleep: "Paused while your Mac is asleep"
        case .sessionInactive: "Paused while your login session isn't active"
        case .lidClosed: "Paused while the lid is closed"
        case .secureInput: "Paused while an app has secure typing on, as password fields do"
        case .bluetoothMicrophone: "Paused: a Bluetooth microphone would lower your sound quality"
        case .microphoneUnavailable: "Paused: no microphone"
        case .speechUnavailable: "Paused: speech recognition isn't ready"
        case .diskLow: "Paused: your Mac is almost out of space"
        case .batteryLow: "Paused to save your Mac's battery"
        case .libraryUnavailable: "Paused: Halo can't open your library"
        }
    }

    /// The code for logs and Diagnostics.
    public var code: String { rawValue }

    public static func < (lhs: PauseReason, rhs: PauseReason) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }
}

/// What a paused surface offers for its shown reason.
public enum AlwaysOnOfferedAction: Sendable, Equatable {
    /// The owner paused: Resume, by click or shortcut.
    case resume
    /// After an unexpected quit: Resume by click only.
    case resumeByClick
    /// An automatic reason: it resumes when its cause ends.
    case resumesByItself
}

/// Always-on's state (add-always-on D4): Off, Recording, or Paused with a non-empty set of reasons. On means
/// Recording or Paused. It records only while no reason is left, so an automatic reason that ends never lifts the
/// owner's pause. Pure: the app's controller feeds it the owner's actions and the Mac's events, and stores
/// `isOn` and `ownerPaused`.
public enum AlwaysOnState: Hashable, Sendable {
    case off
    case recording
    case paused(Set<PauseReason>)

    /// Recording when `reasons` is empty, otherwise Paused with them. Never yields `paused([])`.
    public static func on(_ reasons: Set<PauseReason>) -> AlwaysOnState {
        reasons.isEmpty ? .recording : .paused(reasons)
    }

    /// Whether this edition offers Always-on (D4). The store edition does not for now: its sandbox gives it no lock
    /// signal it may use, so a locked Mac with its display on would keep recording, against the locked pause and the
    /// consent text's "awake and unlocked".
    public static func isOffered(isAppStore: Bool = HaloEdition.isAppStore) -> Bool { !isAppStore }

    /// The state at launch (D4). Off stays Off, and so does an edition that does not offer it. On after a clean exit
    /// comes back with the owner's pause, if any; on after an exit that was not clean comes back paused with
    /// `restartNeedsResume`, whatever it was doing, so only a click on Resume starts recording again. `automatic` is
    /// the live automatic reasons.
    public static func restored(
        isOn: Bool, ownerPaused: Bool, ranCleanly: Bool, automatic: Set<PauseReason>,
        offered: Bool = isOffered()
    ) -> AlwaysOnState {
        guard isOn, offered else { return .off }
        var reasons = automatic.filter { !$0.isOwnerReason }
        if ownerPaused { reasons.insert(.owner) }
        if !ranCleanly { reasons.insert(.restartNeedsResume) }
        return .on(reasons)
    }

    public var isOn: Bool { self != .off }

    public var isRecording: Bool { self == .recording }

    public var reasons: Set<PauseReason> {
        if case .paused(let reasons) = self { reasons } else { [] }
    }

    /// The reason every surface shows: the first by precedence.
    public var shownReason: PauseReason? { reasons.min() }

    /// The words of the shown reason, nil while Recording or Off.
    public var words: String? { shownReason?.words }

    /// True while the owner paused it, or it waits for Resume after an unexpected quit.
    public var hasOwnerReason: Bool { reasons.contains { $0.isOwnerReason } }

    /// What a paused surface offers, nil while Recording or Off.
    public var offeredAction: AlwaysOnOfferedAction? {
        switch shownReason {
        case nil: nil
        case .restartNeedsResume: .resumeByClick
        case .owner: .resume
        default: .resumesByItself
        }
    }

    /// `off`, `recording` or `paused`, for logs and Diagnostics.
    public var code: String {
        switch self {
        case .off: "off"
        case .recording: "recording"
        case .paused: "paused"
        }
    }

    /// The reason codes in precedence order.
    public var reasonCodes: [String] { reasons.sorted().map(\.code) }

    // MARK: Transitions

    /// The owner turned it on: it records unless an automatic reason holds now. Owner reasons do not carry over.
    public static func turnedOn(automatic: Set<PauseReason>) -> AlwaysOnState {
        .on(automatic.filter { !$0.isOwnerReason })
    }

    /// The owner chose Pause. Off stays Off.
    public func pausedByOwner() -> AlwaysOnState {
        guard isOn else { return self }
        return .on(reasons.union([.owner]))
    }

    /// The owner chose Resume: clears `owner` and `restartNeedsResume`, the only way either clears. Automatic
    /// reasons stay. Off stays Off.
    public func resumedByOwner() -> AlwaysOnState {
        guard isOn else { return self }
        return .on(reasons.filter { !$0.isOwnerReason })
    }

    /// An automatic reason began or ended. Owner reasons are ignored here: only `pausedByOwner()`,
    /// `resumedByOwner()` and `restored(...)` change them. Off stays Off.
    public func setting(_ reason: PauseReason, active: Bool) -> AlwaysOnState {
        guard isOn, !reason.isOwnerReason else { return self }
        var next = reasons
        if active { next.insert(reason) } else { next.remove(reason) }
        return .on(next)
    }
}
