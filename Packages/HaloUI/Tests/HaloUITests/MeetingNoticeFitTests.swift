import AppKit
import SwiftUI
import Testing

@testable import HaloUI

/// Every meeting notice's text fits its two lines beside its buttons on the bar, so nothing ends in an ellipsis
/// (add-meeting-capture D15). The row is measured from its parts with the bar's own paddings and spacings. The
/// reminder that names the comparison of voices (add-meeting-speakers) is longer than the bar's two lines; meeting
/// notices are toasts (#116), so the bar draws a notice only for a notice center without a presenter.
@MainActor @Suite struct MeetingNoticeFitTests {
    nonisolated static let notices: [MeetingNotice] = [
        .offer(appName: "Zoom"), .offer(appName: "Microsoft Teams"), .offer(appName: "Google Chrome"),
        .stopped(.callEnded, nobodySpoke: false), .stopped(.calendarEnded, nobodySpoke: false),
        .stopped(.silence, nobodySpoke: false), .stopped(.silence, nobodySpoke: true),
        .stopped(.sleep, nobodySpoke: false), .stopped(.diskFull, nobodySpoke: false),
        .stopped(.saveFailed, nobodySpoke: false), .othersSilent, .othersUnavailable,
        .consentReminder(tellsSpeakersApart: false),
        .recovered(count: 1), .recovered(count: 12), .diskLow(freeBytes: 1_960_000_000), .diskTooLow,
        .presentingHint(chord: "\u{2325}\u{2318}H"), .presentingHint(chord: nil),
    ]

    private func width<Content: View>(_ view: Content) -> CGFloat {
        NSHostingView(rootView: view).fittingSize.width
    }

    /// The width the row leaves the text: the bar less its paddings, the leading mark, the buttons and the
    /// stack's spacings (mark, text, spacer and each button are siblings).
    private func textWidth(_ notice: MeetingNotice) -> CGFloat {
        let spacing = HaloTokens.Spacing.sm
        let leading =
            notice.showsRecordingDot
            ? width(
                HStack(spacing: HaloTokens.Spacing.xs) {
                    RecordingDot(token: HaloTokens.Color.goldInk)
                    Text("Recording").haloTextStyle(HaloTokens.Typography.label).fixedSize()
                })
            : width(StatusGlyph(notice.status))
        let buttons = notice.actions.reduce(CGFloat(0)) { total, action in
            total + width(Button(action.rawValue) {}.buttonStyle(HaloButtonStyle(.secondary, size: .small)))
        }
        let bar = FloatingBarFrame.size(for: .meetingNotice(notice)).width
        return bar - 2 * HaloTokens.Spacing.xs - 2 * HaloTokens.Spacing.md - leading - buttons
            - CGFloat(2 + notice.actions.count) * spacing
    }

    @Test(arguments: notices) func noticeTextFitsTwoLines(_ notice: MeetingNotice) {
        let available = textWidth(notice)
        #expect(available > 0)
        let height = NSHostingView(
            rootView: Text(notice.message)
                .haloTextStyle(HaloTokens.Typography.label)
                .frame(width: available)
                .fixedSize(horizontal: false, vertical: true)
        ).fittingSize.height
        #expect(
            height <= 2 * HaloTokens.Typography.label.lineHeight + 0.5,
            "\(notice.message) needs \(height) pt at \(available) pt")
    }

    @Test(arguments: notices) func noticeFitsTheBarHeight(_ notice: MeetingNotice) {
        #expect(FloatingBarFrame.size(for: .meetingNotice(notice)).height >= 56)
    }
}
