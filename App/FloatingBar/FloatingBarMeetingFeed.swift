import Foundation
import HaloPlatform
import HaloUI
import Observation

/// What the bar shows when dictation and a meeting both want it (add-meeting-capture D12, D15).
enum FloatingBarMeetingChoice: Equatable {
    /// Dictation's own states, or nothing: a dictation runs, or no meeting needs the bar.
    case dictation
    case meeting(MeetingBarState)
    /// The call offer, the bar's only meeting notice; every other meeting notice is a toast (#116).
    case notice(MeetingNotice)
    /// A meeting is open while the bar is hidden for presenting: the status item carries it.
    case hidden

    /// A dictation takes the bar while it runs; the offer, then meeting mode, take it while dictation is idle.
    /// A 1 hour or launch hide does not hide a live meeting or its notices (DESIGN.md Hidden); presenting hides both,
    /// and the coordinator already keeps offers off the bar then (D12). With `onNotch` the notch draws the meeting, so
    /// meeting mode stays off the bar; only the meeting moves, the call offer still shows here (add-notch-meetings D6).
    static func make(
        dictationIdle: Bool, activity: MeetingActivity, elapsedMilliseconds: Int, level: Double,
        notice: MeetingNotice?, hideState: CaptureHideState, onNotch: Bool = false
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
        if let state, !onNotch { return .meeting(state) }
        return .dictation
    }
}

/// The meeting side of the floating bar: meeting mode from `MeetingCoordinator.activity`, the coordinator's call
/// offer with its timer, and the bar's meeting buttons routed back to the coordinator. Every other meeting notice is
/// a toast (#116), queued by the notice center.
@MainActor final class FloatingBarMeetingFeed {
    /// Called when anything the bar shows for meetings changed.
    var onChange: (@MainActor () -> Void)?
    private(set) var notice: MeetingNotice?
    private(set) var coordinator: MeetingCoordinator?
    private let clock: any Clock<Duration>
    private var noticeTask: Task<Void, Never>?

    init(clock: any Clock<Duration> = ContinuousClock()) {
        self.clock = clock
    }

    /// Takes the coordinator's offers and follows its activity, timer and offer.
    func attach(_ coordinator: MeetingCoordinator) {
        self.coordinator = coordinator
        coordinator.onNotice = { [weak self] notice in self?.show(notice) }
        observe()
    }

    func choice(dictationIdle: Bool, hideState: CaptureHideState, onNotch: Bool = false) -> FloatingBarMeetingChoice {
        guard let coordinator else { return .dictation }
        return FloatingBarMeetingChoice.make(
            dictationIdle: dictationIdle, activity: coordinator.activity,
            elapsedMilliseconds: coordinator.elapsedMilliseconds, level: coordinator.level, notice: notice,
            hideState: hideState, onNotch: onNotch)
    }

    /// The louder track's smoothed level, read by the hourglass on its display link.
    var level: Double { coordinator?.level ?? FloatingBarMotion.stoppedLevelDBFS }

    /// Shows the offer for its duration; a newer offer replaces it.
    func show(_ notice: MeetingNotice) {
        self.notice = notice
        startTimer()
        onChange?()
    }

    /// The bar controller says on every sync whether the offer can be seen: not while a dictation holds the bar or
    /// while presenting. A hidden offer's time stops, and it gets its full time again once it can be seen (#192).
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

    /// An offer button: the offer goes, and the coordinator acts.
    func perform(_ action: MeetingNoticeAction) {
        dismissNotice()
        guard let coordinator else { return }
        Task { await coordinator.perform(action) }
    }

    /// The bar's Pause and Resume, one way each (add-notch-meetings D8): each is a no-op in the wrong state. The
    /// controller holds a double-click and a click just after the button changed (`FloatingBarController.pauseTapped`).
    func pause() {
        guard let coordinator else { return }
        Task { await coordinator.pause() }
    }

    func resume() {
        guard let coordinator else { return }
        Task { await coordinator.resume() }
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
        onChange?()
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

    /// An offer goes when its call does or a meeting starts.
    private func followCoordinator() {
        guard let coordinator else { return }
        switch notice {
        case .offer where coordinator.offer == nil:
            dismissNotice()
        case .offer:
            switch coordinator.activity {
            case .recording, .paused: dismissNotice()
            case .idle, .processing: onChange?()
            }
        default:
            onChange?()
        }
    }
}
