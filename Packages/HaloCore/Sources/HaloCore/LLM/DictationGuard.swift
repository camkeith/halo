import Foundation

/// Protects dictation from background work (add-llm-service D9, synthesis D9): held from each session's keyDown
/// until 1 s after its settled event. Overlapping sessions hold until the last one settles plus the hold-over. A
/// settled event without a keyDown changes nothing, and so does the second settled of a session that Esc cancelled and
/// Halo then refused at a password field (fix-secure-field-history). There is no elapsed-time release, because
/// hands-free sessions can run for many minutes and every keyDown has at least one settled.
public struct DictationGuard: Sendable {
    /// How long the guard stays held after the last open session settles.
    public static let holdOver: Duration = .seconds(1)

    private var open: Set<UUID> = []
    /// The latest end of a settled session's hold-over, also while another session is open.
    private var ends: ContinuousClock.Instant?
    /// The instant the hold-over ends, once no session is open.
    public private(set) var releaseTime: ContinuousClock.Instant?

    public init() {}

    public mutating func keyDown(session: UUID) {
        open.insert(session)
        releaseTime = nil
    }

    /// A voice command settles with no hold-over, because its own rewrite starts then (add-voice-commands D3). It
    /// never shortens the hold-over of a dictation that settled just before it.
    public mutating func settled(
        session: UUID, at instant: ContinuousClock.Instant, holdOver: Duration = Self.holdOver
    ) {
        guard open.remove(session) != nil else { return }
        ends = max(ends ?? instant, instant + holdOver)
        if open.isEmpty { releaseTime = ends }
    }

    public func isHeld(at instant: ContinuousClock.Instant) -> Bool {
        if !open.isEmpty { return true }
        guard let releaseTime else { return false }
        return instant < releaseTime
    }
}
