import CoreText
import SwiftUI

/// Registers the bundled brand fonts and turns a `TypeStyle` into a `Font` (design.md D8).
public enum HaloFonts {
    /// Registers every `.ttf` in the bundle's `Fonts` folder for this process. Safe to call twice.
    public static func registerBundledFonts() throws {
        guard let urls = Bundle.module.urls(forResourcesWithExtension: "ttf", subdirectory: "Fonts"), !urls.isEmpty
        else { throw CocoaError(.fileNoSuchFile) }
        for url in urls {
            var error: Unmanaged<CFError>?
            if CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) { continue }
            guard let error = error?.takeRetainedValue() else { continue }
            let nsError = error as Error as NSError
            if nsError.domain == (kCTFontManagerErrorDomain as String),
                nsError.code == CTFontManagerError.alreadyRegistered.rawValue
            {
                continue
            }
            throw error
        }
    }

    public static func font(_ style: TypeStyle) -> Font {
        switch style.face {
        case .archivo, .martianMono:
            Font(ctFont(for: style))
        case .sfPro:
            .system(size: style.size, weight: style.weight ?? .regular)
        case .newYork:
            .system(size: style.size, weight: style.weight ?? .regular, design: .serif)
        }
    }

    /// A bundled face with both variation axes set; the files' default instances are not the ones we want.
    static func ctFont(for style: TypeStyle) -> CTFont {
        let wdthAxis = 0x7764_7468
        let wghtAxis = 0x7767_6874
        let attributes: [CFString: Any] = [
            kCTFontFamilyNameAttribute: style.face.bundledFamilyName ?? "",
            kCTFontVariationAttribute: [wdthAxis: style.wdth ?? 0, wghtAxis: style.wght ?? 0],
        ]
        let descriptor = CTFontDescriptorCreateWithAttributes(attributes as CFDictionary)
        return CTFontCreateWithFontDescriptor(descriptor, style.size, nil)
    }
}

extension View {
    /// Applies a type style's font, tracking and line height.
    public func haloTextStyle(_ style: TypeStyle) -> some View {
        font(HaloFonts.font(style))
            .tracking((style.tracking ?? 0) * style.size)
            .lineHeight(.exact(points: style.lineHeight))
    }
}
