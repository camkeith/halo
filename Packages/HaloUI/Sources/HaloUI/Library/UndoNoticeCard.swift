import SwiftUI

/// The notice after a Move to Trash (add-trash-everywhere D7): a small card at the bottom center of the detail
/// column with the words and Undo. Opaque `surface`, a 1 pt rule edge and the popover shadow, ink words, a secondary
/// button; no gold, no glow. It rises 4 pt and fades in over `quick` and fades out; Reduce Motion fades only. It
/// leaves after `LibraryUndoNotice.duration` unless a newer notice replaced it. VoiceOver hears it once.
///
/// `add-app-notification-toasts` can replace this host with a toast post carrying the same text and action.
struct UndoNoticeHost: View {
    @Binding var notice: LibraryUndoNotice?
    let undo: @MainActor () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let current = notice {
                UndoNoticeCard(
                    text: current.text,
                    detail: current.detail.map { detail in
                        .init(detail.text) {
                            notice = nil
                            detail.show()
                        }
                    }
                ) {
                    notice = nil
                    undo()
                }
                .id(current.serial)
                .transition(
                    reduceMotion
                        ? .opacity : .asymmetric(insertion: .opacity.combined(with: .offset(y: 4)), removal: .opacity)
                )
                .onChange(of: current.detail?.text) { _, text in
                    if let text { AccessibilityNotification.Announcement(text).post() }
                }
                .task(id: current.serial) {
                    AccessibilityNotification.Announcement(LibraryUndoNotice.spoken).post()
                    try? await Task.sleep(for: .seconds(LibraryUndoNotice.duration))
                    if !Task.isCancelled, notice?.serial == current.serial { notice = nil }
                }
            }
        }
        .animation(
            reduceMotion
                ? .linear(duration: HaloTokens.Motion.reduceMotionFade) : .easeOut(duration: HaloTokens.Motion.quick),
            value: notice?.serial
        )
        .padding(.bottom, HaloTokens.Spacing.xl)
        .padding(.horizontal, HaloTokens.Layout.contentInset)
    }
}

struct UndoNoticeCard: View {
    let text: String
    var detail: LibraryUndoNotice.Detail? = nil
    let undo: @MainActor () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HaloTokens.Radius.lg, style: .continuous)
        HStack(spacing: HaloTokens.Spacing.md) {
            VStack(alignment: .leading, spacing: 0) {
                Text(text)
                    .haloTextStyle(HaloTokens.Typography.body)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .lineLimit(1)
                if let detail {
                    Text(detail.text)
                        .haloTextStyle(HaloTokens.Typography.callout)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let detail {
                Button("Show", action: detail.show)
                    .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                    .accessibilityHint("Shows them in Memory")
            }
            Button("Undo", action: undo)
                .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                .accessibilityHint("Puts it back where it was")
        }
        .padding(.vertical, HaloTokens.Spacing.sm)
        .padding(.leading, HaloTokens.Spacing.lg)
        .padding(.trailing, HaloTokens.Spacing.sm)
        .background(HaloTokens.Color.surface.color, in: shape)
        .overlay { shape.strokeBorder(HaloTokens.Color.rule.color, lineWidth: 1) }
        .shadow(color: .black.opacity(0.14), radius: 12, x: 0, y: 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(text)
    }
}
