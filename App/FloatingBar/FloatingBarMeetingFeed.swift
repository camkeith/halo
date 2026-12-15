import Foundation
import HaloPlatform
import HaloUI
import Observation

/// What the bar shows when dictation and a meeting both want it (add-meeting-capture D12, D15).
enum FloatingBarMeetingChoice: Equatable {
    /// Dictation's own states, or nothing: a dictation runs, or no meeting needs the bar.
    case dictation
    case meeting(MeetingBarState)
    case notice(MeetingNotice)
    /// A meeting is open while the bar is hidden for presenting: the status item carries it.
    case hidden

    /// A dictation takes the bar while it runs; a meeting notice, then meeting mode, take it while dictation is idle.
    /// A 1 hour or launch hide does not hide a live meeting or its notices (DESIGN.md Hidden); presenting hides both,
    /// and the coordinator already keeps offers off the bar then (D12).
    static func make(
        dictationIdle: Bool, activity: MeetingActivity, elapsedMilliseconds: Int, level: Double,
        notice: MeetingNotice?, hideState: CaptureHideState
    ) -> FloatingBarMeetingChoice {
        guard dictationIdle else { return .dictation }
        let elapsed = TimeInterval(elapsedMilliseconds) / 1_000
        let state: MeetingBarState? =
            switch activity {
            case .recording: .recording(elapsed: elapsed, level: level)
            case .paused: .paused(elapsed: elapsed)
            case .idle, .processing: nil
            }
        if hideState == .hiddenWhilePresenting { return state == nil ? .dictation : .hidden }
        if let notice { return .notice(notice) }
        if let state { return .meeting(state) }
        return .dictation
    }
}

/// The meeting side of the floating bar: meeting mode from `MeetingCoordinator.activity`, the coordinator's notices
/// with their timers, and the bar's meeting buttons routed back to the coordinator.
@MainActor final class FloatingBarMeetingFeed {
    /// Called when anything the bar shows for meetings changed.
    var onChange: (@MainActor () -> Void)?
    private(set) var notice: MeetingNotice?
    /// Notices waiting for the bar, oldest first (#192).
    private(set) var queued: [MeetingNotice] = []
    private(set) var coordinator: MeetingCoordinator?
    private let clock: any Clock<Duration>
    private var noticeTask: Task<Void, Never>?

    init(clock: any Clock<Duration> = ContinuousClock()) {
        self.clock = clock
    }

    /// Takes the coordinator's notices and follows its activity, timer and offer.
    func attach(_ coordinator: MeetingCoordinator) {
        self.coordinator = coordinator
        coordinator.onNotice = { [weak self] notice in self?.show(notice) }
        observe()
    }

    func choice(dictationIdle: Bool, hideState: CaptureHideState) -> FloatingBarMeetingChoice {
        guard let coordinator else { return .dictation }
        return FloatingBarMeetingChoice.make(
            dictationIdle: dictationIdle, activity: coordinator.activity,
            elapsedMilliseconds: coordinator.elapsedMilliseconds, level: coordinator.level, notice: notice,
            hideState: hideState)
    }

    /// The louder track's smoothed level, read by the hourglass on its display link.
    var level: Double { coordinator?.level ?? FloatingBarMotion.stoppedLevelDBFS }

    /// Shows `notice` for its duration. A notice on the bar keeps its full time and a new one waits behind it, so
    /// the consent reminder is read before the presenting hint (#192). A newer notice of the same kind replaces the
    /// shown or waiting one. An urgent notice (a stop, a silent or lost track: VoiceOver's high priority) shows at
    /// once and puts the one it interrupts back at the front.
    func show(_ notice: MeetingNotice) {
        queued.removeAll { Self.sameKind($0, notice) }
        guard let current = self.notice, applies(current), !Self.sameKind(current, notice) else {
            return present(notice)
        }
        if Self.isUrgent(notice), !Self.isUrgent(current) {
            queued.insert(current, at: 0)
            present(notice)
        } else {
            queued.append(notice)
        }
    }

    private func present(_ notice: MeetingNotice) {
        self.notice = notice
        startTimer()
        onChange?()
    }

