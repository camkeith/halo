import AppKit
import HaloData
import HaloNotes
import HaloUI
import XCTest

@testable import Halo

/// The busy window of a Halo write to an open 50,000-word note (add-notes-editor D5, D15, K7): save, the real
/// HaloNotes parse, the store write in a temporary library and the reload. Opt-in, in an `-O` build on the M4 Max,
/// never in CI: `TEST_RUNNER_HALO_PERF_TESTS=1 make test BUILD_SETTINGS='SWIFT_OPTIMIZATION_LEVEL=-O'`. Pass: p95
/// under 200 ms over 20 writes.
@MainActor final class BusyWindowPerformanceTests: XCTestCase {
    static let writes = 20
    static let budget = 0.200

    func testBusyWindowOnTheLargeFixture() async throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["HALO_PERF_TESTS"] == "1",
            "opt-in: TEST_RUNNER_HALO_PERF_TESTS=1 make test BUILD_SETTINGS='SWIFT_OPTIMIZATION_LEVEL=-O'")
        let rig = try await NotesRig()
        defer { rig.close() }
        let body = NoteFixture.large(words: 50_000, seed: 15)
        let id = try await rig.store.createNote(title: "Large", body: body, at: rig.instant)
        let session = try await rig.open(id)
        await session.view.sourceStyler?.waitUntilIdle()

        var seconds: [Double] = []
        for index in 0..<Self.writes {
            rig.tick()
            // Typing between writes, saved before the clock starts: the busy window is the time the editor is
            // read-only (the write, its parse and the reload), not the save that comes before it.
            session.view.setSelectedRange(NSRange(location: session.view.string.utf16.count, length: 0))
            type("x", in: session.view)
            await session.flush()
            let start = ContinuousClock.now
            try await rig.coordinator.setProperty(noteID: id, name: "run", value: .scalar("\(index)"))
            let elapsed = start.duration(to: .now).components
            seconds.append(Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18)
            XCTAssertFalse(session.view.isBusy)
        }
        let sorted = seconds.sorted()
        let p50 = sorted[sorted.count / 2]
        let p95 = sorted[min(sorted.count - 1, Int((Double(sorted.count) * 0.95).rounded(.up)) - 1)]
        let line = String(
            format: "Busy window p50 %.1f ms p95 %.1f ms max %.1f ms\n", p50 * 1_000, p95 * 1_000, sorted.last! * 1_000)
        print(line, terminator: "")
        // The run's numbers, for design.md "Measurements" (the repository's gitignored build folder).
        let report = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "build/busy-window.txt")
        try? Data(line.utf8).write(to: report)
        XCTAssertLessThan(p95, Self.budget)
    }
}
