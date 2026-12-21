import AppKit
import SwiftUI

/// The rows of the completion popover (design D11): xl 12 radius on `surface`, the system
/// shadow, no glass. The selected row uses the neutral selection fill, never accent or gold.
struct CompletionListView: View {
    let model: CompletionModel
    let choose: @MainActor (Int) -> Void

    static let width: CGFloat = 300
    static let maxVisibleRows = 8

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(model.rows) { row in
                        rowView(row)
                            .id(row.id)
                            .onTapGesture { choose(row.id) }
                    }
                }
                .padding(HaloTokens.Spacing.xs)
            }
            .onChange(of: model.selectedIndex) { _, index in proxy.scrollTo(index) }
        }
        .frame(width: Self.width, height: Self.height(rows: model.rows))
        .background(HaloTokens.Color.surface.color)
        .clipShape(RoundedRectangle(cornerRadius: HaloTokens.Radius.xl, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: HaloTokens.Radius.xl, style: .continuous)
                .strokeBorder(HaloTokens.Color.rule.color, lineWidth: 1))
    }

    static func height(rows: [CompletionItem]) -> CGFloat {
        let visible = rows.prefix(maxVisibleRows)
        let heights = visible.map { $0.detail == nil ? HaloTokens.Layout.compactRow : 40 }
        return heights.reduce(0, +) + 2 * HaloTokens.Spacing.xs
    }

    private func rowView(_ row: CompletionItem) -> some View {
        let selected = row.id == model.selectedIndex
        // A "/" row carries its component's symbol and chord (add-notes-live-editing D2).
        let command: SlashCommand? = if case .command(let command) = row.kind { command } else { nil }
        return HStack(spacing: HaloTokens.Spacing.sm) {
            if let command {
                Image(systemName: command.symbol)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .frame(width: 16)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(row.title)
                    .font(HaloFonts.font(HaloTokens.Typography.body))
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .lineLimit(1)
                if let detail = row.detail {
                    Text(detail)
                        .font(HaloFonts.font(HaloTokens.Typography.callout))
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                        .lineLimit(1)
                }
            }
            if let chord = command?.chord {
                Spacer(minLength: 0)
                Text(chord.display)
                    .font(HaloFonts.font(HaloTokens.Typography.callout))
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, HaloTokens.Spacing.sm)
        .frame(
            maxWidth: .infinity, minHeight: row.detail == nil ? HaloTokens.Layout.compactRow : 40, alignment: .leading
        )
        .background(
            RoundedRectangle(cornerRadius: HaloTokens.Radius.md, style: .continuous)
                .fill(selected ? HaloTokens.Color.sidebarSelection.color : Color.clear)
        )
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// A borderless child panel under the caret that never takes key: typing stays in the note.
@MainActor final class CompletionPanel {
    static let accessibilityLabel = "Suggestions"

    private(set) var panel: NSPanel?
    private var host: NSHostingView<CompletionListView>?
    private var container: CompletionListContainer?
    private weak var parent: NSWindow?

    var isVisible: Bool { panel?.isVisible ?? false }
    /// The list's accessibility element, which carries the selected row's title as its value.
    var accessibilityElement: NSView? { container }

    func show(
        _ model: CompletionModel, below rect: NSRect, in window: NSWindow, choose: @escaping @MainActor (Int) -> Void
    ) {
        let view = CompletionListView(model: model, choose: choose)
        let size = NSSize(width: CompletionListView.width, height: CompletionListView.height(rows: model.rows))
        let panel = self.panel ?? makePanel()
        if let host {
            host.rootView = view
        } else {
            let host = NSHostingView(rootView: view)
            let container = CompletionListContainer()
            host.frame = container.bounds
            host.autoresizingMask = [.width, .height]
            container.addSubview(host)
            panel.contentView = container
            self.host = host
            self.container = container
        }
        let origin = NSPoint(x: rect.minX, y: rect.minY - size.height - HaloTokens.Spacing.xs)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        if parent !== window {
            parent?.removeChildWindow(panel)
            window.addChildWindow(panel, ordered: .above)
            parent = window
        }
        panel.orderFront(nil)
        announce(model.selectedRow)
    }

    /// VoiceOver hears the selected row: the list's value is its title (design D11, task 11.5).
    func announce(_ row: CompletionItem?) {
        guard let container else { return }
        container.selectedTitle = row?.title
        NSAccessibility.post(element: container, notification: .selectedChildrenChanged)
    }

    func hide() {
        guard let panel else { return }
        parent?.removeChildWindow(panel)
        parent = nil
        panel.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hasShadow = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.isRestorable = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = true
        self.panel = panel
        return panel
    }
}

/// The popover's accessibility element: a list labelled "Suggestions" whose value is the
/// selected row's title, holding the hosted rows.
final class CompletionListContainer: NSView {
    var selectedTitle: String?

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .list }
    override func accessibilityLabel() -> String? { CompletionPanel.accessibilityLabel }
    override func accessibilityValue() -> Any? { selectedTitle }
}
