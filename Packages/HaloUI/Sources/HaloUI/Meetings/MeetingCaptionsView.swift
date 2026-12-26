import HaloCore
import SwiftUI

/// What the live captions card says (add-notch-meetings D13): the last words of each side with the speaker's name, or
/// one sentence while there are none to show.
public struct MeetingCaptionsState: Sendable, Equatable {
    public struct Row: Sendable, Equatable, Identifiable {
        public var speaker: MeetingSpeaker
        public var name: String
        public var text: String
        public var id: MeetingSpeaker { speaker }

        public init(speaker: MeetingSpeaker, name: String, text: String) {
            self.speaker = speaker
            self.name = name
            self.text = text
        }
    }

    public var rows: [Row]
    /// Shown instead of the rows.
    public var message: String?

    public init(rows: [Row] = [], message: String? = nil) {
        self.rows = rows
        self.message = message
    }

    /// Before the first words, and again after the card was hidden: it kept none.
    public static let waiting = "The next words show here."
    /// The call plays through the speakers and its own audio is not recorded, or its captions are not coming: the
    /// microphone hears both sides, and nothing can tell them apart.
    public static let needsCallAudio =
        "On speakers, your words show only while Halo records and captions the call's audio too."
    public static let accessibilityLabel = "Live captions"

    /// `othersLabel` is the meeting's name for the call audio, as on its page; `language` is the language's display
    /// name.
    public static func make(
        _ tail: MeetingCaptionTail, paused: Bool, inPerson: Bool, needsCallAudio: Bool, othersLabel: String?,
        language: String, support: MeetingLanguageSupport
    ) -> MeetingCaptionsState {
        typealias Page = MeetingViewState
        if paused { return .init(message: DialCatalog.meetingMetaRow(paused: true)) }
        switch support {
        case .live: break
        case .afterMeeting: return .init(message: Page.liveCaptionsUnavailable(language))
        case .none: return .init(message: Page.noEngine(language))
        }
        if needsCallAudio { return .init(message: Self.needsCallAudio) }
        let others = othersLabel.flatMap { $0.isEmpty ? nil : $0 } ?? Page.othersLabelDefault
        let rows = tail.rows.compactMap { row -> Row? in
            switch row.speaker {
            case .me: Row(speaker: .me, name: inPerson ? Page.inTheRoomLabel : Page.meLabel, text: row.text)
            // A meeting in one room has no call audio.
            case .others: inPerson ? nil : Row(speaker: .others, name: others, text: row.text)
            }
        }
        return rows.isEmpty ? .init(message: waiting) : .init(rows: rows)
    }
}

/// The live captions card (add-notch-meetings D13): one view for the notch and the floating bar. It takes no clicks;
/// the App hosts it in a panel that ignores the mouse. The rows are at most two, each at most the last two lines of
/// that side's words.
public struct MeetingCaptionsView: View {
    private let state: MeetingCaptionsState
    /// The panel draws the bar's material behind the card (`FloatingBarView`).
    private let hostMaterial: Bool

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init(state: MeetingCaptionsState, hostMaterial: Bool = false) {
        self.state = state
        self.hostMaterial = hostMaterial
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            if let message = state.message {
                Text(verbatim: message)
                    .haloTextStyle(HaloTokens.Typography.label)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(state.rows) { row($0) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, HaloTokens.Spacing.md)
        .padding(.vertical, HaloTokens.Spacing.sm)
        .frame(width: MeetingCaptionsFrame.width)
        .modifier(BarPlate(tint: HaloTokens.Color.barTint, opaque: reduceTransparency, hostMaterial: hostMaterial))
        .shadow(color: .black.opacity(0.12), radius: 1, y: 1)
        .shadow(color: .black.opacity(0.18), radius: 10, y: 6)
        .padding(FloatingBarFrame.shadowMargin)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(MeetingCaptionsState.accessibilityLabel)
    }

    private func row(_ row: MeetingCaptionsState.Row) -> some View {
        let ink = row.speaker == .me ? HaloTokens.Color.ink : HaloTokens.Color.ink2
        return VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: row.name)
                .haloTextStyle(HaloTokens.Typography.label)
                .lineLimit(1)
            // What a person said, in the transcript's own style (DESIGN.md, the human and machine seam).
            LastLines(height: 2 * HaloTokens.Typography.readingHuman.lineHeight) {
                Text(verbatim: row.text)
                    .haloTextStyle(HaloTokens.Typography.readingHuman)
            }
            .clipped()
        }
        .foregroundStyle(ink.color)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(row.name): \(row.text)"))
    }
}

