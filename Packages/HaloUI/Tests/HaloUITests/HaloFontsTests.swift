import AppKit
import CoreText
import HaloUI
import SwiftUI
import Testing

@Suite struct HaloFontsTests {
    @Test func registersBothFamiliesAndIsIdempotent() throws {
        try HaloFonts.registerBundledFonts()
        try HaloFonts.registerBundledFonts()
        let families = CTFontManagerCopyAvailableFontFamilyNames() as? [String] ?? []
        #expect(families.contains("Archivo"))
        #expect(families.contains("Martian Mono"))
    }

    @Test func titleEmptyIsArchivoWithAxes() throws {
        try HaloFonts.registerBundledFonts()
        let resolved = HaloFonts.font(HaloTokens.Typography.titleEmpty)
            .resolve(in: EnvironmentValues().fontResolutionContext)
        let ctFont = resolved.ctFont
        #expect(CTFontCopyFamilyName(ctFont) as String == "Archivo")
        #expect(CTFontGetSize(ctFont) == 24)
        let variation = CTFontCopyVariation(ctFont) as? [Int: Double] ?? [:]
        let wdth = try #require(variation[0x7764_7468])
        let wght = try #require(variation[0x7767_6874])
        #expect(abs(wdth - 112) <= 0.5)
        #expect(abs(wght - 560) <= 0.5)
    }

    @Test func bodyIsSystemFontRegular() {
        let resolved = HaloFonts.font(HaloTokens.Typography.body)
            .resolve(in: EnvironmentValues().fontResolutionContext)
        #expect(resolved.pointSize == 13)
        #expect(resolved.weight == .regular)
        #expect(CTFontCopyFamilyName(resolved.ctFont) as String == NSFont.systemFont(ofSize: 13).familyName)
    }
}
