import AppKit
import HaloUI

/// The free menu bar beside the housing (improve-notch-island D6, report 17 §2.1). A side's gap is the distance
/// from the housing's edge to the nearest menu bar item on that side; an unknown side counts as 0, so only the
/// housing is a target there. Reads run off the main thread on the triggers the live link forwards (activation,
/// screen parameters, wake, Space, the status item's move or resize) and every 5 s only while a compact wing or
/// Aware shows; the hotkey and notice paths read only the cache.
@MainActor final class MenuBarGaps {
    /// One on-screen window as the window list reports it, in global CoreGraphics coordinates (y down).
    struct Window: Sendable, Equatable {
        var layer: Int
        var frame: CGRect
    }

    /// The housing and menu bar strip in CoreGraphics coordinates.
    struct Strip: Sendable, Equatable {
        var housingMinX: CGFloat
        var housingMaxX: CGFloat
        /// The screen's top edge (0 on the main display).
        var top: CGFloat
        var m: CGFloat

        /// From AppKit metrics; `primaryHeight` is the main display's height, which flips y.
        init(metrics: NotchMetrics, primaryHeight: CGFloat) {
            housingMinX = metrics.housing.minX
            housingMaxX = metrics.housing.maxX
            top = primaryHeight - metrics.top
            m = metrics.m
        }

        init(housingMinX: CGFloat, housingMaxX: CGFloat, top: CGFloat = 0, m: CGFloat) {
            self.housingMinX = housingMinX
            self.housingMaxX = housingMaxX
            self.top = top
            self.m = m
        }
    }

    /// The menu bar items' layer (`kCGStatusWindowLevel`).
    nonisolated static let statusLayer = 25
    static let periodicInterval: Duration = .seconds(5)
    static let confirmDelay: Duration = .milliseconds(100)

    typealias Reader = @Sendable () -> [Window]
    typealias Sleep = @Sendable (Duration) async -> Void

    private let reader: Reader
    private let sleep: Sleep
    private let primaryHeight: @MainActor () -> CGFloat
    private(set) var left: CGFloat?
    private(set) var right: CGFloat?
    private var refreshTask: Task<Void, Never>?
    private var periodicTask: Task<Void, Never>?
    #if DEBUG
        var hasPeriodicTimer: Bool { periodicTask != nil }
    #endif
    private var metrics: NotchMetrics?
    /// The cached gaps changed (nil is unknown).
    var onChange: (@MainActor (CGFloat?, CGFloat?) -> Void)?

    init(
        reader: @escaping Reader = MenuBarGaps.liveRead,
        sleep: @escaping Sleep = { try? await Task.sleep(for: $0) },
        primaryHeight: @escaping @MainActor () -> CGFloat = { NSScreen.screens.first?.frame.height ?? 0 }
    ) {
        self.reader = reader
        self.sleep = sleep
        self.primaryHeight = primaryHeight
    }

    /// One validity rule (D6): a layer-25 window in the strip right of the housing (top at the screen's top edge,
    /// height at most M + 1), none spanning the housing. Returns the right gap, or nil when unknown.
    nonisolated static func measureRight(_ windows: [Window], strip: Strip) -> CGFloat? {
        let items = windows.filter { $0.layer == statusLayer }
        let spans = items.contains { $0.frame.maxX > strip.housingMinX && $0.frame.minX < strip.housingMaxX }
        guard !spans else { return nil }
        let right = items.filter {
            $0.frame.minX >= strip.housingMaxX && abs($0.frame.minY - strip.top) < 0.5
                && $0.frame.height <= strip.m + 1
        }
        guard let nearest = right.map(\.frame.minX).min() else { return nil }
        return nearest - strip.housingMaxX
    }

    /// Two reads 100 ms apart that agree, or unknown.
    nonisolated static func confirm(_ first: CGFloat?, _ second: CGFloat?) -> CGFloat? {
        guard let first, let second, abs(first - second) < 0.5 else { return nil }
        return first
    }

    /// An environment change invalidates the click mask before any fresh window list can arrive.
    func refresh(metrics: NotchMetrics?) {
        self.metrics = metrics
        store(right: nil)
        readGaps()
    }

    /// Recheck off the main thread. Periodic reads in the same environment keep the confirmed gap until replaced.
    private func readGaps() {
        refreshTask?.cancel()
        guard let metrics else { return }
        let strip = Strip(metrics: metrics, primaryHeight: primaryHeight())
        let reader = reader
        let sleep = sleep
        refreshTask = Task { [weak self] in
            let first = await Task.detached { Self.measureRight(reader(), strip: strip) }.value
            await sleep(Self.confirmDelay)
            let second = await Task.detached { Self.measureRight(reader(), strip: strip) }.value
            guard !Task.isCancelled else { return }
            self?.store(right: Self.confirm(first, second))
        }
    }

    /// The 5 s timer runs only while a compact wing or Aware shows.
    func setPeriodic(_ on: Bool) {
        guard on != (periodicTask != nil) else { return }
        guard on else {
            periodicTask?.cancel()
            periodicTask = nil
            return
        }
        let sleep = sleep
        periodicTask = Task { [weak self] in
            while !Task.isCancelled {
                await sleep(Self.periodicInterval)
                guard let self, !Task.isCancelled else { return }
                self.readGaps()
            }
        }
    }

    private func store(right: CGFloat?) {
        // The left gap stays unknown in this change (D6).
        guard right != self.right || left != nil else { return }
        self.right = right
        left = nil
        onChange?(nil, right)
    }

    /// The live window list: on-screen windows' layers and bounds only, never names or owners.
    nonisolated static let liveRead: Reader = {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        return info.compactMap { entry in
            guard let layer = entry[kCGWindowLayer as String] as? Int,
                let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { return nil }
            return Window(layer: layer, frame: frame)
        }
    }
}
