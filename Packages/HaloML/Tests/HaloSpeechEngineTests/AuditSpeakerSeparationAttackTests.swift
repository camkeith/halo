import Foundation
import HaloCore
import Synchronization
import Testing

@testable import HaloSpeechEngine

/// Independent audit attacks on the separator's inputs and its gate (add-meeting-speakers slice 1). Compiles only
/// through `make test` (HaloML).
@Suite(.timeLimit(.minutes(1))) struct AuditSpeakerSeparationAttackTests {
    @Test func hostileFluidAudioSegmentsAreDropped() {
        let turns = SpeakerSeparator.turns(from: [
            (speaker: "S9", start: .nan, end: 1),
            (speaker: "S9", start: 0, end: .infinity),
            (speaker: "S9", start: -1, end: 2),
            (speaker: "S9", start: 3, end: 3),
            (speaker: "S9", start: 4, end: 3.5),
            // Shorter than half a millisecond: rounds to an empty turn and is dropped.
            (speaker: "S7", start: 5.0001, end: 5.0003),
            (speaker: "S2", start: 6, end: 7),
            (speaker: "S1", start: 1, end: 2),
            (speaker: "S2", start: 0.5, end: 0.9),
        ])
        #expect(
            turns == [
                SpeakerTurn(speaker: 0, start: 500, end: 900), SpeakerTurn(speaker: 1, start: 1_000, end: 2_000),
                SpeakerTurn(speaker: 0, start: 6_000, end: 7_000),
            ])
    }

    @Test func hostilePldaFilesThrow() {
        func file(_ base64: String) -> Data {
            Data(#"{"tensors":{"psi":{"data_base64":"\#(base64)"}}}"#.utf8)
        }
        #expect(throws: (any Error).self) { try SpeakerSeparator.pldaPsi(from: file("")) }
        #expect(throws: (any Error).self) { try SpeakerSeparator.pldaPsi(from: file("AAAA")) }  // 3 bytes
        #expect(throws: (any Error).self) { try SpeakerSeparator.pldaPsi(from: Data("{}".utf8)) }
        #expect(throws: (any Error).self) { try SpeakerSeparator.pldaPsi(from: Data("not json".utf8)) }
        // 1.0 as little-endian Float32, with a line break inside the base64.
        #expect((try? SpeakerSeparator.pldaPsi(from: file("AACA\\nPw=="))) == [1])
    }

    /// A read waiting on an open live meeting stops when its task is cancelled, not only on `cancel()`.
    @Test func aWaitingReadStopsWhenItsTaskIsCancelled() async {
        let gate = SeparationGate(openSessions: { 1 }, sleep: { _ in Thread.sleep(forTimeInterval: 0.005) })
        let task = Task.detached { try gate.waitUntilClear() }
        try? await Task.sleep(for: .milliseconds(50))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    /// Reads outside the track copy nothing and never trap.
    @Test func readsOutsideTheTrackCopyNothing() throws {
        let gate = SeparationGate(openSessions: { 0 })
        let source = PausingSampleSource(samples: [1, 2], gate: gate)
        var output = [Float](repeating: 7, count: 4)
        try output.withUnsafeMutableBufferPointer {
            try source.copySamples(into: $0.baseAddress!, offset: 10, count: 4)
        }
        try output.withUnsafeMutableBufferPointer {
            try source.copySamples(into: $0.baseAddress!, offset: -3, count: 1)
        }
        #expect(output == [Float(1) / 32_768, 7, 7, 7])
        try output.withUnsafeMutableBufferPointer { try source.copySamples(into: $0.baseAddress!, offset: 0, count: 0) }
    }

    /// Words placed against hostile turns: overlapping turns, a turn of zero length, and nothing within 500 ms.
    @Test func alignmentNeverGuessesFarAway() {
        let words = [
            TimedWord(text: "far", startMilliseconds: 10_000, endMilliseconds: 10_200),
            TimedWord(text: "near", startMilliseconds: 2_400, endMilliseconds: 2_450),
        ]
        let turns = [
            SpeakerTurn(speaker: 0, start: 0, end: 2_000), SpeakerTurn(speaker: 1, start: 1_000, end: 1_000),
        ]
        let placed = SpeakerAlignment.speakers(for: words, turns: turns)
        #expect(placed.first == .some(nil))
    }
}
