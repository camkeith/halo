import AppKit
import HaloUI
import SwiftUI
import Testing

@testable import Halo

/// A plain button in a popover reads as a button, not as a disabled one: its title is `ink`, where the system draws a
/// borderless title in its secondary color (3.95:1 in light, under the 4.5:1 floor).
@MainActor @Suite struct CalendarDetailButtonTests {
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func aPlainTitleIsInk(_ name: NSAppearance.Name) throws {
        let host = NSHostingView(
            rootView: CalendarDetailActionButton(title: "Open in Calendar", help: "Opens it") {}
                .fixedSize().padding(8).background(HaloTokens.Color.surface.color))
        host.appearance = NSAppearance(named: name)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let ground = luminance(rep, 1, 1)
        let contrasts = (0..<rep.pixelsWide).flatMap { x in
            (0..<rep.pixelsHigh).map { y in
                let ink = luminance(rep, x, y)
                return (max(ink, ground) + 0.05) / (min(ink, ground) + 0.05)
            }
        }
        // The strokes' strongest pixel, drawn without a screen: the secondary color reaches 8:1 there at most.
        #expect(try #require(contrasts.max()) > 10)
    }

    private func luminance(_ rep: NSBitmapImageRep, _ x: Int, _ y: Int) -> Double {
        guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return 0 }
        func linear(_ value: CGFloat) -> Double {
            value <= 0.04045 ? Double(value) / 12.92 : pow((Double(value) + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent)
            + 0.0722 * linear(color.blueComponent)
    }
}
