import Darwin
import Testing

@testable import HaloPlatform

/// The hub client as the meeting's Me source (add-meeting-capture D2): the protocol is only a seam over
/// `beginTimedRecording()`.
@MainActor @Suite struct MeetingMicSourceTests {
    /// Chunks relative to the first cycle's host time, from a client whose recording starts before any cycle.
    private func record(_ open: (CaptureClient) -> AsyncStream<TimedChunk>) async throws -> [TimedChunk] {
        let rig = HubRig(signal: { Float($0 % 977) / 977 })
        let client = rig.hub.client()
        try client.start()
        let recording = TimedRecording(open(client))
        // Cycles stamped after the start instant, so the recording begins at the first sample.
        let base = mach_absolute_time() + SyntheticInput.ticks(seconds: 1)
        await rig.step(94, hostTimes: HubRig.times(from: base))
        client.stop()
        return await recording.all().map { chunk in
            TimedChunk(samples: chunk.samples, hostTime: chunk.hostTime - base, discontinuity: chunk.discontinuity)
        }
    }

    @Test func theProtocolYieldsTheTimedRecording() async throws {
        let direct = try await record { $0.beginTimedRecording() }
        let viaProtocol = try await record { client in
            let source: any MeetingMicSource = client
            return source.timedChunks()
        }
        try #require(direct.count >= 9)
        #expect(direct == viaProtocol)
        #expect(direct.first?.hostTime == 0)
    }
}
