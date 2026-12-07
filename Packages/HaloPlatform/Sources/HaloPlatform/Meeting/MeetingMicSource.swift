/// Where a meeting's Me track comes from (add-meeting-capture D2): the live source is a `CaptureClient` of the
/// app's one `CaptureHub`; tests and the g0 meeting load pass a fixture source.
public protocol MeetingMicSource: Sendable {
    /// A new timed recording: 16 kHz chunks with the host time of their first sample.
    func timedChunks() -> AsyncStream<TimedChunk>
}

extension CaptureClient: MeetingMicSource {
    /// The client's timed recording (`beginTimedRecording()`); the hub is thread safe, so any caller may open it.
    public nonisolated func timedChunks() -> AsyncStream<TimedChunk> {
        hub.beginTimedRecording(id)
    }
}
