import FluidAudio
import Foundation
import HaloCore
import Synchronization
import Testing

@testable import HaloSpeechEngine

/// The separator's pausing source, its own threads, FluidAudio's ids as turns, and loading from the verified install
/// only (add-meeting-speakers D1 to D3).
@Suite(.timeLimit(.minutes(1))) struct SpeakerSeparatorTests {
    /// A clock that moves only when the gate sleeps.
    final class ManualClock: Sendable {
        let origin = ContinuousClock.now
        let elapsed = Mutex(Duration.zero)

        var now: ContinuousClock.Instant { origin + elapsed.withLock { $0 } }
        func advance(_ duration: Duration) { elapsed.withLock { $0 += duration } }
        func at(_ milliseconds: Int) -> ContinuousClock.Instant { origin + .milliseconds(milliseconds) }
    }

    /// Task 1.1: the trait compiled the offline diarizer into FluidAudio.
    @Test func theDiarizerTraitIsCompiledIn() {
        #expect(String(describing: OfflineDiarizerManager.self) == "OfflineDiarizerManager")
    }

    /// A read waits while a session is open and for one second after it was last seen open, then returns the samples.
    @Test func aReadWaitsWhileASessionIsOpenAndOneSecondAfter() throws {
        let clock = ManualClock()
        let gate = SeparationGate(
            openSessions: { clock.now < clock.at(300) ? 1 : 0 }, now: { clock.now }, sleep: { clock.advance($0) })
        let source = PausingSampleSource(samples: [0, 16_384, -32_768, 32_767], gate: gate)
        var output = [Float](repeating: 9, count: 6)
        try output.withUnsafeMutableBufferPointer { try source.copySamples(into: $0.baseAddress!, offset: 1, count: 6) }
        // Last seen open at 250 ms (the poll before 300 ms), so the read returns at the first poll at or after 1,250 ms.
        #expect(clock.elapsed.withLock { $0 } == .milliseconds(1_250))
        #expect(gate.pausedMilliseconds == 1_250)
        #expect(output == [0.5, -1, Float(32_767) / 32_768, 9, 9, 9])
    }

    @Test func aReadWaitsOneSecondAfterTheLastCloseItNeverSaw() throws {
        let clock = ManualClock()
        let gate = SeparationGate(
            openSessions: { 0 }, lastClosed: { clock.at(-200) }, now: { clock.now }, sleep: { clock.advance($0) })
        try gate.waitUntilClear()
        #expect(clock.elapsed.withLock { $0 } == .milliseconds(800))
        let free = SeparationGate(openSessions: { 0 }, now: { clock.now }, sleep: { _ in Issue.record("slept") })
        try free.waitUntilClear()
        #expect(free.pausedMilliseconds == 0)
    }

    /// The load's wait polls without blocking a thread and keeps the same one-second rule; a cancel ends it.
    @Test func theLoadWaitHoldsWithoutBlockingAThread() async throws {
        let clock = ManualClock()
        let gate = SeparationGate(
            openSessions: { clock.now < clock.at(300) ? 1 : 0 }, now: { clock.now },
            sleep: { _ in Issue.record("blocked a thread") }, pause: { clock.advance($0) })
        try await gate.clear()
        #expect(clock.elapsed.withLock { $0 } == .milliseconds(1_250))
        #expect(gate.pausedMilliseconds == 1_250)
        let held = SeparationGate(openSessions: { 1 }, pause: { _ in try await Task.sleep(for: .milliseconds(1)) })
        let waiting = Task { try await held.clear() }
        await eventually("the wait has started") { held.pausedMilliseconds > 0 }
        held.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
        let cancelledTask = Task {
            try await SeparationGate(openSessions: { 1 }, pause: { try await Task.sleep(for: $0) }).clear()
        }
        cancelledTask.cancel()
        await #expect(throws: CancellationError.self) { try await cancelledTask.value }
    }

    @Test func aCancelDuringTheWaitThrows() {
        let clock = ManualClock()
        let steps = Mutex(0)
        let gateBox = Mutex<SeparationGate?>(nil)
        let gate = SeparationGate(
            openSessions: { 1 }, now: { clock.now },
            sleep: { duration in
                clock.advance(duration)
                if steps.withLock({
                    $0 += 1
                    return $0
                }) == 3 {
                    gateBox.withLock { $0?.cancel() }
                }
            })
        gateBox.withLock { $0 = gate }
        let source = PausingSampleSource(samples: [1, 2, 3], gate: gate)
        var output = [Float](repeating: 0, count: 3)
        #expect(throws: CancellationError.self) {
            try output.withUnsafeMutableBufferPointer {
                try source.copySamples(into: $0.baseAddress!, offset: 0, count: 3)
            }
        }
        #expect(steps.withLock { $0 } == 3)
        #expect(output == [0, 0, 0])
        // Once cancelled, every later read throws at once.
        #expect(throws: CancellationError.self) { try gate.waitUntilClear() }
    }

    @Test func readsOutsideTheTrackCopyOnlyWhatExists() throws {
        let gate = SeparationGate(openSessions: { 0 })
        let source = PausingSampleSource(samples: [16_384, 16_384], gate: gate)
        var output = [Float](repeating: 7, count: 3)
        try output.withUnsafeMutableBufferPointer { try source.copySamples(into: $0.baseAddress!, offset: 5, count: 3) }
        #expect(output == [7, 7, 7])
        try output.withUnsafeMutableBufferPointer {
            try source.copySamples(into: $0.baseAddress!, offset: -1, count: 3)
        }
        #expect(output == [0.5, 0.5, 7])
        #expect(source.sampleCount == 2)
    }

    /// Two reads wait at once on the run's own queue, and 16 other tasks on Swift's shared pool still finish.
    @Test func waitingReadsRunOnTheRunsOwnQueueAndBlockNoSharedThread() async throws {
        let open = Mutex(1)
        let gate = SeparationGate(openSessions: { open.withLock { $0 } }, lastClosed: { nil })
        let source = PausingSampleSource(samples: [Int16](repeating: 16_384, count: 64), gate: gate)
        let labels = Mutex<[String]>([])
        let waiting = Mutex(0)
        let reads = Task {
            try await withTaskExecutorPreference(SeparationExecutor()) {
                try await withThrowingTaskGroup(of: Float.self) { group in
                    for _ in 0..<2 {
                        group.addTask(priority: .userInitiated) {
                            labels.withLock { $0.append(String(cString: __dispatch_queue_get_label(nil))) }
                            waiting.withLock { $0 += 1 }
                            var value: Float = 0
                            try withUnsafeMutablePointer(to: &value) {
                                try source.copySamples(into: $0, offset: 0, count: 1)
                            }
                            return value
                        }
                    }
                    return try await group.reduce(0, +)
                }
            }
        }
        await eventually("both reads are waiting") { waiting.withLock { $0 } == 2 }
        let others = await withTaskGroup(of: Int.self) { group in
            for index in 0..<16 { group.addTask { (0..<1_000).reduce(index, +) } }
            return await group.reduce(0, +)
        }
        #expect(others == (0..<16).reduce(0, +) + 16 * (0..<1_000).reduce(0, +))
        open.withLock { $0 = 0 }
        #expect(try await reads.value == 1)
        #expect(labels.withLock { $0 } == [SeparationExecutor.label, SeparationExecutor.label])
    }

    @Test func fluidAudioIdsBecomeIndexesByFirstSpeech() {
        let turns = SpeakerSeparator.turns(from: [
            (speaker: "S2", start: 0.5, end: 1.25),
            (speaker: "S1", start: 1.25, end: 3),
            (speaker: "S2", start: 3, end: 3.5),
            (speaker: "S3", start: .nan, end: 4),
            (speaker: "S3", start: 5, end: .infinity),
            (speaker: "S3", start: 6, end: 6),
            (speaker: "S3", start: -1, end: 0.2),
            (speaker: "S4", start: 7, end: 8),
        ])
        #expect(
            turns == [
                SpeakerTurn(speaker: 0, start: 500, end: 1_250), SpeakerTurn(speaker: 1, start: 1_250, end: 3_000),
                SpeakerTurn(speaker: 0, start: 3_000, end: 3_500), SpeakerTurn(speaker: 2, start: 7_000, end: 8_000),
            ])
        #expect(SpeakerSeparator.turns(from: []).isEmpty)
    }

    @Test func pldaPsiDecodesLittleEndianFloats() throws {
        let floats: [Float] = [1.5, -2, 0.25]
        var bytes = Data()
        for value in floats { withUnsafeBytes(of: value.bitPattern.littleEndian) { bytes.append(contentsOf: $0) } }
        let json = #"{"tensors":{"psi":{"shape":[3],"data_base64":"\#(bytes.base64EncodedString())"},"other":{}}}"#
        #expect(try SpeakerSeparator.pldaPsi(from: Data(json.utf8)) == [1.5, -2, 0.25])
        for bad in [#"{"tensors":{"psi":{"data_base64":""}}}"#, #"{"tensors":{"psi":{"data_base64":"AAA="}}}"#, "{}"] {
            #expect(throws: (any Error).self) { try SpeakerSeparator.pldaPsi(from: Data(bad.utf8)) }
        }
    }

    @Test func theConfigurationUsesBatchEightAndOneSpeakerAtATime() {
        let config = SpeakerSeparator.configuration
        #expect(config.segmentation.batchSize == 8)
        #expect(config.postProcessing.exclusiveSegments)
        #expect(config.clustering.numSpeakers == nil)
    }

    /// Not installed, or an install that fails verification: no separation, and the loader never runs.
    @Test func noSeparationWithoutAVerifiedInstall() async throws {
        let store = try FakeStore()
        defer { store.remove() }
        let loads = Mutex(0)
        let engine = SpeechEngine(
            loader: FakeLoader(runners: [:]).load, apple: FakeAppleBackend(languages: []), root: store.root,
            specs: store.specs, keepAlive: {}, separationSpec: store.separationSpec,
            separationLoader: { _ in
                loads.withLock { $0 += 1 }
                return FakeSeparation()
            })
        #expect(await engine.speakerSeparation() == nil)
        let directory = ModelStoreLocation.installDirectory(for: store.separationSpec, root: store.root)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let empty = try #require(await engine.speakerSeparation())
        #expect(await empty.load() == nil)
        #expect(loads.withLock { $0 } == 0)
        try store.install(store.separationSpec)
        let installed = try #require(await engine.speakerSeparation())
        #expect(await installed.load() != nil)
        #expect(loads.withLock { $0 } == 1)
    }
}
