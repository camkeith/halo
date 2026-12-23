import SwiftUI

extension EnvironmentValues {
    /// Snapshot runs set this so the check track draws its segment at its first frame instead of moving it
    /// (add-model-self-test D15).
    @Entry public var checkTrackFrozen = false
}

/// A model check's in-between state (add-model-self-test D8): the plate's 2 pt `sunken` track with a solid graphite
/// segment a quarter of the track wide that comes in at the left end, crosses in 1.2 s at a steady speed, leaves at the
/// right end and starts over. It says "working" without a percentage the check cannot know. No gradient, highlight,
/// glow or pulse; graphite only.
/// Under Reduce Motion the segment is not drawn and the track stays still. The 300 ms and 3 s thresholds belong
/// to the row that shows it (`ModelCheckCopy`).
public struct CheckTrack: View {
    /// One pass of the segment, in seconds.
    public nonisolated static let period: TimeInterval = 1.2
    /// The segment's width as a fraction of the track.
    public nonisolated static let segmentWidth = 0.25

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.checkTrackFrozen) private var frozen

    public init() {}

    /// Whether the segment moves: never under Reduce Motion, and not when frozen for a snapshot (which draws the
    /// first frame).
    public nonisolated static func drawsSegment(reduceMotion: Bool, frozen: Bool) -> Bool {
        !reduceMotion && !frozen
    }

    /// The segment's leading edge as a fraction of the track at `time` seconds. A pass starts at -0.25, just before the
    /// track, and ends at 1, just past it, so the segment never stops or jumps in
    /// sight. An easing would slow it down to a sliver at each end.
    public nonisolated static func segmentOffset(at time: TimeInterval) -> Double {
        let phase = time.truncatingRemainder(dividingBy: period) / period
        let t = phase < 0 ? phase + 1 : phase
        return t * (1 + segmentWidth) - segmentWidth
    }

    public var body: some View {
        Group {
            if reduceMotion {
                ProgressBar(fraction: 0)
            } else if Self.drawsSegment(reduceMotion: reduceMotion, frozen: frozen) {
                TimelineView(.animation) { context in
                    Self.track(offset: Self.segmentOffset(at: context.date.timeIntervalSinceReferenceDate))
                }
            } else {
                Self.track(offset: 0)
            }
        }
        .accessibilityHidden(true)
    }

    /// The track with the part of the segment that is on it.
    static func track(offset: Double) -> some View {
        ProgressBar(fraction: 0)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Rectangle()
                        .fill(HaloTokens.Color.graphite.color)
                        .frame(width: proxy.size.width * segmentWidth)
                        .offset(x: proxy.size.width * offset)
                }
            }
            .clipped()
    }
}

/// Redraws a checking row at the moments its look can change: when it starts, at 300 ms (the track), and then
/// once a second from `since` (the elapsed timer). `content` gets the seconds since `since`.
struct CheckTimeline<Content: View>: View {
    let since: Date
    @ViewBuilder let content: (TimeInterval) -> Content

    var body: some View {
        TimelineView(CheckSchedule(since: since)) { context in
            content(max(0, context.date.timeIntervalSince(since)))
        }
    }
}

/// The start, `since` plus 300 ms, then each whole second after `since`.
struct CheckSchedule: TimelineSchedule {
    let since: Date

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        let delay = since.addingTimeInterval(ModelCheckCopy.trackDelay)
        var pending = delay > startDate ? [startDate, delay] : [startDate]
        var second = max(1, (startDate.timeIntervalSince(since)).rounded(.up))
        let since = since
        return AnyIterator {
            if !pending.isEmpty { return pending.removeFirst() }
            defer { second += 1 }
            return since.addingTimeInterval(second)
        }
    }
}
