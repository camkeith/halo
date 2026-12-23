import AppKit
import SwiftUI
import Testing

@testable import HaloUI

/// DESIGN.md "Sheets are raised": a question over a page is `surface` with a hairline inside its own edge, so in dark it
/// does not read as text over a page of the same ground.
@Suite @MainActor struct HaloSheetBackgroundTests {
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func aQuestionIsRaisedWithAnEdge(_ name: NSAppearance.Name) throws {
        let appearance = try #require(NSAppearance(named: name))
        for sheet in [
            AnyView(
                HaloDestructiveConfirmation(
                    title: "Delete this dictation?", message: "Its text is removed.", confirmTitle: "Delete",
                    cancel: {}, confirm: {})),
            AnyView(RenameCallAudioSheet(current: "Others") { _ in }),
            AnyView(
                FolderNameSheet(title: "Rename Folder", confirm: "Rename", initial: "Work", siblings: [], except: nil) {
                    _ in
                }),
            AnyView(MemoryForgetSearchingView(cancel: {})),
        ] {
            let host = NSHostingView(rootView: sheet)
            host.appearance = appearance
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            // Half way down the leading side: the edge, then the fill inside the padding.
            #expect(try matches(rep, x: 0, HaloTokens.Color.rule, appearance))
            #expect(try matches(rep, x: 8, HaloTokens.Color.surface, appearance))
        }
    }

    private func matches(_ rep: NSBitmapImageRep, x: Int, _ token: ColorToken, _ appearance: NSAppearance) throws
        -> Bool
    {
        let pixel = try #require(rep.colorAt(x: x, y: rep.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        var expected: NSColor?
        appearance.performAsCurrentDrawingAppearance { expected = NSColor(token.color).usingColorSpace(.sRGB) }
        let color = try #require(expected)
        return abs(pixel.redComponent - color.redComponent) < 0.02
            && abs(pixel.greenComponent - color.greenComponent) < 0.02
            && abs(pixel.blueComponent - color.blueComponent) < 0.02
    }
}
