import AppKit
import HaloUI
import Testing

@Suite struct ColorTokenTests {
    @Test func valuesPerAppearance() {
        #expect(HaloTokens.Color.ground.value(for: .aqua) == 0xe9edeb)
        #expect(HaloTokens.Color.ground.value(for: .darkAqua) == 0x101412)
        #expect(HaloTokens.Color.goldInk.value(for: .accessibilityHighContrastAqua) == 0x5f390d)
        #expect(HaloTokens.Color.ink.value(for: .accessibilityHighContrastDarkAqua) == 0xe6ebe8)
        #expect(HaloTokens.Color.graphite.value(for: .aqua) == 0x3b413e)
        #expect(HaloTokens.Color.graphite.value(for: .darkAqua) == 0x6a706d)
    }

    @Test(arguments: [(NSAppearance.Name.aqua, UInt32(0xe9edeb)), (.darkAqua, 0x101412)])
    func dynamicColorResolves(name: NSAppearance.Name, expected: UInt32) throws {
        let appearance = try #require(NSAppearance(named: name))
        var resolved: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            resolved = HaloTokens.Color.ground.nsColor.usingColorSpace(.sRGB)
        }
        let color = try #require(resolved)
        let rgb =
            UInt32((color.redComponent * 255).rounded()) << 16
            | UInt32((color.greenComponent * 255).rounded()) << 8
            | UInt32((color.blueComponent * 255).rounded())
        #expect(rgb == expected)
    }
}
