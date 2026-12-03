import AppKit
import HaloPlatform
import Observation

/// The one health report Halo shows everywhere (design.md D11). It checks at once when Halo becomes active and
/// when the Mac wakes, and every 500 ms while onboarding, the guide or Diagnostics holds a live token.
@MainActor @Observable final class HealthMonitor {
    /// Changes only when a check's answer changes.
    private(set) var report: HealthReport
    /// The time of the last check, shown in Diagnostics.
    private(set) var checkedAt: Date

    @ObservationIgnored private let probes: PermissionProbes
    @ObservationIgnored private let facts: SystemFacts
    @ObservationIgnored private let pollInterval: Duration
    @ObservationIgnored private var liveCount = 0
    @ObservationIgnored private var polling: Task<Void, Never>?
    @ObservationIgnored private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []

    init(probes: PermissionProbes, facts: SystemFacts, pollInterval: Duration = .milliseconds(500)) {
        self.probes = probes
        self.facts = facts
        self.pollInterval = pollInterval
        report = HealthReport.check(probes, facts: facts)
        checkedAt = Date()
        observe(NotificationCenter.default, NSApplication.didBecomeActiveNotification)
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification)
    }

    isolated deinit {
        polling?.cancel()
        for observer in observers { observer.center.removeObserver(observer.token) }
    }

    /// Runs the probes now.
    func refresh() {
        let next = HealthReport.check(probes, facts: facts)
        if next != report { report = next }
        checkedAt = Date()
    }

    /// Keeps the monitor polling until the token ends; polling stops when no token is held.
    func beginLive() -> LiveToken {
        liveCount += 1
        if polling == nil {
            polling = Task { [weak self, pollInterval] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: pollInterval)
                    self?.refresh()
                }
            }
        }
        return LiveToken(monitor: self)
    }

    fileprivate func endLive() {
        liveCount -= 1
        if liveCount == 0 {
            polling?.cancel()
            polling = nil
        }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        observers.append((center, token))
    }

    /// Holds the monitor live; `end()` or deinit releases it once.
    final class LiveToken {
        private weak var monitor: HealthMonitor?
        private var ended = false

        fileprivate init(monitor: HealthMonitor) {
            self.monitor = monitor
        }

        func end() {
            guard !ended else { return }
            ended = true
            monitor?.endLive()
        }

        isolated deinit {
            end()
        }
    }
}
