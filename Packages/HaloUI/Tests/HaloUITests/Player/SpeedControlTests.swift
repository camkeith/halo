import AppKit
import Testing

@testable import HaloUI

/// The speed chip and its notched slider (D11, owner rule PLAYBACK SPEED CONTROL).
@Suite @MainActor struct SpeedControlTests {
    func makeSlider() -> (NotchedSpeedSlider, CountingHaptics) {
        let slider = NotchedSpeedSlider(frame: NSRect(x: 0, y: 0, width: 280, height: 64))
        let haptics = CountingHaptics()
        slider.haptics = haptics
        slider.setNotch(PlayerSpeeds.normalNotch, animated: false)
        return (slider, haptics)
    }

    @Test func aReleaseBetweenNotchesSnapsToTheNearest() {
        let (slider, _) = makeSlider()
        let between = (slider.x(ofNotch: 4) + slider.x(ofNotch: 5)) / 2 - 2
        #expect(slider.nearestNotch(toX: between) == 4)
        #expect(slider.nearestNotch(toX: -50) == 0)
        #expect(slider.nearestNotch(toX: 1_000) == 7)
    }

    @Test func aDragFromOneToTwoAppliesEachNotchLiveWithOneTickEach() {
        let (slider, haptics) = makeSlider()
        var applied: [Int] = []
        slider.onChange = { applied.append($0) }
        slider.step(to: 6)
        #expect(applied == [3, 4, 5, 6])
        #expect(applied.map { PlayerSpeeds.values[$0] } == ["1.25x", "1.5x", "1.75x", "2x"])
        #expect(haptics.count == 4)
        slider.step(to: 6)
        #expect(haptics.count == 4)
    }

    @Test func keysStepAndEscapeCloses() {
        let (slider, _) = makeSlider()
        var closed = 0
        slider.onClose = { closed += 1 }
        func press(_ code: UInt16, _ characters: String = "") {
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
            slider.keyDown(with: event)
        }
        press(124)
        #expect(slider.notch == 3)
        press(125)
        #expect(slider.notch == 2)
        press(119)
        #expect(slider.notch == 7)
        press(115)
        #expect(slider.notch == 0)
        press(0, "]")
        #expect(slider.notch == 1)
        press(53)
        #expect(closed == 1)
    }

    @Test func accessibilityStepsOneNotchAndReadsTheValue() {
        let (slider, _) = makeSlider()
        slider.onChange = { _ in }
        _ = slider.accessibilityPerformIncrement()
        _ = slider.accessibilityPerformIncrement()
        #expect(slider.accessibilityValue() as? String == "1.5x")
        let chip = SpeedChip(frame: NSRect(x: 0, y: 0, width: 52, height: 24))
        var notches: [Int] = []
        chip.setNotch = { notches.append($0) }
        chip.update(notch: 4, labels: PlayerSpeeds.labels, values: PlayerSpeeds.values)
        #expect(chip.accessibilityValue() as? String == "1.5x")
        _ = chip.accessibilityPerformIncrement()
        _ = chip.accessibilityPerformDecrement()
        #expect(notches == [5, 3])
    }

    @Test func optionClickResetsWithoutOpening() {
        let chip = SpeedChip(frame: NSRect(x: 0, y: 0, width: 52, height: 24))
        var notches: [Int] = []
        chip.setNotch = { notches.append($0) }
        chip.update(notch: 6, labels: PlayerSpeeds.labels, values: PlayerSpeeds.values)
        let event = NSEvent.mouseEvent(
            with: .leftMouseUp, location: .zero, modifierFlags: [.option], timestamp: 0, windowNumber: 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 0)!
        chip.mouseUp(with: event)
        #expect(notches == [PlayerSpeeds.normalNotch])
        #expect(chip.popover == nil)
    }

    /// Esc and Return in the popover bring the focus back to the chip; the row closing it does not.
    @Test func onlyLeavingThePopoverByKeyFocusesTheChip() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let chip = SpeedChip(frame: NSRect(x: 100, y: 100, width: 52, height: 24))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 80, height: 22))
        window.contentView?.addSubview(chip)
        window.contentView?.addSubview(field)
        try #require(window.makeFirstResponder(field))
        let editing = window.firstResponder

        chip.openPopover()
        chip.closePopover()
        #expect(chip.popover == nil)
        #expect(window.firstResponder === editing)

        chip.openPopover()
        try #require(chip.slider).cancelOperation(nil)
        #expect(chip.popover == nil)
        #expect(window.firstResponder === chip)
    }

    @Test func onlyFourNotchesAreLabelled() {
        #expect(PlayerSpeeds.labelledNotches.map { PlayerSpeeds.labels[$0] } == ["0.5×", "1×", "2×", "3×"])
        #expect(PlayerSpeeds.labels.count == 8)
    }

    @Test func theChipHasNoStrokeAtRest() {
        let chip = SpeedChip(frame: NSRect(x: 0, y: 0, width: 52, height: 24))
        chip.layoutSubtreeIfNeeded()
        #expect(chip.restingStroke == 0)
    }

    @Test func reduceMotionMovesTheThumbWithoutAnimation() {
        PlayerMotion.override = true
        defer { PlayerMotion.override = nil }
        let (slider, _) = makeSlider()
        slider.onChange = { _ in }
        slider.step(to: 5)
        let keys = allLayers(slider.layer!).flatMap { $0.animationKeys() ?? [] }
        #expect(keys.isEmpty)
    }
}
