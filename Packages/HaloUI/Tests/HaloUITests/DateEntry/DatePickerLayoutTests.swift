import AppKit
import CoreGraphics
import Foundation
import SwiftUI
import Testing

@testable import HaloUI

@Suite struct DatePickerLayoutTests {
    private typealias F = PickerFixture

    @MainActor @Test(arguments: [ColorScheme.light, .dark], [false, true])
    func pickerBodyMasksTheBackdropAtTheTimeRow(scheme: ColorScheme, increaseContrast: Bool) throws {
        var state = DatePickerState(mode: .dateAndTime, value: F.now, now: F.now, calendar: F.calendar())
        state.increaseContrast = increaseContrast
        func sample(over backdrop: Color) throws -> [UInt8] {
            let renderer = ImageRenderer(
                content: DatePickerContent(
                    state: .constant(state), type: { _ in }, close: { _ in }, monthChanged: {},
                    postAnnouncement: { _ in }
                )
                .background(backdrop)
                .environment(\.colorScheme, scheme))
            let image = try #require(renderer.cgImage)
            let y =
                image.height
                - Int(
                    DatePickerLayout.inset + DatePickerLayout.footerHeight + DatePickerLayout.gap
                        + DatePickerLayout.timeErrorHeight + DatePickerLayout.timeRowHeight / 2)
            let pixel = try #require(image.cropping(to: CGRect(x: 2, y: y, width: 1, height: 1)))
            let context = try #require(
                CGContext(
                    data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return Array(
                UnsafeBufferPointer(start: try #require(context.data).assumingMemoryBound(to: UInt8.self), count: 4))
        }
        let redBackdrop = try sample(over: .red)
        let blueBackdrop = try sample(over: .blue)
        #expect(redBackdrop == blueBackdrop)
        #expect(redBackdrop[3] == 255)
    }

    @Test func everyMonthHasSixRows() {
        for firstWeekday in [1, 2] {
            let calendar = F.calendar(firstWeekday: firstWeekday)
            for year in [2026, 2027] {
                for month in 1...12 {
                    let first = calendar.date(from: DateComponents(year: year, month: month, day: 1))!
                    let grid = CalendarGrid.month(containing: first, calendar: calendar)
                    let model = MonthGridModel(grid: grid, today: F.now)
                    #expect(grid.days.count == 42)
                    #expect(model.rows.count == DatePickerLayout.rows)
                    #expect(model.rows.allSatisfy { $0.count == DatePickerLayout.columns })
                    #expect(calendar.component(.weekday, from: grid.days[0].date) == firstWeekday)
                }
            }
        }
    }

    @Test func mondayFirstHeader() {
        let calendar = F.calendar(firstWeekday: 2)
        let model = MonthGridModel(grid: CalendarGrid.month(containing: F.now, calendar: calendar), today: F.now)
        #expect(model.weekdayInitials == ["M", "T", "W", "T", "F", "S", "S"])
        let sunday = MonthGridModel(grid: CalendarGrid.month(containing: F.now, calendar: F.calendar()), today: F.now)
        #expect(sunday.weekdayInitials.first == "S")
    }

    @Test func heightIsOneConstantPerMode() {
        // The content height depends on the mode alone, so February 2026 (four weeks) and August 2026 (six)
        // open the same popover.
        let calendar = F.calendar()
        let february = DatePickerState(mode: .date, value: F.date(2026, 2, 10), now: F.now, calendar: calendar)
        let august = DatePickerState(mode: .date, value: F.date(2026, 8, 10), now: F.now, calendar: calendar)
        #expect(february.gridModel.rows.count == august.gridModel.rows.count)
        #expect(DatePickerLayout.gridHeight == CGFloat(192))
        for mode in [DatePickerState.Mode.date, .dateAndTime, .range] {
            #expect(DatePickerLayout.contentSize(for: mode).width == 312)
        }
        #expect(DatePickerLayout.contentHeight(for: .dateAndTime) > DatePickerLayout.contentHeight(for: .date))
        #expect(DatePickerLayout.contentHeight(for: .range) > DatePickerLayout.contentHeight(for: .date))
        #expect(DatePickerLayout.cellWidth == 36 && DatePickerLayout.cellHeight == 32)
        #expect(DatePickerLayout.cellWidth * 7 + DatePickerLayout.inset * 2 <= DatePickerLayout.width)
        #expect(DatePickerLayout.fieldMinHeight == 28)
    }

    @MainActor @Test(arguments: [DatePickerState.Mode.date, .dateAndTime, .range])
    func previewRendersCompleteCopyWithoutResizing(_ mode: DatePickerState.Mode) throws {
        let now = F.utc("2027-01-01T08:00:00Z")
        let zone = try #require(TimeZone(secondsFromGMT: 20_700))
        let calendar = F.calendar()
        var state =
            mode == .range
            ? DatePickerState(range: nil, now: now, calendar: calendar)
            : DatePickerState(mode: mode, value: now, timeZone: zone, now: now, calendar: calendar)
        state.reduceMotion = true

        func render<V: View>(_ view: V) throws -> CGImage {
            let renderer = ImageRenderer(content: view.environment(\.colorScheme, .light))
            renderer.scale = 2
            return try #require(renderer.cgImage)
        }

        func picker(_ state: DatePickerState) throws -> CGImage {
            try render(
                DatePickerContent(
                    state: .constant(state), type: { _ in }, close: { _ in }, monthChanged: {},
                    postAnnouncement: { _ in })
            )
        }

        let opening = try picker(state)
        let colors = PickerColors(highContrast: false)
        func check<V: View>(_ reference: V, for draft: DatePickerState, copy: String) throws {
            // Render the complete copy at the shipping width, without the picker's preview layout constraints.
            let expected = try render(
                reference
                    .frame(width: DatePickerLayout.width - 2 * DatePickerLayout.inset, alignment: .topLeading)
                    .background(colors(HaloTokens.Color.surface)))
            let actual = try picker(draft)
            #expect(actual.width == opening.width && actual.height == opening.height)
            #expect(expected.height > 32, "Fixture must wrap at the shipping width: \(copy)")
            #expect(
                expected.height <= Int(DatePickerLayout.previewHeight * 2), "Preview budget is too short for \(copy)")
            let top = DatePickerLayout.inset + DatePickerLayout.typedLineHeight + DatePickerLayout.gap
            let rect = CGRect(
                x: DatePickerLayout.inset * 2, y: top * 2, width: CGFloat(expected.width),
                height: CGFloat(expected.height))
            let crop = try #require(actual.cropping(to: rect))
            let actualPixels = try previewPixels(crop)
            let expectedPixels = try previewPixels(expected)
            // The full picker can round antialiasing differently from the isolated reference.
            let mismatches = zip(actualPixels, expectedPixels).count { abs(Int($0.0) - Int($0.1)) > 3 }
            #expect(mismatches == 0, "Preview did not render the full copy: \(copy)")
        }

        if mode == .dateAndTime {
            state.type("yesterday 11:59 pm", at: F.at(0))
            guard case .resolved(let text) = state.preview else {
                Issue.record("Expected a resolved date, time and zone")
                return
            }
            #expect(text == "Yesterday, Thu, Dec 31, 2026, 11:59 PM GMT+5:45")
            try check(
                Text(text)
                    .haloTextStyle(HaloTokens.Typography.callout)
                    .foregroundStyle(colors(HaloTokens.Color.ink))
                    .fixedSize(horizontal: false, vertical: true),
                for: state, copy: text)
        }

        state.type("blue moon", at: F.at(1))
        state.settle(at: F.at(2))
        let error =
            mode == .range
            ? "Halo can't read that as a range. Try “last 2 weeks” or “Dec 1 to 7”."
            : "Halo can't read that as a date. Try “tomorrow 3pm” or “Dec 9”."
        try #require(state.preview == .unreadable(error))
        try check(InlineError(message: error), for: state, copy: error)
    }

    private func previewPixels(_ image: CGImage) throws -> Data {
        let stride = image.width * 4
        let context = try #require(
            CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: stride,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Data(bytes: try #require(context.data), count: stride * image.height)
    }

    @MainActor @Test func focusStrokeRemainsVisibleOutsideTheGridAtItsCorners() throws {
        let grid = CalendarGrid.month(containing: F.now, calendar: F.calendar())
        let padding: CGFloat = 2
        let scale: CGFloat = 2
        let left = padding
        let right = left + DatePickerLayout.cellWidth * CGFloat(DatePickerLayout.columns)
        let top = padding + DatePickerLayout.headerHeight + DatePickerLayout.gap + DatePickerLayout.weekdayHeight
        let bottom = top + DatePickerLayout.gridHeight
        let halfWidth = DatePickerLayout.cellWidth / 2
        let halfHeight = DatePickerLayout.cellHeight / 2
        let corners: [(CalendarDay, [CGPoint])] = [
            (grid.days[0], [CGPoint(x: left - 0.5, y: top + halfHeight), CGPoint(x: left + halfWidth, y: top - 0.5)]),
            (
                grid.days[grid.days.count - 1],
                [CGPoint(x: right + 0.5, y: bottom - halfHeight), CGPoint(x: right - halfWidth, y: bottom + 0.5)]
            ),
        ]

        for (day, points) in corners {
            let model = MonthGridModel(grid: grid, today: F.now, focusedDay: day.date, reduceMotion: true)
            let renderer = ImageRenderer(
                content: DatePickerMonthGrid(model: model, select: { _, _ in }, page: { _ in }).padding(padding))
            renderer.scale = scale
            let image = try #require(renderer.cgImage)
            let pixel = try #require(
                CGContext(
                    data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            let bytes = try #require(pixel.data).assumingMemoryBound(to: UInt8.self)
            for point in points {
                let sample = try #require(
                    image.cropping(to: CGRect(x: point.x * scale, y: point.y * scale, width: 1, height: 1)))
                pixel.clear(CGRect(x: 0, y: 0, width: 1, height: 1))
                pixel.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                #expect(bytes[3] > 0, "Missing focus stroke at \(point)")
            }
        }
    }

    @Test func aBandWithNoPicker() {
        let calendar = F.calendar()
        let week = DateInterval(start: F.date(2026, 12, 6), end: F.date(2026, 12, 13))
        let model = MonthGridModel(
            grid: CalendarGrid.month(containing: F.now, calendar: calendar), today: F.now, selection: week,
            selectionEnds: false)
        let days = (6...12).map { F.date(2026, 12, $0) }
        #expect(days.allSatisfy { model.isInBand($0) })
        #expect(!days.contains { model.isSelectionEnd($0) })
        #expect(!model.isInBand(F.date(2026, 12, 5)) && !model.isInBand(F.date(2026, 12, 13)))
        #expect(model.position(of: F.date(2026, 12, 6)) == .inRange)
    }

    @Test func oneDayBandHasNoGraphiteEnd() {
        let calendar = F.calendar()
        let day = F.date(2026, 12, 9)
        let nextDay = F.date(2026, 12, 10)
        let model = MonthGridModel(
            grid: CalendarGrid.month(containing: day, calendar: calendar), today: F.now,
            selection: DateInterval(start: day, end: nextDay), selectionEnds: false)
        #expect(model.position(of: day) == .inRange)
        #expect(!model.isSelectionEnd(day))
        #expect(model.position(of: nextDay) == nil)
        #expect(model.accessibilityLabel(for: day) == "Wednesday, December 9, in range")

        let picker = DatePickerState(mode: .date, value: day, now: F.now, calendar: calendar).gridModel
        #expect(picker.position(of: day) == .selected)
        #expect(picker.isSelectionEnd(day))
        #expect(picker.accessibilityLabel(for: day) == "Wednesday, December 9, selected")
    }

    @MainActor @Test(arguments: [ColorScheme.light, .dark], [false, true])
    func weekdayInitialsMeetTextContrastOnPickerSurface(scheme: ColorScheme, increaseContrast: Bool) throws {
        let grid = CalendarGrid.month(containing: F.now, calendar: F.calendar())
        let top = DatePickerLayout.headerHeight + DatePickerLayout.gap
        let rects = (0..<DatePickerLayout.columns).map { column in
            CGRect(
                x: CGFloat(column) * DatePickerLayout.cellWidth, y: top,
                width: DatePickerLayout.cellWidth, height: DatePickerLayout.weekdayHeight)
        }
        let ratios = try renderedTextContrast(in: rects, grid: grid, scheme: scheme, increaseContrast: increaseContrast)
        for (column, ratio) in ratios.enumerated() {
            #expect(ratio >= 4.5, "Weekday \(column) rendered at \(ratio):1")
        }
    }

    @MainActor @Test(arguments: [ColorScheme.light, .dark], [false, true])
    func adjacentMonthNumbersMeetTextContrastOnPickerSurface(scheme: ColorScheme, increaseContrast: Bool) throws {
        let grid = CalendarGrid.month(containing: F.now, calendar: F.calendar())
        let first = try #require(grid.days.first)
        let last = try #require(grid.days.last)
        try #require(!first.isInPeriod && !last.isInPeriod)
        let top = DatePickerLayout.headerHeight + DatePickerLayout.gap + DatePickerLayout.weekdayHeight
        let indices = [0, grid.days.count - 1]
        let rects = indices.map { index in
            CGRect(
                x: CGFloat(index % DatePickerLayout.columns) * DatePickerLayout.cellWidth,
                y: top + CGFloat(index / DatePickerLayout.columns) * DatePickerLayout.cellHeight,
                width: DatePickerLayout.cellWidth, height: DatePickerLayout.cellHeight)
        }
        let ratios = try renderedTextContrast(in: rects, grid: grid, scheme: scheme, increaseContrast: increaseContrast)
        for (index, ratio) in zip(indices, ratios) {
            #expect(ratio >= 4.5, "Adjacent-month day \(grid.days[index].dayNumber) rendered at \(ratio):1")
        }
    }

    @MainActor @Test(arguments: [ColorScheme.light, .dark], [false, true])
    func pendingPreviewStaysLegibleWhileDimmed(scheme: ColorScheme, increaseContrast: Bool) throws {
        let background = surfaceRGB(scheme: scheme, increaseContrast: increaseContrast)
        let scale: CGFloat = 4
        var state = DatePickerState(mode: .date, value: F.now, now: F.now, calendar: F.calendar())
        state.increaseContrast = increaseContrast
        state.reduceMotion = true
        state.type("tomorrow", at: F.at(0))
        let preview = "Tomorrow, Tue, Dec 8"
        try #require(state.preview == .resolved(preview))

        func contrast(of draft: DatePickerState) throws -> Double {
            let renderer = ImageRenderer(
                content: DatePickerContent(
                    state: .constant(draft), type: { _ in }, close: { _ in }, monthChanged: {},
                    postAnnouncement: { _ in }
                ).environment(\.colorScheme, scheme))
            renderer.scale = scale
            let image = try #require(renderer.cgImage)
            let top = DatePickerLayout.inset + DatePickerLayout.typedLineHeight + DatePickerLayout.gap
            let rect = CGRect(
                x: DatePickerLayout.inset, y: top, width: DatePickerLayout.width - DatePickerLayout.inset * 2,
                height: DatePickerLayout.previewHeight)
            let crop = try #require(image.cropping(to: rect.applying(CGAffineTransform(scaleX: scale, y: scale))))
            return try textContrast(in: crop, background: background, scheme: scheme)
        }

        let resolvedRatio = try contrast(of: state)
        state.type("tomorrow at", at: F.at(0))
        try #require(state.preview == .pending(lastResolved: preview))
        let pendingRatio = try contrast(of: state)
        #expect(pendingRatio >= 4.5, "Pending preview rendered at \(pendingRatio):1")
        #expect(pendingRatio < resolvedRatio, "Pending text must be dimmer than the resolved preview")
    }

    @MainActor private func renderedTextContrast(
        in rects: [CGRect], grid: CalendarGrid, scheme: ColorScheme, increaseContrast: Bool
    ) throws -> [Double] {
        let rgb = surfaceRGB(scheme: scheme, increaseContrast: increaseContrast)
        let background = PickerColors(highContrast: increaseContrast)(HaloTokens.Color.surface)
        let model = MonthGridModel(grid: grid, today: F.now, increaseContrast: increaseContrast, reduceMotion: true)
        let scale: CGFloat = 4
        let renderer = ImageRenderer(
            content: DatePickerMonthGrid(model: model, select: { _, _ in }, page: { _ in })
                .background(background)
                .environment(\.colorScheme, scheme))
        renderer.scale = scale
        let image = try #require(renderer.cgImage)
        return try rects.map { rect in
            let crop = try #require(image.cropping(to: rect.applying(CGAffineTransform(scaleX: scale, y: scale))))
            return try textContrast(in: crop, background: rgb, scheme: scheme)
        }
    }

    private func surfaceRGB(scheme: ColorScheme, increaseContrast: Bool) -> (Double, Double, Double) {
        let appearance: NSAppearance.Name =
            scheme == .dark
            ? (increaseContrast ? .accessibilityHighContrastDarkAqua : .darkAqua)
            : (increaseContrast ? .accessibilityHighContrastAqua : .aqua)
        let surface = HaloTokens.Color.surface.value(for: appearance)
        return (Double((surface >> 16) & 255), Double((surface >> 8) & 255), Double(surface & 255))
    }

    private func textContrast(
        in crop: CGImage, background: (Double, Double, Double), scheme: ColorScheme
    ) throws -> Double {
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(
            CGContext(
                data: nil, width: crop.width, height: crop.height, bitsPerComponent: 8, bytesPerRow: crop.width * 4,
                space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)

        func linear(_ channel: Double) -> Double {
            let fraction = channel / 255
            return fraction <= 0.04045 ? fraction / 12.92 : pow((fraction + 0.055) / 1.055, 2.4)
        }
        let backgroundLuminance =
            0.2126 * linear(background.0) + 0.7152 * linear(background.1)
            + 0.0722 * linear(background.2)
        var glyphLuminance = backgroundLuminance
        for y in 0..<crop.height {
            for x in 0..<crop.width {
                let index = y * context.bytesPerRow + x * 4
                let luminance =
                    0.2126 * linear(Double(bytes[index])) + 0.7152 * linear(Double(bytes[index + 1]))
                    + 0.0722 * linear(Double(bytes[index + 2]))
                glyphLuminance = scheme == .light ? min(glyphLuminance, luminance) : max(glyphLuminance, luminance)
            }
        }
        return (max(glyphLuminance, backgroundLuminance) + 0.05) / (min(glyphLuminance, backgroundLuminance) + 0.05)
    }

    @Test func contrastStyle() {
        let grid = CalendarGrid.month(containing: F.now, calendar: F.calendar())
        let plain = MonthGridModel(grid: grid, today: F.now)
        #expect(plain.todayRingWidth == 1.5)
        #expect(!plain.strokesFills)
        let contrast = MonthGridModel(grid: grid, today: F.now, increaseContrast: true)
        #expect(contrast.todayRingWidth == 2)
        #expect(contrast.strokesFills)
    }

    @MainActor @Test(arguments: [ColorScheme.light, .dark], [false, true])
    func todayRingSurvivesSingleSelectionAndRangeEnds(scheme: ColorScheme, increaseContrast: Bool) throws {
        let calendar = F.calendar()
        let day = F.date(2026, 12, 7)
        let grid = CalendarGrid.month(containing: day, calendar: calendar)
        let index = try #require(grid.days.firstIndex { $0.date == day })
        let x = (CGFloat(index % 7) + 0.5) * DatePickerLayout.cellWidth
        let cellTop =
            DatePickerLayout.headerHeight + DatePickerLayout.gap + DatePickerLayout.weekdayHeight
            + CGFloat(index / 7) * DatePickerLayout.cellHeight
        let scale: CGFloat = 4

        func render(today: Date, selection: DateInterval?) throws -> CGImage {
            let model = MonthGridModel(
                grid: grid, today: today, selection: selection, increaseContrast: increaseContrast, reduceMotion: true)
            let renderer = ImageRenderer(
                content: DatePickerMonthGrid(model: model, select: { _, _ in }, page: { _ in })
                    .environment(\.colorScheme, scheme))
            renderer.scale = scale
            return try #require(renderer.cgImage)
        }

        func sample(_ image: CGImage, at offset: CGFloat) throws -> [UInt8] {
            let sample = try #require(
                image.cropping(to: CGRect(x: x * scale, y: (cellTop + offset) * scale, width: 1, height: 1)))
            let pixel = try #require(
                CGContext(
                    data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            pixel.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            let bytes = try #require(pixel.data).assumingMemoryBound(to: UInt8.self)
            return Array(UnsafeBufferPointer(start: bytes, count: 4))
        }

        let unselected = try render(today: day, selection: nil)
        let unselectedRing = try sample(unselected, at: 2.25)
        #expect(unselectedRing[3] == 255)
        #expect(try sample(unselected, at: 4.25)[3] == 0)

        let next = F.date(2026, 12, 8)
        let selections = [
            DateInterval(start: day, end: next),
            DateInterval(start: day, end: F.date(2026, 12, 11)),
            DateInterval(start: F.date(2026, 12, 5), end: next),
        ]
        for selection in selections {
            let ordinarySelection = try render(today: next, selection: selection)
            let selectedToday = try render(today: day, selection: selection)
            let fill = try sample(ordinarySelection, at: 4.25)
            #expect(fill[3] == 255)
            let ring = try sample(selectedToday, at: 4.25)
            #expect(ring[0] > fill[0], "Today's ring must remain visible against the graphite fill")
            let nearInnerEdge = try sample(selectedToday, at: 5.75)
            #expect(nearInnerEdge == (increaseContrast ? ring : fill))
            #expect(try sample(selectedToday, at: 6.25) == fill)
        }
    }

    @MainActor @Test(arguments: [ColorScheme.light, .dark], [false, true])
    func explicitContrastReachesThePickerFooter(scheme: ColorScheme, invalidTime: Bool) throws {
        func render(increaseContrast: Bool) throws -> CGImage {
            var state = DatePickerState(mode: .dateAndTime, value: F.now, now: F.now, calendar: F.calendar())
            state.reduceMotion = true
            state.increaseContrast = increaseContrast
            if invalidTime {
                state.timeText = "invalid"
                state.commitTimeText()
                try #require(state.timeError != nil)
            } else {
                state.type("not a date", at: F.at(0))
                state.settle(at: F.at(1))
                try #require(state.preview == .unreadable(state.unreadableMessage))
            }
            let renderer = ImageRenderer(
                content: DatePickerContent(
                    state: .constant(state), type: { _ in }, close: { _ in }, monthChanged: {},
                    postAnnouncement: { _ in }
                ).environment(\.colorScheme, scheme))
            renderer.scale = 2
            return try #require(renderer.cgImage)
        }

        func footerPixels(_ image: CGImage) throws -> Data {
            let height = Int(DatePickerLayout.footerHeight * 2)
            let top = image.height - Int(DatePickerLayout.inset * 2) - height
            let footer = try #require(image.cropping(to: CGRect(x: 0, y: top, width: image.width, height: height)))
            let context = try #require(
                CGContext(
                    data: nil, width: footer.width, height: height, bitsPerComponent: 8, bytesPerRow: footer.width * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(footer, in: CGRect(x: 0, y: 0, width: footer.width, height: height))
            return Data(bytes: try #require(context.data), count: context.bytesPerRow * height)
        }

        let standard = try footerPixels(render(increaseContrast: false))
        let increased = try footerPixels(render(increaseContrast: true))
        #expect(standard != increased, "The Cancel outline must respond to the picker's explicit contrast flag")
    }

    /// NO TRUNCATION (D12): in a container narrower than "Thu, Dec 4, 2025, 11:30 AM PST" the field wraps to a
    /// second line and grows past its 28 pt minimum, rather than cutting its words.
    @MainActor @Test func narrowFieldWrapsToTwoLines() throws {
        let value = F.date(2025, 12, 4, 11, 30, in: "America/Los_Angeles")
        let context = DatePickerContext.fixed(now: F.now, calendar: F.calendar())
        let words = DateEntryFormat.text(
            value, hasTime: true, timeZone: F.losAngeles, calendar: F.calendar(), now: F.now)
        #expect(words == "Thu, Dec 4, 2025, 11:30 AM PST")

        func height(width: CGFloat?) throws -> CGFloat {
            let field = DateField("Start", selection: .constant(value), timeZone: F.losAngeles, context: context)
                .frame(width: width)
                .fixedSize(horizontal: width == nil, vertical: true)
            let renderer = ImageRenderer(content: field)
            renderer.scale = 1
            return CGFloat(try #require(renderer.cgImage).height)
        }

        let wide = try height(width: nil)
        let narrow = try height(width: 150)
        #expect(wide == DatePickerLayout.fieldMinHeight)
        #expect(narrow > DatePickerLayout.fieldMinHeight)
        #expect(narrow >= HaloTokens.Typography.body.lineHeight * 2)
    }

    /// Alone in a settings row the time field is one line tall, so the row's label stands beside it, not above.
    @MainActor @Test func aFieldInASettingsRowKeepsNoEmptyLine() {
        let field = NSHostingView(rootView: WallClockTimeField("Day starts at", minutes: .constant(480)))
        #expect(field.fittingSize.height == DatePickerLayout.timeRowHeight)
    }

    /// The row's label and the time share one baseline: the ink of both starts and ends on the same rows.
    @MainActor @Test func aSettingsRowsLabelStandsOnTheTimesBaseline() throws {
        let row = HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text("8:00").haloTextStyle(HaloTokens.Typography.body).foregroundStyle(.black).frame(width: 60)
            WallClockTimeField("Day starts at", minutes: .constant(480)).fixedSize()
        }
        .padding(8).background(.white)
        let host = NSHostingView(rootView: row)
        host.appearance = NSAppearance(named: .aqua)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / host.bounds.width
        func inkRows(_ x: ClosedRange<CGFloat>, _ y: ClosedRange<CGFloat>) -> (first: Int, last: Int) {
            let rows = (Int(y.lowerBound * scale)...Int(y.upperBound * scale)).filter { y in
                (Int(x.lowerBound * scale)...Int(x.upperBound * scale)).contains { x in
                    (rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.brightnessComponent ?? 1) < 0.5
                }
            }
            return (rows.first ?? 0, rows.last ?? 0)
        }
        let height = host.bounds.height
        let label = inkRows(10...66, 0...height - 1)
        // Inside the field's border.
        let time = inkRows(74...158, height / 2 - 9...height / 2 + 9)
        #expect(label.last > 0 && abs(label.last - time.last) <= 2, "label \(label), time \(time), scale \(scale)")
    }
}
