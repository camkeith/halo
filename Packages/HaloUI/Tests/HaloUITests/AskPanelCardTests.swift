import AppKit
import SwiftUI
import Testing

@testable import HaloUI

/// Ask's source, web and preview cards on a `surface` panel (Quick Ask): raised to `sunken` with no edge at rest, a
/// `surface` well inside, and hover or focus stepping the card's own fill back toward `surface` instead of an `ink`
/// wash over its label. Increase Contrast draws the only edge, 2 pt with keyboard focus. Checked in both appearances.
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

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func aCiteCardIsRaisedWithASurfaceWell(_ name: NSAppearance.Name) throws {
        let card = AskCiteCard(
            versionID: "v1", source: AskSourceInput(id: 1, sourceID: "s1", title: "Plan", symbol: "doc", time: "9:41"),
            appearance: AskAppearance(), activate: { _, _ in }
        ).frame(width: 216)
        // The edge, the well (left of its symbol), and the card's own fill right of its text.
        let panel = try sample(card, panel: true, name, at: [0.25, 12, 210])
        #expect(near(panel[0], sunken, name) && near(panel[1], surface, name) && near(panel[2], sunken, name))
        let main = try sample(card, panel: false, name, at: [0.25, 12, 210])
        #expect(near(main[0], surface, name) && near(main[1], sunken, name) && near(main[2], surface, name))
    }

    /// Two sources have room for whole cards in a 680 pt answer, where the grid alone made four narrow columns.
    @Test(arguments: [(2, 680.0, 216.0), (3, 680, 216), (4, 680, 164), (2, 380, 186)])
    func citeCardsTakeTheRoomThereIs(count: Int, width: Double, card: Double) {
        let sources = (1...count).map {
            AskSourceInput(
                id: $0, sourceID: "s\($0)", title: "Evening notes about the harbor", symbol: "waveform", time: "6:12 PM"
            )
        }
        let reply = AskReplyInput(
            versionID: "v1", completed: [.paragraph([.text("Friday")])], open: nil, sources: sources, result: .stopped,
            workLine: "Looked in your dictations", evidence: [], time: "3:06 PM", timeTooltip: "", spokenText: "Friday",
            spokenValue: "", last: true, readAloudAvailable: false)
        let host = NSHostingView(
            rootView: AskReplyView(
                reply: reply, appearance: .init(), recover: { _ in }, perform: { _ in }, selectVersion: { _ in },
                citation: { _, _ in }))
        host.frame = NSRect(x: 0, y: 0, width: width, height: 400)
        host.layoutSubtreeIfNeeded()
        func controls(_ view: NSView) -> [AskSourceButton] {
            (view as? AskSourceButton).map { [$0] } ?? view.subviews.flatMap(controls)
        }
        let widths = controls(host).map(\.bounds.width)
        #expect(widths.count == count && widths.allSatisfy { abs($0 - card) <= 1 }, "\(widths)")
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func aWebSourceCardIsRaisedByItsFill(_ name: NSAppearance.Name) throws {
        let card = AskWebSourceCard(
            source: AskWebSourceInput(title: "Tides", provider: "Search", host: "example.org"), index: 0,
            appearance: AskAppearance(), open: {}
        ).frame(width: 240)
        let panel = try sample(card, panel: true, name, at: [0.25, 3])
        #expect(near(panel[0], sunken, name) && near(panel[1], sunken, name))
        let main = try sample(card, panel: false, name, at: [0.25, 3])
        #expect(near(main[0], surface, name) && near(main[1], surface, name))
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func aPreviewCardIsRaisedWithASurfaceThumbnailWell(_ name: NSAppearance.Name) throws {
        let card = AskPreviewCard(
            card: AskCardInput(id: "f", kind: .file, name: "Plan.pdf", typeName: "PDF", symbol: "doc"),
            removable: false, actions: AskCardActions())
        let panel = try sample(card, panel: true, name, at: [0.25, 4, 12])
        #expect(near(panel[0], sunken, name) && near(panel[1], sunken, name) && near(panel[2], surface, name))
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

    /// With Increase Contrast a cite or web card draws `border-hc` 1 pt at rest and 2 pt while its control has keyboard
    /// focus, on a panel and in the main window.
    @Test(arguments: [true, false])
    func increaseContrastWidensTheEdgeOfAFocusedSourceCard(panel: Bool) async throws {
        let contrast = AskAppearance(increaseContrast: true)
        let cards: [AnyView] = [
            AnyView(
                AskCiteCard(
                    versionID: "v1",
                    source: AskSourceInput(id: 1, sourceID: "s1", title: "Plan", symbol: "doc", time: "9:41"),
                    appearance: contrast, activate: { _, _ in }
                ).frame(width: 216)),
            AnyView(
                AskWebSourceCard(
                    source: AskWebSourceInput(title: "Tides", provider: "Search", host: "example.org"), index: 0,
                    appearance: contrast, open: {}
                ).frame(width: 240)),
        ]
        for card in cards {
            let root = card.environment(\.askCardOnPanel, panel).padding(20)
                .background(HaloTokens.Color.surface.color)
            let host = NSHostingView(rootView: root)
            host.appearance = NSAppearance(named: .aqua)
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = host
            /// The pixel `x` points from the root's leading edge at mid height, as 8-bit sRGB.
            func pixel(_ x: CGFloat) throws -> [Int] {
                host.layoutSubtreeIfNeeded()
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
                let color = try #require(
                    bitmap.colorAt(x: Int(x * scale), y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
                return [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
            }
            // The edge's own pixel, and one 1.25 pt inside the card: past a 1 pt edge, inside a 2 pt one.
            #expect(try pixel(21.25) != pixel(20.25), "panel=\(panel)")
            let control = try #require(Self.washButton(in: host))
            #expect(window.makeFirstResponder(control))
            var edged = false
            for _ in 0..<100 where !edged {
                try await Task.sleep(for: .milliseconds(10))
                edged = try pixel(21.25) == pixel(20.25)
            }
            #expect(edged, "panel=\(panel)")
        }
    }

    private static func washButton(in view: NSView) -> AskWashButton? {
        if let button = view as? AskWashButton { return button }
        for child in view.subviews {
            if let found = washButton(in: child) { return found }
        }
        return nil
    }
}
