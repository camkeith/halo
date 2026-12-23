import AppKit
import SwiftUI
import Testing

@testable import HaloUI

/// Every meeting notice's text fits the shared toast card without an ellipsis (add-notch-meetings D10). Each notice,
/// the call offer included, is a `NoticeCenter.FeatureToast` drawn by `NotificationToast`: a 360 pt card whose
/// message wraps to at most three lines. The call offer names the app, so the longest name the detector can report
/// is measured too: it may wrap to two lines, never truncate.
@MainActor @Suite struct MeetingNoticeFitTests {
    nonisolated static let notices: [MeetingNotice] = [
        .offer(appName: "Zoom"), .offer(appName: "Microsoft Teams"), .offer(appName: "Google Chrome"),
        .stopped(.callEnded, nobodySpoke: false), .stopped(.calendarEnded, nobodySpoke: false),
        .stopped(.silence, nobodySpoke: false), .stopped(.silence, nobodySpoke: true),
        .stopped(.sleep, nobodySpoke: false), .stopped(.diskFull, nobodySpoke: false),
        .stopped(.saveFailed, nobodySpoke: false), .othersSilent, .othersUnavailable,
        .consentReminder(tellsSpeakersApart: false), .consentReminder(tellsSpeakersApart: true),
        .recovered(count: 1), .recovered(count: 12), .diskLow(freeBytes: 1_960_000_000), .diskTooLow,
        .microphoneUnavailable, .presentingHint(chord: "\u{2325}\u{2318}H"), .presentingHint(chord: nil),
    ]

    /// An app name the detector can hand the offer when no known app matches: `CallDetector` falls back to the
    /// process's `localizedName`, which has no length limit. 40 characters.
    nonisolated static let longestFallbackName = "Jon's Very Long Conferencing Application"

    private func width<Content: View>(_ view: Content) -> CGFloat {
        NSHostingView(rootView: view).fittingSize.width
    }

    /// The width the card leaves its message: 360 less the card's padding, the spacing before the dismiss button and
    /// that button itself (`NotificationToast.body`).
    private var messageWidth: CGFloat {
        let dismiss = width(
            Button(action: {}) {
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).frame(width: 16)
            }
            .buttonStyle(HaloButtonStyle(.plain, size: .small)))
        return 360 - 2 * HaloTokens.Spacing.md - HaloTokens.Spacing.sm - dismiss
    }

    private func lines(_ text: String) -> Double {
        let available = messageWidth
        let height = NSHostingView(
            rootView: Text(verbatim: text)
                .haloTextStyle(HaloTokens.Typography.headline)
                .frame(width: available)
                .fixedSize(horizontal: false, vertical: true)
        ).fittingSize.height
        return Double(height / HaloTokens.Typography.headline.lineHeight)
    }

    /// `NotificationToast` cuts the message at three lines, so a notice that needs more would end in an ellipsis.
    @Test(arguments: notices) func noticeTextFitsTheToastCard(_ notice: MeetingNotice) {
        #expect(messageWidth > 0)
        let used = lines(notice.message)
        #expect(used <= 3.01, "\(notice.message) needs \(used) lines at \(messageWidth) pt")
    }

    @Test func theLongestCallAppNameWrapsAtMostToTwoLines() {
        for name in ["Microsoft Teams", "Microsoft Edge", "Google Chrome", Self.longestFallbackName] {
            let used = lines(MeetingNotice.offer(appName: name).message)
            #expect(used <= 2.01, "\(name) needs \(used) lines at \(messageWidth) pt")
        }
        #expect(Self.longestFallbackName.count == 40)
    }
}
