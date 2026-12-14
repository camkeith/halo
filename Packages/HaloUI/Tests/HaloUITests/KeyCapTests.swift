import CoreText
import Testing

@testable import HaloUI

@Suite struct KeyCapTests {
    @Test func modifiersComeInMacOrderThenTheKeyWord() {
        let caps = KeyCap.caps(for: KeyChord(KeyChord.space, [.shift, .control]))
        #expect(caps.map(\.label) == ["control", "shift", "space"])
        #expect(KeyCap.accessibilityLabel(caps) == "Control, Shift, Space")
    }

    @Test func lettersAreCapitals() {
        let caps = KeyCap.caps(for: KeyChord("v", [.command, .control]))
        #expect(caps.map(\.label) == ["control", "command", "V"])
        #expect(KeyCap.caps(for: KeyChord("d", [.control, .option])).map(\.label) == ["control", "option", "D"])
    }

    @Test func keysThatAreNotCharactersReadAsWords() {
        #expect(KeyCap.caps(for: KeyChord(KeyChord.escape, [])).map(\.label) == ["esc"])
        #expect(KeyCap.caps(for: KeyChord(KeyChord.returnKey, .command)).map(\.label) == ["command", "return"])
        #expect(KeyCap.caps(for: KeyChord(KeyChord.deleteKey, .command)).map(\.label) == ["command", "delete"])
        #expect(KeyCap.caps(for: KeyChord(KeyChord.upArrow, [])).map(\.label) == ["up"])
        #expect(KeyCap.caps(for: KeyChord(KeyChord.rightArrow, [])).map(\.accessibilityName) == ["Right Arrow"])
        #expect(KeyCap.caps(for: KeyChord("\u{F708}", [])).map(\.label) == ["F5"])
    }

    @Test func holdAndTwiceNameTheSideOfTheKey() {
        #expect(KeyCap.hold(key: .rightOption).map(\.label) == ["right option"])
        #expect(KeyCap.hold(key: .rightCommand).map(\.label) == ["right command"])
        #expect(KeyCap.hold(key: .fn).map(\.label) == ["fn"])
        #expect(KeyCap.hold(key: .controlOption).map(\.label) == ["control", "option"])
        let twice = KeyCap.twice(key: .rightOption)
        #expect(twice.map(\.label) == ["right option", "×2"])
        #expect(twice.last?.kind == .count)
        #expect(KeyCap.accessibilityLabel(twice) == "Right Option, twice")
        #expect(KeyCap.accessibilityLabel(KeyCap.twice(key: .fn)) == "Fn, twice")
    }

    @Test func everyLabelIsInMartianMono() throws {
        try HaloFonts.registerBundledFonts()
        var labels: [String] = []
        for key in DictationSettingsViewState.Key.allCases {
            labels += (KeyCap.hold(key: key) + KeyCap.twice(key: key)).map(\.label)
        }
        let chords = [
            KeyChord(KeyChord.space, [.control, .shift, .option, .command]), KeyChord("v", [.control, .command]),
            KeyChord(KeyChord.escape, []), KeyChord(KeyChord.returnKey, []), KeyChord(KeyChord.deleteKey, []),
            KeyChord(KeyChord.upArrow, []), KeyChord(KeyChord.downArrow, []), KeyChord(KeyChord.leftArrow, []),
            KeyChord(KeyChord.rightArrow, []), KeyChord("\t", []), KeyChord("\u{F717}", []), KeyChord("7", .command),
        ]
        for chord in chords { labels += KeyCap.caps(for: chord).map(\.label) }

        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 ×")
        let font = HaloFonts.ctFont(for: HaloTokens.Typography.monoCode)
        #expect(CTFontCopyFamilyName(font) as String == "Martian Mono")
        for label in labels {
            #expect(label.allSatisfy(allowed.contains), "\(label)")
            let units = Array(label.utf16)
            var glyphs = [CGGlyph](repeating: 0, count: units.count)
            #expect(CTFontGetGlyphsForCharacters(font, units, &glyphs, units.count), "\(label)")
        }
    }
}
