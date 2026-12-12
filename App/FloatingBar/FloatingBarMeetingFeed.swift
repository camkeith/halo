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

    /// Shows `notice` for its duration; a newer notice replaces it.
    func show(_ notice: MeetingNotice) {
        self.notice = notice
        noticeTask?.cancel()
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
        onChange?()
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