/// Shows the end of a text that is taller than `height`: a line limit would keep its beginning, and the newest words
/// are the ones people read.
private struct LastLines: Layout {
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let text = subviews.first else { return .zero }
        let size = text.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: size.width, height: min(size.height, height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let text = subviews.first else { return }
        let size = text.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        text.place(
            at: CGPoint(x: bounds.minX, y: bounds.maxY - size.height), proposal: ProposedViewSize(size))
    }
}

/// Where the live captions card hangs (add-notch-meetings D13). Global AppKit coordinates. Pure.
public enum MeetingCaptionsFrame {
    public enum Anchor: Sendable, Equatable {
        /// Under the camera housing.
        case notch(NotchMetrics)
        /// Beside the floating bar, whose own frame this is (without its shadow's margin).
        case bar(CGRect)
    }

    public static let width: CGFloat = 420
    /// Between the card and the housing, the bar or the toast.
    public static let gap: CGFloat = 8
    /// The largest toast `NotificationToast` draws: three lines, three lines of detail and its buttons.
    static let toastSize = CGSize(width: 360, height: 160)

    /// The card's frame for `size`: under the housing; or below the bar when it fits inside `visible`, else above it.
    /// The card can move to the side to stay inside `visible` and clear of the bar and toast.
    public static func frame(
        anchor: Anchor, visible: CGRect, size: CGSize, rightToLeft: Bool = false, avoidsToasts: Bool = true
    ) -> CGRect {
        func card(x: CGFloat, y: CGFloat) -> CGRect {
            CGRect(
                x: min(max(x, visible.minX), max(visible.minX, visible.maxX - size.width)),
                y: min(max(y, visible.minY), max(visible.minY, visible.maxY - size.height)),
                width: size.width, height: size.height)
        }

        let toast = toastArea(visible: visible, rightToLeft: rightToLeft)
        let besideToast = rightToLeft ? toast.maxX + gap : toast.minX - gap - size.width
        switch anchor {
        case .notch(let metrics):
            let x = metrics.cx - size.width / 2
            let y = metrics.top - metrics.t - gap - size.height
            let preferred = card(x: x, y: y)
            guard avoidsToasts, preferred.intersects(toast) else { return preferred }
            let beside = card(x: besideToast, y: y)
            if !beside.intersects(toast) { return beside }
            return card(x: x, y: max(y, toast.maxY + gap))

        case .bar(let bar):
            let x = bar.midX - size.width / 2
            let below = bar.minY - gap - size.height
            let above = bar.maxY + gap
            let preferredY = below >= visible.minY ? below : above
            let vertical = [below, above].filter { $0 >= visible.minY && $0 + size.height <= visible.maxY }
                .map { card(x: x, y: $0) }
            let isClear: (CGRect) -> Bool = { candidate in
                !candidate.intersects(bar) && (!avoidsToasts || !candidate.intersects(toast))
            }
            if let centered = vertical.first(where: isClear) { return centered }

            // A dragged bar can block the toast's vertical escape route. Try the sides of both obstacles.
            let leftOfBar = bar.minX - gap - size.width
            let rightOfBar = bar.maxX + gap
            let sideX = rightToLeft ? [rightOfBar, leftOfBar] : [leftOfBar, rightOfBar]
            let columns = avoidsToasts ? [besideToast, x] + sideX : sideX
            let rows = [preferredY, bar.midY - size.height / 2, below, above, toast.maxY + gap]
            let alternatives = columns.flatMap { column in rows.map { card(x: column, y: $0) } }
            return alternatives.first(where: isClear)
                ?? (vertical + alternatives).first(where: { !$0.intersects(bar) })
                ?? card(x: x, y: preferredY)
        }
    }

    /// The corner of the display a background toast can take, as `BackgroundNotificationToast` places it.
    public static func toastArea(visible: CGRect, rightToLeft: Bool = false) -> CGRect {
        let inset = HaloTokens.Layout.contentInset
        let width = min(toastSize.width, max(0, visible.width - 2 * inset))
        return CGRect(
            x: rightToLeft ? visible.minX + inset : visible.maxX - inset - width, y: visible.minY + inset, width: width,
            height: toastSize.height)
    }
}
