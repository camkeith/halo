import AppKit
import SwiftUI

/// A borderless composer control (composer spec 4.2): no fill at rest with an `ink-2` glyph; `sunken` fades in on
/// hover (110 ms in, 160 ms out) and the glyph steps to `ink`; `control-pressed` at once on press. With Increase
/// Contrast a 1 pt `border-hc` capsule shows at rest. A narrowed Look in rests on `sunken`. The live capsule keeps
/// its opaque `sunken` well and only gains a `border` hairline on hover.
struct AskControlStyle: ButtonStyle {
    var appearance: AskAppearance
    var narrowed = false
    var live = false

    func makeBody(configuration: Configuration) -> some View {
        AskControlBody(configuration: configuration, style: self)
    }
}

private struct AskControlBody: View {
    let configuration: ButtonStyle.Configuration
    let style: AskControlStyle
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = Capsule()
        configuration.label
            .foregroundStyle(foreground.color)
            .background(shape.fill(fill.color.opacity(fillOpacity)))
            .overlay {
                if let edge {
                    shape.strokeBorder(edge.color, lineWidth: 1)
                }
            }
            .contentShape(shape)
            .onHover { inside in
                withAnimation(
                    style.appearance.animation(inside ? HaloTokens.Motion.hoverIn : HaloTokens.Motion.hoverOut)
                ) {
                    hovering = inside && isEnabled
                }
            }
    }

    private var foreground: ColorToken {
        if !isEnabled { return HaloTokens.Color.ink3 }
        if style.live { return HaloTokens.Color.ink2 }
        return hovering || configuration.isPressed || style.narrowed ? HaloTokens.Color.ink : HaloTokens.Color.ink2
    }

    private var fill: ColorToken {
        if style.live { return HaloTokens.Color.sunken }
        if style.narrowed {
            if configuration.isPressed { return HaloTokens.Color.sidebarSelection }
            return hovering ? HaloTokens.Color.controlPressed : HaloTokens.Color.sunken
        }
        return configuration.isPressed ? HaloTokens.Color.controlPressed : HaloTokens.Color.sunken
    }

    private var fillOpacity: Double {
        if style.live || style.narrowed || configuration.isPressed { return 1 }
        return hovering ? 1 : 0
    }

    private var edge: ColorToken? {
        if style.live {
            return hovering
                ? HaloTokens.Color.border : (style.appearance.increaseContrast ? AskAppearance.borderHC : nil)
        }
        return style.appearance.increaseContrast ? AskAppearance.borderHC : nil
    }
}

/// Send and Stop (composer spec 4.2): a `graphite` circle with an `on-graphite` glyph; hover and press step darker;
/// disabled is `sunken` with an `ink-3` arrow, like a disabled primary button (and a `border-hc` ring with Increase Contrast).
struct AskSendStyle: ButtonStyle {
    var appearance: AskAppearance
    var enabled: Bool

    func makeBody(configuration: Configuration) -> some View {
        AskSendBody(configuration: configuration, style: self)
    }
}

private struct AskSendBody: View {
    let configuration: ButtonStyle.Configuration
    let style: AskSendStyle
    @State private var hovering = false

    var body: some View {
        configuration.label
            .foregroundStyle((style.enabled ? HaloTokens.Color.onGraphite : HaloTokens.Color.ink3).color)
            .background(Circle().fill(fill.color))
            .overlay {
                if !style.enabled && style.appearance.increaseContrast {
                    Circle().strokeBorder(AskAppearance.borderHC.color, lineWidth: 1)
                }
            }
            .contentShape(Circle())
            .onHover { hovering = $0 && style.enabled }
    }

    private var fill: ColorToken {
        guard style.enabled else { return HaloTokens.Color.sunken }
        if configuration.isPressed { return HaloTokens.Color.graphitePressed }
        return hovering ? HaloTokens.Color.graphiteHover : HaloTokens.Color.graphite
    }
}

/// Holds the AppKit view under a chip, so a native menu opens below it.
@MainActor final class AskMenuAnchor {
    weak var view: NSView?
}

struct AskMenuAnchorView: NSViewRepresentable {
    let anchor: AskMenuAnchor

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.setAccessibilityElement(false)
        anchor.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        anchor.view = view
    }
}

/// The model chip's menu (add-ask D9): the installed, checked models with the current one checked, then Get Model….
@MainActor final class AskModelMenu: NSObject {
    let menu = NSMenu()
    private let choose: @MainActor (String) -> Void
    private let getModel: @MainActor () -> Void

    init(
        model: AskComposerState.Model, choose: @escaping @MainActor (String) -> Void,
        getModel: @escaping @MainActor () -> Void
    ) {
        self.choose = choose
        self.getModel = getModel
        super.init()
        menu.autoenablesItems = false
        for item in model.items {
            let row = NSMenuItem(title: item.title, action: #selector(chooseItem(_:)), keyEquivalent: "")
            row.target = self
            row.representedObject = item.id
            row.state = item.checked ? .on : .off
            menu.addItem(row)
        }
        if !model.items.isEmpty { menu.addItem(.separator()) }
        let get = NSMenuItem(title: model.getModelTitle, action: #selector(getItem(_:)), keyEquivalent: "")
        get.target = self
        menu.addItem(get)
    }

    func popUp(below view: NSView) {
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped ? view.bounds.maxY + 4 : -4), in: view)
    }

    @objc private func chooseItem(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        choose(id)
    }

    @objc private func getItem(_ sender: NSMenuItem) {
        getModel()
    }
}
