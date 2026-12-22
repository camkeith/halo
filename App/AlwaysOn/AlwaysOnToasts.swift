import HaloCore

/// Always-on's words for its toasts and for VoiceOver (add-always-on D10, D18, task 5.10). Predefined copy only: no
/// count, no device name, nothing of a conversation. Every toast shares one key, so a newer state replaces the older
/// one and retires its Resume.
enum AlwaysOnToasts {
    static let key = "alwaysOn.state"

    static let onTitle = "Always-on is on"
    static let offTitle = "Always-on is off"
    static let pausedTitle = "Always-on is paused"
    static let resumeTitle = "Resume"
    static let resumeHint = "Starts recording what Halo hears again."

    /// The automatic reasons that post a toast when they begin (D10). Every other one shows only its state.
    static let speakingReasons: Set<PauseReason> = [
        .diskLow, .microphoneUnavailable, .libraryUnavailable, .speechUnavailable,
    ]

    /// Always-on was turned on. While something already pauses it, the detail says so: it does not record yet.
    static func on(_ state: AlwaysOnState) -> NoticeCenter.FeatureToast {
        NoticeCenter.FeatureToast(key: key, title: onTitle, detail: state.words, tier: .p2)
    }

    static let off = NoticeCenter.FeatureToast(key: key, title: offTitle, tier: .p2)

    /// The owner chose Pause.
    static let paused = NoticeCenter.FeatureToast(key: key, title: pausedTitle, tier: .p2)

    /// Halo found Always-on on after an exit that was not clean. Resume is the only way that ends (D4).
    static func afterUnexpectedQuit(resume: @escaping @MainActor () -> Bool) -> NoticeCenter.FeatureToast {
        NoticeCenter.FeatureToast(
            key: key, title: pausedTitle, detail: PauseReason.restartNeedsResume.words, tier: .p2,
            primary: NoticeCenter.FeatureToast.Action(resumeTitle, hint: resumeHint, perform: resume))
    }

    /// An automatic reason that needs an answer began.
    static func reason(_ reason: PauseReason) -> NoticeCenter.FeatureToast {
        NoticeCenter.FeatureToast(
            key: key, title: pausedTitle, detail: detail(reason), tier: .p2, role: .warning)
    }

    /// The reason without "Paused: ", which the title already says: "Your Mac is almost out of space".
    static func detail(_ reason: PauseReason) -> String {
        let prefix = "Paused: "
        guard reason.words.hasPrefix(prefix) else { return reason.words }
        let rest = reason.words.dropFirst(prefix.count)
        return rest.prefix(1).uppercased() + rest.dropFirst()
    }

    /// What VoiceOver hears for a state: the feature's name, then the state's words.
    static func spoken(_ state: AlwaysOnState) -> String {
        switch state {
        case .off: offTitle
        case .recording: onTitle
        case .paused:
            state.words.map { "Always-on is " + $0.prefix(1).lowercased() + $0.dropFirst() } ?? pausedTitle
        }
    }
}