    /// The bar controller says on every sync whether a meeting notice can be seen: not while a dictation holds
    /// the bar or while presenting. A hidden notice's time stops, and it gets its full time again once it can be
    /// seen, so a dictation cannot run the consent reminder out unseen (#192).
    func setNoticeVisible(_ visible: Bool) {
        guard visible != noticeVisible else { return }
        noticeVisible = visible
        if visible {
            startTimer()
        } else {
            noticeTask?.cancel()
            noticeTask = nil
        }
    }

    private var noticeVisible = true

    private func startTimer() {
        noticeTask?.cancel()
        noticeTask = nil
        guard noticeVisible, let notice else { return }
        let clock = clock
        noticeTask = Task { [weak self] in
            do {
                try await clock.sleep(for: .milliseconds(Int(notice.duration * 1_000)))
            } catch {
                return
            }
            guard let self, self.notice == notice else { return }
            self.dismissNotice()
        }
    }

    /// A notice button: the notice goes, and the coordinator acts.
    func perform(_ action: MeetingNoticeAction) {
        dismissNotice()
        guard let coordinator else { return }
        Task { await coordinator.perform(action) }
    }

    /// The bar's Pause or Resume.
    func togglePause() {
        guard let coordinator else { return }
        Task {
            if case .paused = coordinator.activity {
                await coordinator.resume()
            } else {
                await coordinator.pause()
            }
        }
    }

    /// The bar's Stop.
    func stop() {
        guard let coordinator else { return }
        Task { await coordinator.stop(reason: .owner) }
    }

    /// A click on the bar's body opens the meeting.
    func openMeeting() {
        guard let coordinator, let id = coordinator.currentMeetingID else { return }
        coordinator.onOpenMeeting?(id)
    }

    private func dismissNotice() {
        noticeTask?.cancel()
        noticeTask = nil
        guard notice != nil else { return }
        notice = nil
        if let next = nextQueued() { return present(next) }
        onChange?()
    }

    /// The oldest waiting notice that still applies: an offer only while its call lasts and no meeting is open,
    /// and a stop notice only while no meeting is open.
    private func nextQueued() -> MeetingNotice? {
        queued.removeAll { !applies($0) }
        return queued.isEmpty ? nil : queued.removeFirst()
    }

    private func applies(_ notice: MeetingNotice) -> Bool {
        guard let coordinator else { return true }
        let open: Bool =
            switch coordinator.activity {
            case .recording, .paused: true
            case .idle, .processing: false
            }
        switch notice {
        case .offer: return coordinator.offer != nil && !open
        case .stopped: return !open
        default: return true
        }
    }

    static func isUrgent(_ notice: MeetingNotice) -> Bool {
        MeetingAnnouncer.announcement(for: notice).1 == .high
    }

    static func sameKind(_ lhs: MeetingNotice, _ rhs: MeetingNotice) -> Bool {
        switch (lhs, rhs) {
        case (.offer, .offer), (.stopped, .stopped), (.othersSilent, .othersSilent),
            (.othersUnavailable, .othersUnavailable), (.consentReminder, .consentReminder),
            (.recovered, .recovered), (.diskLow, .diskLow), (.diskTooLow, .diskTooLow),
            (.microphoneUnavailable, .microphoneUnavailable), (.presentingHint, .presentingHint):
            true
        default: false
        }
    }

    private func observe() {
        guard let coordinator else { return }
        withObservationTracking {
            _ = coordinator.activity
            _ = coordinator.elapsedMilliseconds
            _ = coordinator.offer
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.followCoordinator()
                self?.observe()
            }
        }
    }

    /// An offer goes when its call does; an offer or a stop notice goes when a meeting starts.
    private func followCoordinator() {
        guard let coordinator else { return }
        switch notice {
        case .offer where coordinator.offer == nil:
            dismissNotice()
        case .offer, .stopped:
            switch coordinator.activity {
            case .recording, .paused: dismissNotice()
            case .idle, .processing: onChange?()
            }
        default:
            onChange?()
        }
    }
}
