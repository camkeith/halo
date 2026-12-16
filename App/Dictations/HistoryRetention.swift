import AppKit
import HaloPlatform

/// Applies the dictation history windows to the library (add-dictation-history D5): once when started (the library
/// just opened) and after a settings change (debounced 500 ms), the windows are recomputed and swept; on wake and
/// every hour only the sweep runs, because every dictation already carries the windows it began with. All from one
/// object on the main actor. The store work runs in `apply`, off the main actor's executor while it awaits.
@MainActor final class HistoryRetention {
    /// The windows `LocalStore.applyDictationRetention` takes.
    struct Windows: Sendable, Equatable {
        /// Nil keeps dictations forever.
        var keepSeconds: TimeInterval?
        /// Nil keeps audio with its dictation.
        var audioSeconds: TimeInterval?
        var untilTranscribed: Bool
    }

    static let debounce = Duration.milliseconds(500)
    static let interval = Duration.seconds(3600)

    private let settings: DictationHistorySettings
    private let clock: any Clock<Duration>
    private let center: NotificationCenter
    /// The windows to recompute before the sweep, or nil for the sweep alone.
    private let apply: @MainActor (Windows?) async -> Void
    private var running = false
    private var hourly: Task<Void, Never>?
    private var pending: Task<Void, Never>?
    private var wake: (any NSObjectProtocol)?

    init(
        settings: DictationHistorySettings, clock: any Clock<Duration> = ContinuousClock(),
        center: NotificationCenter = NSWorkspace.shared.notificationCenter,
        apply: @escaping @MainActor (Windows?) async -> Void
    ) {
        self.settings = settings
        self.clock = clock
        self.center = center
        self.apply = apply
    }

    isolated deinit {
        stop()
    }

    static func windows(_ settings: DictationHistorySettings) -> Windows {
        Windows(
            keepSeconds: settings.keep.seconds, audioSeconds: settings.effectiveAudioSeconds,
            untilTranscribed: settings.audio == .untilTranscribed)
    }

    /// Applies the windows now and keeps them applied until `stop()`.
    func start() {
        guard !running else { return }
        running = true
        sweep(recompute: true)
        observeSettings()
        wake = center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) {
            [weak self] _ in
            MainActor.assumeIsolated { self?.sweep(recompute: false) }
        }
        hourly = Task { [weak self, clock] in
            while !Task.isCancelled {
                do { try await clock.sleep(for: Self.interval, tolerance: nil) } catch { return }
                self?.sweep(recompute: false)
            }
        }
    }

    func stop() {
        running = false
        hourly?.cancel()
        hourly = nil
        pending?.cancel()
        pending = nil
        if let wake { center.removeObserver(wake) }
        wake = nil
    }

    private func sweep(recompute: Bool) {
        guard running else { return }
        let windows = recompute ? Self.windows(settings) : nil
        Task { await apply(windows) }
    }

    private func observeSettings() {
        withObservationTracking {
            _ = settings.keep
            _ = settings.audio
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.running else { return }
                self.settingsChanged()
                self.observeSettings()
            }
        }
    }

    private func settingsChanged() {
        pending?.cancel()
        pending = Task { [weak self, clock] in
            do { try await clock.sleep(for: Self.debounce, tolerance: nil) } catch { return }
            self?.sweep(recompute: true)
        }
    }
}
