import AppKit
import HaloUI
import Testing

@Suite struct ColorTokenTests {
    /// A ledger's selection is drawn with tokens (`LedgerSelectionPainter`): every line of a row keeps its own ink on
    /// the unfocused selection token, and turns on-graphite on the focused graphite fill (DESIGN.md Colors).
    @Test func selectedRowInksMeetContrast() {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let selection = IslandContrast.channels(HaloTokens.Color.selection.value(for: appearance))
            for token in [HaloTokens.Color.ink, HaloTokens.Color.ink2, HaloTokens.Color.ink3] {
                let ink = IslandContrast.channels(token.value(for: appearance))
                #expect(IslandContrast.ratio(ink, selection) >= 4.5, "\(appearance.rawValue)")
            }
            let graphite = IslandContrast.channels(HaloTokens.Color.graphite.value(for: appearance))
            let onGraphite = IslandContrast.channels(HaloTokens.Color.onGraphite.value(for: appearance))
            #expect(IslandContrast.ratio(onGraphite, graphite) >= 4.5, "\(appearance.rawValue)")
        }
    }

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
