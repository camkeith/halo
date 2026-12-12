import SwiftUI

/// The main window's one-time notice (add-calendar-views D2, D36): a capsule at the bottom edge with the sentence,
/// at most one action and a close button. It slides up 8 pt and fades over `quick` (Reduce Motion: a 120 ms fade),
/// and leaves by itself after `hold`.
struct LibraryNoticeView: View {
    static let hold: Duration = .seconds(8)

    let notice: LibraryNotice?
    let reduceMotion: Bool
    /// The action chosen, or nil for close and the timeout.
    let finish: (LibraryNotice.Action?) -> Void

    var body: some View {
        ZStack {
            if let notice {
                NoticeCapsule(notice: notice, finish: finish)
                    .padding(.bottom, HaloTokens.Layout.contentInset)
                    .padding(.horizontal, HaloTokens.Layout.contentInset)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
                    .task(id: notice.id) {
                        try? await Task.sleep(for: Self.hold)
                        if !Task.isCancelled { finish(nil) }
                    }
            }
        }
        .animation(
            reduceMotion
                ? .linear(duration: HaloTokens.Motion.reduceMotionFade) : .easeOut(duration: HaloTokens.Motion.quick),
            value: notice?.id)
    }
}

private struct NoticeCapsule: View {
    let notice: LibraryNotice
    let finish: (LibraryNotice.Action?) -> Void

    var body: some View {
        HStack(spacing: HaloTokens.Spacing.md) {
            Text(notice.text)
                .haloTextStyle(HaloTokens.Typography.callout)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .fixedSize(horizontal: false, vertical: true)
            if let action = notice.action {
                Button(action.title) { finish(action) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            Button {
                finish(nil)
            } label: {
                Image(systemName: "xmark")
                    .foregroundStyle(HaloTokens.Color.ink2.color)
            }
            .buttonStyle(.borderless)
            .help("Close")
            .accessibilityLabel("Close")
        }
        .padding(.horizontal, HaloTokens.Spacing.lg)
        .padding(.vertical, HaloTokens.Spacing.sm)
        .background(HaloTokens.Color.surface.color, in: Capsule())
        .overlay(Capsule().strokeBorder(HaloTokens.Color.border.color, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isStaticText)
    }
}
