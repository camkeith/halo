import CoreGraphics
import Foundation
import Testing

@testable import HaloUI

@Suite struct EventBlockTextTests {
    private let fixed = CalendarTestSupport.FixedMeasure()
    private let fonts = EventBlockFontMeasure()

    private func content(
        _ title: String, location: String? = nil, caption: String? = nil, glyphs: [EventBlockGlyph] = []
    ) -> EventBlockContent {
        EventBlockContent(
            title: title, timeRange: "2:00 to 3:00 PM", startTime: "2:00 PM", location: location, caption: caption,
            glyphs: glyphs)
    }

    private func titleText(_ text: EventBlockText) -> String {
        text.lines.filter { $0.kind == .title }.map(\.text).joined(separator: " ")
    }

    /// The invariants every layout keeps: text inside the block's text width, no glyph over text, a time that is the
    /// whole range or the start, and nothing below the block but a forced first title line.
    private func checkInvariants(_ text: EventBlockText, _ size: CGSize, _ measure: some EventBlockTextMeasuring) {
        let width = size.width - EventBlockText.leadingInset - EventBlockText.trailingInset
        for line in text.lines {
            #expect(line.rect.maxX <= EventBlockText.leadingInset + width + 0.001, "\(line.text) in \(size)")
            if line.kind == .time { #expect(["2:00 to 3:00 PM", "2:00 PM"].contains(line.text)) }
            if line.rect.minY > EventBlockText.verticalInset {
                #expect(line.rect.maxY <= size.height - EventBlockText.verticalInset + 0.001, "\(line.text) in \(size)")
            }
        }
        for glyph in text.glyphs {
            #expect(glyph.rect.maxX <= EventBlockText.leadingInset + width + 0.001)
            for line in text.lines {
                #expect(!glyph.rect.insetBy(dx: 0.5, dy: 0.5).intersects(line.rect), "\(glyph.glyph) over \(line.text)")
            }
        }
    }

    @Test func titleWrapsInFullWhenLinesAllow() throws {
        let size = CGSize(width: 110, height: 72)
        let text = EventBlockText(content: content("Sync with Alex about the launch plan"), size: size, measure: fonts)
        #expect(!text.isTitleCut)
        #expect(titleText(text) == "Sync with Alex about the launch plan")
        #expect(text.lines.filter { $0.kind == .title }.count >= 2)
        let lastTitle = try #require(text.lines.last { $0.kind == .title })
        let time = try #require(text.lines.first { $0.kind == .time })
        #expect(time.rect.minY >= lastTitle.rect.maxY)
        checkInvariants(text, size, fonts)
    }

    @Test func timeTakesItsOwnLineInATallBlock() throws {
        let text = EventBlockText(
            content: content("Design review"), size: CGSize(width: 200, height: 60), measure: fixed)
        let title = try #require(text.lines.first)
        let time = try #require(text.lines.first { $0.kind == .time })
        #expect(title.kind == .title && title.text == "Design review")
        #expect(time.rect.minY == title.rect.maxY && time.rect.minX == EventBlockText.leadingInset)
        #expect(time.text == "2:00 to 3:00 PM" && text.timeShown == .range)
    }

    /// An all-day bar has no clock time: a wide bar draws the title alone, and the tooltip and VoiceOver label list
    /// no empty part.
    @Test func anAllDayBarDrawsNoTime() {
        let allDay = EventBlockContent(
            title: "Team offsite", timeRange: "", startTime: "", tooltipLines: ["All day"])
        for size in [CGSize(width: 400, height: 20), CGSize(width: 120, height: 120)] {
            let text = EventBlockText(content: allDay, size: size, measure: fixed)
            #expect(text.timeShown == .none)
            #expect(text.lines.allSatisfy { $0.kind == .title }, "\(size)")
            #expect(text.tooltip == "Team offsite\nAll day")
            #expect(text.accessibilityLabel == "Team offsite, All day")
        }
    }

    @Test func timeRangeIsNeverBroken() {
        // 6 pt per character: the range is 90 pt, the start 42 pt.
        for (width, shown) in [(CGFloat(101), EventBlockText.TimeShown.range), (80, .start), (50, .none)] {
            let text = EventBlockText(content: content("Lunch"), size: CGSize(width: width, height: 40), measure: fixed)
            #expect(text.timeShown == shown, "width \(width)")
            checkInvariants(text, CGSize(width: width, height: 40), fixed)
        }
        // A one-line block puts the time after the title only when both fit whole.
        for (width, shown) in [(CGFloat(200), EventBlockText.TimeShown.range), (100, .start), (60, .none)] {
            let size = CGSize(width: width, height: 22)
            let text = EventBlockText(content: content("Lunch"), size: size, measure: fixed)
            #expect(text.timeShown == shown, "one line, width \(width)")
            #expect(Set(text.lines.map(\.rect.minY)).count == 1)
            checkInvariants(text, size, fixed)
        }
    }

    @Test func glyphsGoAfterTextOnTheirOwnLineOrAreDropped() throws {
        // After the last text line when they fit.
        let after = EventBlockText(
            content: content("Lunch", glyphs: [.repeating]), size: CGSize(width: 200, height: 40), measure: fixed)
        let time = try #require(after.lines.last)
        #expect(after.glyphs.map(\.glyph) == [.repeating])
        #expect(after.glyphs[0].rect.minY == time.rect.minY && after.glyphs[0].rect.minX > time.rect.maxX)
        // On their own line when no text line has room.
        let three: [EventBlockGlyph] = [.repeating, .videoCall, .readOnly]
        let own = EventBlockText(
            content: content("Quarterly planning", glyphs: three), size: CGSize(width: 120, height: 60), measure: fixed)
        let lastText = try #require(own.lines.last)
        #expect(own.glyphs.count == 3)
        #expect(own.glyphs.allSatisfy { $0.rect.minY >= lastText.rect.maxY })
        checkInvariants(own, CGSize(width: 120, height: 60), fixed)
        // Dropped when no line is free; their meaning stays in the tooltip.
        let dropped = EventBlockText(
            content: content("Quarterly planning", glyphs: three), size: CGSize(width: 120, height: 36), measure: fixed)
        #expect(dropped.glyphs.isEmpty)
        #expect(dropped.tooltip.contains("Repeats") && dropped.tooltip.contains("Video call"))
        #expect(dropped.accessibilityLabel.contains("Read only"))
    }

    @Test func designCritKeepsTitleTimeAndGlyphsApart() throws {
        // The mock's "Design crit" block: one hour at the default height, a location and a video link.
        let size = CGSize(width: 150, height: 48)
        let text = EventBlockText(
            content: EventBlockContent(
                title: "Design crit", timeRange: "5:00 to 6:00 PM", startTime: "5:00 PM", location: "Studio B",
                glyphs: [.videoCall]),
            size: size, measure: fonts)
        #expect(text.lines.map(\.text).prefix(2) == ["Design crit", "5:00 to 6:00 PM"])
        #expect(Set(text.glyphs.map(\.glyph)) == [.videoCall, .location])
        for glyph in text.glyphs {
            for line in text.lines { #expect(!glyph.rect.intersects(line.rect)) }
        }
        #expect(text.tooltip.contains("Studio B"))
    }

    @Test func cutsOnlyAtAWordWithAnEllipsis() {
        // 10 characters per line.
        let one = EventBlockText(
            content: content("Pricing thoughts review"), size: CGSize(width: 71, height: 22), measure: fixed)
        #expect(one.isTitleCut)
        #expect(one.lines.map(\.text) == ["Pricing\u{2026}"])
        let two = EventBlockText(
            content: content("Pricing thoughts review"), size: CGSize(width: 71, height: 36), measure: fixed)
        #expect(two.lines.map(\.text) == ["Pricing", "thoughts\u{2026}"])
        // A title that fits is never cut.
        let whole = EventBlockText(content: content("Pricing"), size: CGSize(width: 71, height: 22), measure: fixed)
        #expect(!whole.isTitleCut && whole.lines.first?.text == "Pricing")
        // A first word wider than the line is the only cut between characters.
        let long = EventBlockText(
            content: content("Supercalifragilistic"), size: CGSize(width: 71, height: 22), measure: fixed)
        #expect(long.lines.first?.text == "Supercali\u{2026}")
    }

    @Test func tooltipAndVoiceOverHoldEverything() {
        let text = EventBlockText(
            content: EventBlockContent(
                title: "Sync with Alex about the launch plan", timeRange: "2:00 to 3:00 PM", startTime: "2:00 PM",
                location: "Room 4", glyphs: [.repeating, .videoCall, .armed],
                tooltipLines: ["Launch moves to Tuesday", "2 next steps open"]),
            size: CGSize(width: 70, height: 22), measure: fixed)
        #expect(
            text.tooltip
                == "Sync with Alex about the launch plan\n2:00 to 3:00 PM\nRoom 4\nRepeats\nVideo call\nHalo will record\n"
                + "Launch moves to Tuesday\n2 next steps open")
        #expect(
            text.accessibilityLabel
                == "Sync with Alex about the launch plan, 2:00 to 3:00 PM, Room 4, Repeats, Video call, "
                + "Halo will record, Launch moves to Tuesday, 2 next steps open")
    }

    @Test func invariantsHoldAcrossSizes() {
        let titles = ["Lunch", "Design review", "Sync with Alex about the launch plan", "Pricing thoughts", "1:1"]
        for title in titles {
            for width in stride(from: CGFloat(60), through: 240, by: 20) {
                for height in stride(from: CGFloat(22), through: 120, by: 7) {
                    let size = CGSize(width: width, height: height)
                    let all = content(title, location: "Room 4", caption: "18 min left", glyphs: [.repeating, .armed])
                    checkInvariants(EventBlockText(content: all, size: size, measure: fixed), size, fixed)
                    checkInvariants(EventBlockText(content: all, size: size, measure: fonts), size, fonts)
                }
            }
        }
    }

    @Test func titleSizeFollowsTheHourHeight() {
        let sizes = TimeGridLayout<String>.hourHeights.map { EventBlockFontMeasure.titleSize(forHourHeight: $0) }
        #expect(sizes == [12, 12, 12, 13, 14, 16])
    }
}
