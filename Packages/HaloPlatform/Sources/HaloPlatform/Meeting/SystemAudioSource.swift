/// Why the system audio source rebuilt its tap (add-meeting-capture D3); the raw values are the
/// `meeting tap rebuild reason=` log codes.
public enum SystemAudioRebuildReason: String, Sendable, Equatable {
    /// The default output device changed.
    case output
    /// The tap's format changed.
    case format
    /// `coreaudiod` restarted.
    case service
    /// The call app's Core Audio process membership changed.
    case processes
    /// No IO cycle for 3 s while another process played audio.
    case stalled
}

/// What the system audio source reports besides audio (add-meeting-capture D3).
public enum SystemAudioEvent: Sendable, Equatable {
    /// The tap was rebuilt; the next chunk is a discontinuity. `.stalled`: no IO cycle for 3 s while another
    /// process played audio.
    case rebuilt(SystemAudioRebuildReason)
    /// A second stall within 10 s of the first: the source stopped and the Others track is lost.
    case unavailable
}

/// One start of the Others track. Both streams end when this capture stops, even if the same source starts again.
public struct SystemAudioRecording: Sendable {
    /// 16 kHz mono chunks with the host time of their first sample.
    public let chunks: AsyncStream<TimedChunk>
    public let events: AsyncStream<SystemAudioEvent>

    /// The source's ends of the streams, retained until all queued PCM and events have been sent.
    public struct Sender: Sendable {
        public let recording: SystemAudioRecording
        public let chunks: AsyncStream<TimedChunk>.Continuation
        public let events: AsyncStream<SystemAudioEvent>.Continuation

        public init() {
            let (chunks, chunkSender) = AsyncStream.makeStream(of: TimedChunk.self)
            let (events, eventSender) = AsyncStream.makeStream(of: SystemAudioEvent.self)
            recording = SystemAudioRecording(chunks: chunks, events: events)
            self.chunks = chunkSender
            self.events = eventSender
        }

        public func finish() {
            chunks.finish()
            events.finish()
        }
    }
}

/// The meeting's Others track (add-meeting-capture D3). The live source is `SystemAudioTap`.
public protocol SystemAudioSource: AnyObject, Sendable {
    /// Starts capturing the configured audio source. Returns the existing recording if already running.
    func start() throws -> SystemAudioRecording
    /// Stops capture, sends its already-staged tail, and finishes both streams before returning.
    func stop()
}
