import AppKit
import SwiftUI
import Testing

@testable import HaloUI

/// Ask's source, web and preview cards on a `surface` panel (Quick Ask): raised to `sunken` with a `rule` hairline, a
/// `surface` well inside, and hover or focus stepping the card's own fill back toward `surface` instead of an `ink`
/// wash over its label. Checked in both appearances.
@MainActor @Suite struct AskPanelCardTests {
    /// Renders `view` at 20 pt padding on `surface` and returns the color at x points in from the card's leading
    /// edge, at mid height.
    private func sample<V: View>(_ view: V, panel: Bool, _ name: NSAppearance.Name, at xs: [CGFloat]) throws
        -> [NSColor]
    {
        let root = view.environment(\.askCardOnPanel, panel).padding(20).background(HaloTokens.Color.surface.color)
        let host = NSHostingView(rootView: root)
        host.appearance = NSAppearance(named: name)
        host.setFrameSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
        return try xs.map { x in
            try #require(bitmap.colorAt(x: Int((20 + x) * scale), y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        }
    }

    private func near(_ color: NSColor, _ token: ColorToken, _ name: NSAppearance.Name) -> Bool {
        let hex = Int(name == .darkAqua ? token.dark : token.light)
        let expected = [(hex >> 16) & 0xff, (hex >> 8) & 0xff, hex & 0xff]
        let actual = [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
        return zip(actual, expected).allSatisfy { abs($0 - $1) <= 2 }
    }

    private let sunken = HaloTokens.Color.sunken
    private let surface = HaloTokens.Color.surface
    private let rule = HaloTokens.Color.rule

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func aCiteCardIsRaisedWithAHairlineAndASurfaceWell(_ name: NSAppearance.Name) throws {
        let card = AskCiteCard(
            versionID: "v1", source: AskSourceInput(id: 1, sourceID: "s1", title: "Plan", symbol: "doc", time: "9:41"),
            appearance: AskAppearance(), activate: { _, _ in }
        ).frame(width: 216)
        // The edge, the well (left of its symbol), and the card's own fill right of its text.
        let panel = try sample(card, panel: true, name, at: [0.25, 12, 210])
        #expect(near(panel[0], rule, name) && near(panel[1], surface, name) && near(panel[2], sunken, name))
        let main = try sample(card, panel: false, name, at: [0.25, 12, 210])
        #expect(near(main[0], surface, name) && near(main[1], sunken, name) && near(main[2], surface, name))
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func aWebSourceCardIsRaisedWithAHairline(_ name: NSAppearance.Name) throws {
        let card = AskWebSourceCard(
            source: AskWebSourceInput(title: "Tides", provider: "Search", host: "example.org"), index: 0,
            appearance: AskAppearance(), open: {}
        ).frame(width: 240)
        let panel = try sample(card, panel: true, name, at: [0.25, 3])
        #expect(near(panel[0], rule, name) && near(panel[1], sunken, name))
        let main = try sample(card, panel: false, name, at: [0.25, 3])
        #expect(near(main[0], surface, name) && near(main[1], surface, name))
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func aPreviewCardIsRaisedWithAHairlineAndASurfaceThumbnailWell(_ name: NSAppearance.Name) throws {
        let card = AskPreviewCard(
            card: AskCardInput(id: "f", kind: .file, name: "Plan.pdf", typeName: "PDF", symbol: "doc"),
            removable: false, actions: AskCardActions())
        let panel = try sample(card, panel: true, name, at: [0.25, 4, 12])
        #expect(near(panel[0], rule, name) && near(panel[1], sunken, name) && near(panel[2], surface, name))
        let main = try sample(card, panel: false, name, at: [0.25, 4, 12])
        #expect(near(main[0], surface, name) && near(main[1], surface, name) && near(main[2], sunken, name))
    }

    /// Hover and focus step the card's fill: toward `sunken` on ground, back to `surface` on a panel.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func theStepGoesTowardTheOtherFill(_ name: NSAppearance.Name) throws {
        func card(_ step: Double) -> some View {
            Color.clear.frame(width: 120, height: 40).askCardBackground(AskAppearance(), step: step)
        }
        #expect(near(try sample(card(1), panel: true, name, at: [60])[0], surface, name))
        #expect(near(try sample(card(0), panel: true, name, at: [60])[0], sunken, name))
        #expect(near(try sample(card(1), panel: false, name, at: [60])[0], sunken, name))
        #expect(near(try sample(card(0), panel: false, name, at: [60])[0], surface, name))
    }

    /// Over a panel card the control draws no wash (it would lie over the label and take ink-3 below 4.5:1 on
    /// `sunken`); it reports the card's step, once per change.
    @Test func overAPanelCardTheControlStepsTheCardInsteadOfWashing() throws {
        let button = AskWashButton(title: "", target: nil, action: nil)
        var steps: [Double] = []
        button.cardStepChanged = { steps.append($0) }
        button.washesTowardPanel = true
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(
                NSEvent.enterExitEvent(
                    with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                    eventNumber: 0, trackingNumber: 0, userData: nil))
        }
        button.mouseEntered(with: try event(.mouseEntered))
        #expect(button.washOpacity == 0)
        button.mouseEntered(with: try event(.mouseEntered))
        button.mouseExited(with: try event(.mouseExited))
        #expect(steps == [AskWash.hover, 0])
        // Off a panel the same control keeps the `ink` wash and reports nothing.
        button.washesTowardPanel = false
        button.mouseEntered(with: try event(.mouseEntered))
        #expect(button.washOpacity == AskWash.overlayHover)
        #expect(steps == [AskWash.hover, 0])
        #expect(AskWash.cardStep(hovering: false, focused: true, pressed: false) == 1)
        #expect(AskWash.cardStep(hovering: true, focused: false, pressed: true) == 1)
        #expect(AskWash.cardStep(hovering: false, focused: false, pressed: false) == 0)
    }
}
