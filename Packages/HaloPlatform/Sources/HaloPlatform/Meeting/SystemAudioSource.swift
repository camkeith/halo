/// Why the system audio source rebuilt its tap (add-meeting-capture D3); the raw values are the
/// `meeting tap rebuild reason=` log codes.
public enum SystemAudioRebuildReason: String, Sendable, Equatable {
    /// The default output device changed.
    case output
    /// The tap's format changed.
    case format
    /// `coreaudiod` restarted.
    case service
    /// No IO cycle for 3 s while another process played audio.
    case stalled
}

/// What the system audio source reports besides audio (add-meeting-capture D3).
public enum SystemAudioEvent: Sendable, Equatable {
    /// The tap was rebuilt; the next chunk is a discontinuity.
    case rebuilt(SystemAudioRebuildReason)
    /// No IO cycle for 3 s while another process played audio.
    case stalled
    /// A second stall within 10 s of the first: the source stopped and the Others track is lost.
    case unavailable
}

/// The meeting's Others track (add-meeting-capture D3): `SystemAudioTap` is the live source, tests use a
/// synthetic one. One source per meeting; `chunks` and `events` stay open across `stop()` and `start()` and end
/// when the source is released.
public protocol SystemAudioSource: AnyObject, Sendable {
    /// 16 kHz mono chunks with the host time of their first sample.
    var chunks: AsyncStream<TimedChunk> { get }
    var events: AsyncStream<SystemAudioEvent> { get }
    /// Starts capturing every process's output except Halo's. Throws when the tap cannot be built.
    func start() throws
    func stop()
}
