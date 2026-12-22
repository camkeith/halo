import AppKit
import SwiftUI
import Testing

@testable import HaloUI

/// CLEAN COMPOSER and CLEAN CHAT (add-ask D41): Ask's controls mark hover, press and keyboard focus with a soft fill,
/// never an outline or a focus ring.
@MainActor @Suite struct AskWashTests {
    @Test func theFillStepsFromHoverToFocusToPress() {
        #expect(AskWash.overlayOpacity(hovering: false, focused: false, pressed: false) == 0)
        let hover = AskWash.overlayOpacity(hovering: true, focused: false, pressed: false)
        let focus = AskWash.overlayOpacity(hovering: true, focused: true, pressed: false)
        let press = AskWash.overlayOpacity(hovering: true, focused: true, pressed: true)
        #expect(0 < hover && hover < focus && focus < press)
        #expect(AskWash.hover < AskWash.pressed)
    }

    @Test func aFocusedButtonFillsInsteadOfDrawingARing() async throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 80), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let button = AskWashButton(title: "Open in Halo", target: nil, action: nil)
        button.frame = NSRect(x: 20, y: 20, width: 100, height: 32)
        window.contentView?.addSubview(button)
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(button.focusRingType == .none)
        #expect(button.washOpacity == 0)

        try #require(window.makeFirstResponder(button))
        for _ in 0..<50 where button.washOpacity == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(button.washOpacity == AskWash.overlayFocus)
        window.makeFirstResponder(nil)
        for _ in 0..<50 where button.washOpacity > 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(button.washOpacity == 0)
    }

    /// A text button's title is `ink`: the system's secondary color, under 4.5:1 in light, reads as disabled.
    @Test(arguments: [true, false], [NSAppearance.Name.aqua, .darkAqua])
    func aTextButtonsTitleIsInk(plain: Bool, name: NSAppearance.Name) throws {
        let host = NSHostingView(
            rootView: AskInlineButton(title: "Get Model…", plain: plain) {}
                .fixedSize().padding(8).background(HaloTokens.Color.selection.color))
        host.appearance = NSAppearance(named: name)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        func luminance(_ x: Int, _ y: Int) -> Double {
            guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return 0 }
            func linear(_ value: CGFloat) -> Double {
                value <= 0.04045 ? Double(value) / 12.92 : pow((Double(value) + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent)
                + 0.0722 * linear(color.blueComponent)
        }
        let ground = luminance(1, 1)
        let contrasts = (0..<rep.pixelsWide).flatMap { x in
            (0..<rep.pixelsHigh).map { y in
                let ink = luminance(x, y)
                return (max(ink, ground) + 0.05) / (min(ink, ground) + 0.05)
            }
        }
        // The strokes' strongest pixel, drawn without a screen: the secondary color reaches 8:1 there at most.
        #expect(try #require(contrasts.max()) > 10)
    }

    @Test func hoverFillsOnlyWhereTheLabelDoesNotFillItself() throws {
        let button = AskWashButton(title: "Web", target: nil, action: nil)
        let event = try #require(
            NSEvent.enterExitEvent(
                with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                eventNumber: 0, trackingNumber: 0, userData: nil))
        button.mouseEntered(with: event)
        #expect(button.washOpacity == AskWash.overlayHover)
        button.washesHover = false
        #expect(button.washOpacity == 0)
        button.washesHover = true
        button.isEnabled = false
        #expect(button.washOpacity == 0)
    }

    @Test func bubbleFocusIsADeeperFill() {
        #expect(AskMessageRow.bubbleFill(focused: false) == HaloTokens.Color.sunken)
        #expect(AskMessageRow.bubbleFill(focused: true) == HaloTokens.Color.sidebarSelection)
    }
}
