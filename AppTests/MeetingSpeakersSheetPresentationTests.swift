import AppKit
import Foundation
import HaloUI
import SwiftUI
import Testing

/// The Speakers sheet presented over a page in Halo, where an application runs and AppKit applies a sheet window's
/// size (add-meeting-speakers round 4, U5 and U6): Save that refuses names shows every reason line, unclipped, growing
/// the sheet when they need more room than it has, and the sheet's `surface` fill reaches its window's bottom edge.
/// `swift test` runs no application, so HaloUI's tests only check what the sheet asks of its window.
@MainActor @Suite(.serialized) struct MeetingSpeakersSheetPresentationTests {
    private struct Page: View {
        let sheet: MeetingSpeakersSheet
        @State var shown = true
        var body: some View {
            Color.clear.frame(width: 640, height: 560).sheet(isPresented: $shown) { sheet }
        }
    }

    /// The editable name fields, top to bottom.
    private func fields(in view: NSView) -> [NSTextField] {
        var found: [NSTextField] = []
        func walk(_ view: NSView) {
            if let field = view as? NSTextField, field.isEditable { found.append(field) }
            view.subviews.forEach(walk)
        }
        walk(view)
        return found.sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
    }

    /// Types `text` as AppKit reports a keystroke to the field.
    private func type(_ text: String, into field: NSTextField) {
        field.stringValue = text
        field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
    }

    /// The colour drawn at the middle of `view`'s bottom band, 6 points inside its edge.
    private func bottomBand(_ view: NSView) throws -> NSColor {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsHigh) / view.bounds.height
        let pixel = rep.colorAt(x: Int(view.bounds.midX * scale), y: rep.pixelsHigh - 1 - Int(6 * scale))
        return try #require(pixel?.usingColorSpace(.sRGB))
    }

    private func isSurface(_ color: NSColor, in appearance: NSAppearance) -> Bool {
        var expected: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            expected = NSColor(HaloTokens.Color.surface.color).usingColorSpace(.sRGB)
        }
        guard let expected else { return false }
        return abs(color.redComponent - expected.redComponent) < 0.02
            && abs(color.greenComponent - expected.greenComponent) < 0.02
            && abs(color.blueComponent - expected.blueComponent) < 0.02
    }

    @Test func refusedNamesShowEveryReasonAndTheFillReachesTheEdge() async throws {
        let state = MeetingSpeakersSheetState(
            content: .speakers(
                (1...3).map {
                    .init(
                        id: "\($0)", placeholder: "Speaker \($0)", name: "", timeSpoken: "1 minute",
                        longestLineID: nil)
                }), audioKept: true)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 560), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(
            rootView: Page(sheet: MeetingSpeakersSheet(state: state, focus: "1") { _ in }))
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try #require(await eventually { window.attachedSheet != nil })
        let sheet = try #require(window.attachedSheet)
        let content = try #require(sheet.contentView)
        try await Task.sleep(for: .milliseconds(500))
        let plain = content.fittingSize.height
        // The notes chore: the sheet opens at its content's height, with no spare band under the buttons.
        #expect(
            await eventually { abs(sheet.contentLayoutRect.height - content.fittingSize.height) < 1 },
            "opened at \(sheet.contentLayoutRect) for \(content.fittingSize)")
        let before = sheet.contentLayoutRect.height
        let found = fields(in: content)
        try #require(found.count == 3, "fields: \(found.count)")
        for (field, text) in zip(found, ["Me", "Others", "In the room"]) { type(text, into: field) }
        found[0].sendAction(found[0].action, to: found[0].target)
        // Three reason lines need more room than the sheet had, so the window grows (fitted sizing) instead of
        // clipping them.
        #expect(await eventually { content.fittingSize.height > plain }, "no reason lines")
        #expect(window.attachedSheet === sheet, "Save closed the sheet with refused names")
        #expect(content.fittingSize.height > before, "the reasons fit without growing: \(before)")
        #expect(
            await eventually { content.fittingSize.height <= sheet.contentLayoutRect.height + 1 },
            "the reasons are clipped: \(content.fittingSize) in \(sheet.contentLayoutRect)")
        // Whatever room is left over is the sheet's own fill, not the window's background.
        let band = try bottomBand(content)
        #expect(isSurface(band, in: content.effectiveAppearance), "bottom band: \(band)")
    }
}
