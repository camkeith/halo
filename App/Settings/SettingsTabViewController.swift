import AppKit
import HaloUI
import Observation
import SwiftUI

/// The Settings tabs: the toolbar tab style, with Halo's own glyph and label in each toolbar item. AppKit tints the
/// selected preference tab's glyph and label with the app accent, and dark graphite (#6a706d) reads dimmer than the
/// unselected tabs (add-dictation 13.2, defect 5); DESIGN.md also says nothing is drawn in accent-tinted text. The
/// system still draws its neutral selection pill; the selected tab is ink and the others ink-3, in both appearances.
final class SettingsTabViewController: NSTabViewController {
    static let selectionDidChange = Notification.Name("HaloSettingsTabSelectionDidChange")

    /// The selected tab's label, which the tab views read.
    @Observable final class Selection {
        var label: String?
    }

    let selection = Selection()
    /// Each tab's SF Symbol, by label.
    var symbols: [String: String] = [:]

    override var selectedTabViewItemIndex: Int {
        didSet { syncSelection() }
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        syncSelection()
    }

    override func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        let item = super.toolbar(toolbar, itemForItemIdentifier: itemIdentifier, willBeInsertedIntoToolbar: flag)
        guard let item, let index = tabViewItems.firstIndex(where: { identifier(of: $0) == itemIdentifier }) else {
            return item
        }
        let label = tabViewItems[index].label
        // The label is inside the item's view, so the toolbar shows none of its own.
        toolbar.displayMode = .iconOnly
        item.view = NSHostingView(
            rootView: SettingsTab(
                label: label, symbol: symbols[label] ?? "questionmark", selection: selection,
                select: { [weak self] in self?.selectedTabViewItemIndex = index }))
        syncSelection()
        return item
    }

    private func identifier(of item: NSTabViewItem) -> NSToolbarItem.Identifier? {
        (item.identifier as? String).map { NSToolbarItem.Identifier($0) }
    }

    private func syncSelection() {
        let index = selectedTabViewItemIndex
        let label = tabViewItems.indices.contains(index) ? tabViewItems[index].label : nil
        // The window is named for the selected pane, the way macOS settings windows are.
        if isViewLoaded, let window = view.window, let label { window.title = label }
        guard selection.label != label else { return }
        selection.label = label
        NotificationCenter.default.post(name: Self.selectionDidChange, object: self)
    }
}

/// One Settings tab in the toolbar: the glyph over the label, ink when selected, ink-3 otherwise. An unselected tab
/// under the pointer takes the sunken fill (owner rule HOVER STATES), fading in and out; instant with Reduce Motion.
struct SettingsTab: View {
    let label: String
    let symbol: String
    let selection: SettingsTabViewController.Selection
    let select: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    /// The hover fill shows only on a tab that is not selected; the system draws the selected tab's pill.
    static func showsHoverFill(hovering: Bool, selected: Bool) -> Bool {
        hovering && !selected
    }

    var body: some View {
        let selected = selection.label == label
        let shape = RoundedRectangle(cornerRadius: HaloTokens.Radius.md, style: .continuous)
        Button(action: select) {
            VStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 16))
                    .imageScale(.large)
                    .frame(height: 22)
                    .accessibilityHidden(true)
                Text(label)
                    .haloTextStyle(HaloTokens.Typography.caption)
            }
            .foregroundStyle((selected ? HaloTokens.Color.ink : HaloTokens.Color.ink3).color)
            .padding(.horizontal, 6)
            .background {
                shape
                    .fill(HaloTokens.Color.sunken.color)
                    .opacity(Self.showsHoverFill(hovering: hovering, selected: selected) ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            // In about 120 ms, out a little slower (owner rule HOVER STATES).
            let duration = inside ? HaloTokens.Motion.wind : HaloTokens.Motion.quick
            withAnimation(reduceMotion ? nil : .easeOut(duration: duration)) { hovering = inside }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
