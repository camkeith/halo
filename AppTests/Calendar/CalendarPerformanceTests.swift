import AppKit
import HaloCore
import HaloUI
import Testing

@testable import Halo

/// Opt-in budgets (add-calendar-views D25): `TEST_RUNNER_HALO_PERF_TESTS=1 make test`, never in CI, on an optimized
/// build and an idle Mac. Each prints its figure for design.md Records.
private let runsPerformance = ProcessInfo.processInfo.environment["HALO_PERF_TESTS"] == "1"

private func p95(_ samples: [Duration]) -> Duration { samples.sorted()[Int(Double(samples.count - 1) * 0.95)] }

/// `count` one-hour events over the two weeks around December 7, 2026.
private func fortnight(_ count: Int) -> [FakeCalendarDatabase.Event] {
    (0..<count).map { index in
        FakeCalendar.event(
            FakeCalendar.fields(
                "event\(index)", title: "Event \(index)",
                start: FakeCalendar.date(1 + index % 21, 8 + index * 7 % 10, index * 15 % 60)))
    }
}

@MainActor @Suite(.serialized, .enabled(if: runsPerformance)) struct CalendarReloadPerformanceTests {
    /// A change message to the new title in the drawn model, 120 ms of coalescing included.
    @Test func aChangeReachesTheGridUnderThreeHundredMilliseconds() async throws {
        let rig = try CalendarGridRig(events: fortnight(300))
        defer { rig.close() }
        _ = try await rig.ready(Set((0..<300).map { "event\($0)" }))
        let key = CalendarGridRig.key("event6")
        let clock = ContinuousClock()
        var samples: [Duration] = []
        for round in 0..<20 {
            rig.fixture.model.database.update(itemID: "event6") { $0.fields.title = "Round \(round)" }
            let started = clock.now
            rig.fixture.model.backend.postChange()
            while rig.model.occurrences[key]?.title != "Round \(round)", clock.now - started < .seconds(5) {
                try await Task.sleep(for: .milliseconds(1))
            }
            rig.host.layoutSubtreeIfNeeded()
            samples.append(clock.now - started)
        }
        print("calendar change to grid p95 \(p95(samples))")
        #expect(p95(samples) < timingBudget(.milliseconds(300)))
    }
}

@MainActor @Suite(.serialized, .enabled(if: runsPerformance)) struct CalendarPopoverPerformanceTests {
    /// An arrow moves the open popover and lays out its new content within a 120 Hz frame.
    @Test func anArrowMoveFitsOneFrame() async throws {
        let rig = try CalendarGridRig(events: [
            CalendarModelHarness.event("a", title: "First", day: 9, hour: 10),
            CalendarModelHarness.event("b", title: "Second", day: 9, hour: 12),
        ])
        defer { rig.close() }
        _ = try await rig.ready(["a", "b"])
        let child = try await rig.open("a")
        let clock = ContinuousClock()
        var samples: [Duration] = []
        for round in 0..<40 {
            let started = clock.now
            try rig.press(round.isMultiple(of: 2) ? .down : .up, in: child)
            child.contentView?.layoutSubtreeIfNeeded()
            samples.append(clock.now - started)
            try await Task.sleep(for: .milliseconds(30))
        }
        print("calendar popover arrow move p95 \(p95(samples))")
        #expect(p95(samples) < timingBudget(.microseconds(8_333)))
    }
}

@MainActor @Suite(.serialized, .enabled(if: runsPerformance)) struct DayStripFramePerformanceTests {
    /// The main-thread work of each frame while the strip travels 21 days over a 60-event fortnight.
    @Test func aTwentyOneDaySwipeHoldsTheFrameBudget() async throws {
        let rig = try CalendarGridRig(events: fortnight(60))
        defer { rig.close() }
        let strip = try await rig.ready(Set((0..<60).map { "event\($0)" }))
        rig.fixture.model.setAccessibility(reduceMotion: false)
        try await Task.sleep(for: .milliseconds(100))
        let clock = ContinuousClock()
        let step = strip.configuration.columnWidth / 6
        var samples: [Duration] = []
        for frame in 0..<126 {
            let sample = DayStripScrollSample(dx: -step, dy: 0, phase: frame == 0 ? .began : .changed)
            let started = clock.now
            strip.handle(sample)
            rig.host.layoutSubtreeIfNeeded()
            rig.host.displayIfNeeded()
            samples.append(clock.now - started)
            try await Task.sleep(for: .milliseconds(2))
        }
        strip.handle(DayStripScrollSample(dx: 0, dy: 0, phase: .cancelled))
        print("calendar strip frame p95 \(p95(samples)) worst \(samples.max() ?? .zero)")
        #expect(p95(samples) < timingBudget(.microseconds(8_333)))
        #expect((samples.max() ?? .zero) < timingBudget(.microseconds(16_700)))
    }
}
