import AppKit
import SwiftUI

/// Quick Ask's header over a chat: the chat's title between bare glyph buttons (CLEAN CHAT, add-ask D41). The buttons
/// are AppKit views, so they take part in the panel's key loop.
public struct QuickAskHeader: View {
    private let title: String
    private let canNewChat: Bool
    private let close: () -> Void
    private let openInHalo: () -> Void
    private let newChat: () -> Void

    public init(
        title: String, canNewChat: Bool, close: @escaping () -> Void, openInHalo: @escaping () -> Void,
        newChat: @escaping () -> Void
    ) {
        self.title = title
        self.canNewChat = canNewChat
        self.close = close
        self.openInHalo = openInHalo
        self.newChat = newChat
    }

    public var body: some View {
        HStack(spacing: HaloTokens.Spacing.xs) {
            AskGlyphButton(label: "Close", symbol: "xmark", tooltip: "Close (⌘W)", action: close)
            Text(title)
                .haloTextStyle(HaloTokens.Typography.headline)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .lineLimit(2)
                .help(title)
                .frame(maxWidth: .infinity, alignment: .leading)
            AskGlyphButton(
                label: "Open in Halo", symbol: "arrow.up.forward.app", tooltip: "Open in Halo (⌘J)", action: openInHalo)
            AskGlyphButton(
                label: "New Chat", symbol: "square.and.pencil", tooltip: "New Chat (⌥⌘N)", action: newChat
            )
            .disabled(!canNewChat)
        }
        .padding(.horizontal, HaloTokens.Spacing.md)
        .padding(.vertical, HaloTokens.Spacing.sm)
    }
}

/// A 32 pt glyph button with the soft fill of every Ask control.
struct AskGlyphButton: NSViewRepresentable {
    let label: String
    let symbol: String
    let tooltip: String
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AskWashButton {
        let button = AskWashButton(title: label, target: context.coordinator, action: #selector(Coordinator.press))
        button.isBordered = false
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
        button.imagePosition = .imageOnly
        button.contentTintColor = HaloTokens.Color.ink2.nsColor
        button.washRadius = nil
        button.toolTip = tooltip
        button.setAccessibilityLabel(label)
        return button
    }

    func updateNSView(_ button: AskWashButton, context: Context) {
        button.isEnabled = isEnabled
        context.coordinator.action = action
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: AskWashButton, context: Context) -> CGSize? {
        CGSize(width: AskComposerMetrics.control, height: AskComposerMetrics.control)
    }

    final class Coordinator: NSObject {
        var action: (() -> Void)?
        @objc func press() { action?() }
    }
}
