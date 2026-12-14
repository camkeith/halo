import AppKit
import SwiftUI
import Testing

@testable import HaloUI

@MainActor @Suite struct TimelineRailRenderingTests {
    @Test(arguments: [ColorScheme.light, .dark])
    func linkedRowsShareTheTimestampEdgeAndRail(_ scheme: ColorScheme) throws {
        try HaloFonts.registerBundledFonts()
        let item = TimelineRowView(
            time: "12:30 PM", title: AttributedString("Earlier item"), caption: nil,
            copied: false, label: "Earlier item",
            rail: RailCell(mark: .dot, linksAbove: false, linksBelow: true), reduceMotion: true)
        let now = RailNowRow(time: "2:18 PM", live: false, linksAbove: true)
        let itemHeight = try render(item, scheme: scheme).pixelsHigh
        let rows = VStack(spacing: 0) {
            item
            now
        }
        let image = try render(rows, scheme: scheme)
        let nowHeight = image.pixelsHigh - itemHeight
        // NSBitmapImageRep uses top-left pixel coordinates. Both rows carry the content inset themselves; the title and
        // rail are to the right of this crop.
        let inset = Int(HaloTokens.Layout.contentInset * 2)
        let gutter = inset..<(inset + Int(HaloTokens.Layout.transcriptTimestampGutter * 2))
        let itemTime = try #require(rightmostInk(image, x: gutter, y: 0..<itemHeight))
        let nowTime = try #require(rightmostInk(image, x: gutter, y: itemHeight..<image.pixelsHigh))
        #expect(abs(itemTime - nowTime) <= 1)

        // Find the vertical stroke independently in each row, away from the dot and horizontal rule.
        let railBand = gutter.upperBound..<(inset + Int(RailGeometry.titleLeading * 2))
        let itemStroke = try #require(rightmostInk(image, x: railBand, y: (itemHeight - 6)..<(itemHeight - 5)))
        let nowStroke = try #require(rightmostInk(image, x: railBand, y: (itemHeight + 5)..<(itemHeight + 6)))
        #expect(itemStroke == nowStroke)
        for y in (itemHeight - 6)..<(itemHeight + nowHeight / 2) {
            #expect(rightmostInk(image, x: itemStroke..<(itemStroke + 1), y: y..<(y + 1)) != nil, "rail gap at y=\(y)")
        }
    }

    /// Unpadded 12-hour times line up on their trailing edge in a plain ledger row too (the Dictations list and
    /// search results), so "9:41 AM" over "10:02 AM" keeps the colons and AM or PM in one column.
    @Test(arguments: [ColorScheme.light, .dark])
    func plainRowsRightAlignTheTime(_ scheme: ColorScheme) throws {
        try HaloFonts.registerBundledFonts()
        func row(_ time: String) -> TimelineRowView {
            TimelineRowView(
                time: time, title: AttributedString("Item"), caption: nil, copied: false, label: "Item",
                reduceMotion: true)
        }
        let shortHeight = try render(row("9:41 AM"), scheme: scheme).pixelsHigh
        let rows = VStack(spacing: 0) {
            row("9:41 AM")
            row("10:02 AM")
        }
        let image = try render(rows, scheme: scheme)
        let inset = Int(HaloTokens.Layout.contentInset * 2)
        let gutter = inset..<(inset + Int(HaloTokens.Layout.transcriptTimestampGutter * 2))
        let short = try #require(rightmostInk(image, x: gutter, y: 0..<shortHeight))
        let long = try #require(rightmostInk(image, x: gutter, y: shortHeight..<image.pixelsHigh))
        #expect(abs(short - long) <= 1, "time trailing edges \(short) and \(long)")
        let shortStart = try #require(leftmostInk(image, x: gutter, y: 0..<shortHeight))
        let longStart = try #require(leftmostInk(image, x: gutter, y: shortHeight..<image.pixelsHigh))
        #expect(shortStart > longStart + 4, "the shorter time starts at \(shortStart), the longer at \(longStart)")
    }

    /// A rail row wraps a long title in full instead of cutting it; a plain ledger row keeps one line.
    @Test func railTitlesWrapInFull() throws {
        try HaloFonts.registerBundledFonts()
        let long =
            "Lunch ran long, so the release review starts at one instead; move the pricing walkthrough "
            + "to Thursday morning and ask Ana to send the updated deck to the whole team before then."
        func row(_ title: String, rail: Bool) -> TimelineRowView {
            let cell = RailCell(mark: .dot, linksAbove: false, linksBelow: false)
            return TimelineRowView(
                time: "12:30 PM", title: AttributedString(title), caption: nil, copied: false, label: title,
                rail: rail ? cell : nil, reduceMotion: true)
        }
        let short = try render(row("Short", rail: true), scheme: .light).pixelsHigh
        let wrapped = try render(row(long, rail: true), scheme: .light).pixelsHigh
        let plain = try render(row(long, rail: false), scheme: .light).pixelsHigh
        #expect(wrapped >= short + 2 * 30, "a 320 pt rail row should take at least three title lines")
        #expect(plain == short)
    }

    private func render(_ view: some View, scheme: ColorScheme) throws -> NSBitmapImageRep {
        let renderer = ImageRenderer(
            content: view.frame(width: 320).background(HaloTokens.Color.ground.color).environment(\.colorScheme, scheme)
        )
        renderer.scale = 2
        return NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
    }

    private func leftmostInk(_ image: NSBitmapImageRep, x: Range<Int>, y: Range<Int>) -> Int? {
        let ground = image.colorAt(x: image.pixelsWide - 1, y: 0)!.redComponent
        let inkByColumn = x.map { column in
            y.map { abs(image.colorAt(x: column, y: $0)!.redComponent - ground) }.max() ?? 0
        }
        guard let strongestInk = inkByColumn.max(), strongestInk > 0.1 else { return nil }
        return inkByColumn.firstIndex(where: { $0 > strongestInk * 0.3 }).map { x.lowerBound + $0 }
    }

    private func rightmostInk(_ image: NSBitmapImageRep, x: Range<Int>, y: Range<Int>) -> Int? {
        let ground = image.colorAt(x: image.pixelsWide - 1, y: 0)!.redComponent
        let inkByColumn = x.map { column in
            y.map { abs(image.colorAt(x: column, y: $0)!.redComponent - ground) }.max() ?? 0
        }
        guard let strongestInk = inkByColumn.max(), strongestInk > 0.1 else { return nil }
        return inkByColumn.lastIndex(where: { $0 > strongestInk * 0.3 }).map { x.lowerBound + $0 }
    }
}
