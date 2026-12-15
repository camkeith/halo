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
