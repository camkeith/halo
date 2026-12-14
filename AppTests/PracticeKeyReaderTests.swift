import AppKit
import Carbon.HIToolbox
import HaloPlatform
import Testing

@testable import Halo

/// The practice's key reading (add-onboarding-shortcuts D3, task 6.1): which dictation keys are down, by the hotkey's
/// own `DictationKey.isDown(in:)`, and the chord a key-down presses. Plain values; no event tap or monitor.
@Suite @MainActor struct PracticeKeyReaderTests {
    /// `NX_DEVICELALTKEYMASK`, `NX_DEVICERALTKEYMASK`, `NX_DEVICELCMDKEYMASK`, `NX_DEVICERCMDKEYMASK`
    /// (IOKit `IOLLEvent.h`), with the device-independent flag each side also sets.
    private static let leftOption = CGEventFlags.maskAlternate.rawValue | 0x20
    private static let rightOption = CGEventFlags.maskAlternate.rawValue | 0x40
    private static let leftCommand = CGEventFlags.maskCommand.rawValue | 0x08
    private static let rightCommand = CGEventFlags.maskCommand.rawValue | 0x10

    private static func flags(_ keyCode: Int, _ flags: UInt64) -> PracticeKeyReader? {
        PracticeKeyReader(type: .flagsChanged, keyCode: UInt16(keyCode), flags: flags, carbonModifiers: 0)
    }

    @Test func rightOptionCountsAndLeftOptionDoesNot() {
        #expect(Self.flags(kVK_RightOption, Self.rightOption)?.keysDown == [.rightOption])
        #expect(Self.flags(kVK_Option, Self.leftOption)?.keysDown == [])
    }

    @Test func rightCommandCountsAndLeftCommandDoesNot() {
        #expect(Self.flags(kVK_RightCommand, Self.rightCommand)?.keysDown == [.rightCommand])
        #expect(Self.flags(kVK_Command, Self.leftCommand)?.keysDown == [])
    }

    @Test func fnByTheFunctionFlag() {
        #expect(Self.flags(kVK_Function, CGEventFlags.maskSecondaryFn.rawValue)?.keysDown == [.fn])
        #expect(Self.flags(kVK_Function, 0)?.keysDown == [])
    }

    @Test func controlAndOptionNeedBoth() {
        #expect(Self.flags(kVK_Control, CGEventFlags.maskControl.rawValue)?.keysDown == [])
        #expect(Self.flags(kVK_Option, Self.leftOption)?.keysDown == [])
        let both = CGEventFlags.maskControl.rawValue | Self.leftOption
        #expect(Self.flags(kVK_Option, both)?.keysDown == [.controlOption])
        // Right Option with Control is both keys at once.
        let right = CGEventFlags.maskControl.rawValue | Self.rightOption
        #expect(Self.flags(kVK_RightOption, right)?.keysDown == [.rightOption, .controlOption])
    }

    @Test func flagsChangedPressesNoChord() {
        #expect(Self.flags(kVK_Function, CGEventFlags.maskSecondaryFn.rawValue)?.pressed == nil)
    }

    @Test func escapeIsKeyCode53() {
        let read = PracticeKeyReader(type: .keyDown, keyCode: 53, flags: 0, carbonModifiers: 0)
        #expect(read?.pressed == .escape)
        #expect(read?.keysDown == [])
    }

    @Test func controlCommandVIsTheCarbonChord() {
        let flags = CGEventFlags.maskControl.rawValue | Self.leftCommand
        let carbon = PracticeKeyReader.carbonModifiers([.control, .command])
        #expect(carbon == UInt32(controlKey | cmdKey))
        let read = PracticeKeyReader(type: .keyDown, keyCode: UInt16(kVK_ANSI_V), flags: flags, carbonModifiers: carbon)
        let chord = SessionHotkey(keyCode: UInt32(kVK_ANSI_V), carbonModifiers: UInt32(controlKey | cmdKey))
        #expect(read?.pressed == chord)
    }

    @Test func fnSpaceReadsAsTheFnSpaceHotkey() {
        let carbon = PracticeKeyReader.carbonModifiers(.function)
        let read = PracticeKeyReader(
            type: .keyDown, keyCode: UInt16(kVK_Space), flags: CGEventFlags.maskSecondaryFn.rawValue,
            carbonModifiers: carbon)
        #expect(read?.pressed == .fnSpace)
        #expect(read?.keysDown == [.fn])
    }

    @Test func keyUpPressesNothingAndOtherTypesAreIgnored() {
        #expect(PracticeKeyReader(type: .keyUp, keyCode: 53, flags: 0, carbonModifiers: 0)?.pressed == nil)
        #expect(PracticeKeyReader(type: .leftMouseDown, keyCode: 0, flags: 0, carbonModifiers: 0) == nil)
    }
}
