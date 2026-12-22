import CoreGraphics
import HaloUI
import Testing

@Suite struct NotchLayoutTests {
    private let metrics = NotchMetrics.thisMac

    /// D2's table at this Mac: wall to wall and depth per state.
    private var table: [(name: String, state: NotchShapeState, width: CGFloat, depth: CGFloat)] {
        [
            ("aware", .aware(notice: false), 207, 34),
            ("awareNotice", .aware(notice: true), 267, 32),
            ("compactCapture", .compactCapture(hovered: false), 299, 32),
            ("compactCaptureHovered", .compactCapture(hovered: true), 299, 40),
            ("compactNotice", .compactNotice(hovered: false), 267, 32),
            ("compactNoticeHovered", .compactNotice(hovered: true), 279, 34),
            ("notice320", .notice(width: 320), 320, 90),
            ("notice400", .notice(width: 400), 400, 90),
            ("dial", .dial(withText: true), 320, 172),
            ("shortDial", .shortDial, 320, 106),
            ("capturingDial", .capturingDial, 320, 106),
            ("hub3", .hub(rows: 3), 320, 264),
            ("hub3WithoutWords", .hub(rows: 3, withText: false), 320, 198),
            ("meeting", .meeting, 331, 32),
            ("meetingSettled", .meetingSettled, 235, 32),
            ("meetingCapture", .meetingCapture(hovered: false), 331, 32),
            ("meetingCaptureHovered", .meetingCapture(hovered: true), 331, 40),
        ]
    }

    @Test func sizesAtThisMac() {
        for row in table {
            let shape = NotchLayout.target(row.state, metrics: metrics)
            #expect(shape.wallToWall == row.width, "\(row.name) width \(shape.wallToWall)")
            #expect(shape.d == row.depth, "\(row.name) depth \(shape.d)")
        }
    }

    @Test func earsAndCorners() {
        for row in table {
            let shape = NotchLayout.target(row.state, metrics: metrics)
            #expect(shape.e == 5, "\(row.name)")
            #expect(shape.r == (row.state.isExpanded ? 12 : 10), "\(row.name)")
        }
    }

    @Test func restIsTheHousing() {
        let shape = NotchLayout.target(.rest, metrics: metrics)
        #expect(shape.w == 93.5)
        #expect(shape.d == 32)
        #expect(NotchLayout.extent(.rest, metrics: metrics) == 0)
        #expect(NotchLayout.coveredBands(.rest, gapL: 0, gapR: 0, metrics: metrics).isEmpty)
    }

    @Test func coverageAtMeasuredGaps() {
        let expected: [(NotchShapeState, [CGFloat])] = [
            (.aware(notice: false), [16, 0, 0]),
            (.compactCapture(hovered: false), [62, 37, 13]),
            (.compactCapture(hovered: true), [62, 37, 13]),
            (.compactNotice(hovered: false), [46, 21, 0]),
            (.compactNotice(hovered: true), [52, 27, 3]),
            (.aware(notice: true), [46, 21, 0]),
            (.notice(width: 320), [72.5, 47.5, 23.5]),
            (.notice(width: 400), [112.5, 87.5, 63.5]),
            (.dial(withText: true), [72.5, 47.5, 23.5]),
            (.shortDial, [72.5, 47.5, 23.5]),
            (.capturingDial, [72.5, 47.5, 23.5]),
            (.hub(rows: 3), [72.5, 47.5, 23.5]),
            (.meeting, [78, 53, 29]),
            (.meetingSettled, [30, 5, 0]),
            (.meetingCapture(hovered: false), [78, 53, 29]),
            (.meetingCapture(hovered: true), [78, 53, 29]),
            (.rest, [0, 0, 0]),
        ]
        for (state, covers) in expected {
            let got = [0, 25, 49].map { NotchLayout.coverage(state, gap: $0, metrics: metrics) }
            #expect(got == covers, "\(state) covers \(got)")
        }
    }

    @Test func coveredBandsOnlyInCompactStates() {
        let bands = NotchLayout.coveredBands(
            .compactCapture(hovered: false), gapL: 0, gapR: 25, metrics: metrics)
        let expected = [
            CGRect(x: -154.5, y: 0, width: 62, height: 34), CGRect(x: 117.5, y: 0, width: 37, height: 34),
        ]
        #expect(bands == expected)
        #expect(NotchLayout.coveredBands(.aware(notice: false), gapL: 49, gapR: 49, metrics: metrics).isEmpty)
        #expect(NotchLayout.coveredBands(.dial(withText: true), gapL: 0, gapR: 0, metrics: metrics).isEmpty)
        #expect(NotchLayout.coveredBands(.notice(width: 320), gapL: 0, gapR: 0, metrics: metrics).isEmpty)
    }

    /// D1, D2: the full meeting form reaches 78 pt past each side of the housing, the settled dot 30, and neither is
    /// expanded, so both get covered bands and click-through.
    @Test func meetingShapesReachPastTheHousing() {
        #expect(NotchLayout.extent(.meeting, metrics: metrics) == 78)
        #expect(NotchLayout.extent(.meetingSettled, metrics: metrics) == 30)
        #expect(NotchLayout.extent(.meetingCapture(hovered: false), metrics: metrics) == 78)
        #expect(NotchLayout.extent(.meetingCapture(hovered: true), metrics: metrics) == 78)
        for state in [NotchShapeState.meeting, .meetingSettled, .meetingCapture(hovered: false)] {
            #expect(!state.isExpanded, "\(state)")
            let shape = NotchLayout.target(state, metrics: metrics)
            #expect(shape.w + shape.e < NotchLayout.sideLimit(metrics: metrics), "\(state) within the side limit")
            #expect(NotchLayout.coveredBands(state, gapL: 0, gapR: 0, metrics: metrics).count == 2, "\(state)")
        }
        // The command wing a voice command uses is the meeting width, so a command inside a meeting fits.
        #expect(
            NotchLayout.target(.compactCapture(hovered: false, command: true), metrics: metrics)
                == NotchLayout.target(.meetingCapture(hovered: false), metrics: metrics))
    }

    @Test func noticeWidth() {
        #expect(NotchLayout.noticeWidth(title: 120, detail: 200) == 320)
        #expect(NotchLayout.noticeWidth(title: 229.5, detail: 100) == 322)
        #expect(NotchLayout.noticeWidth(title: 400, detail: 0) == 400)
    }

    @Test func shelfRows() {
        #expect(NotchLayout.shelfRows(metrics: metrics) == 3)
        let air = NotchMetrics(
            fixture: .init(
                size: CGSize(width: 1470, height: 956), leftAuxWidth: 657, rightAuxWidth: 657, h: 32, m: 34))
        #expect(NotchLayout.shelfRows(metrics: air) == 2)
        let hub = NotchLayout.target(.hub(rows: NotchLayout.shelfRows(metrics: air)), metrics: air)
        #expect(hub.d <= air.dcap)
    }

    @Test func noShapeExceedsTheLimits() {
        let states = table.map(\.state) + [.hub(rows: 9), .notice(width: 900)]
        for state in states {
            let shape = NotchLayout.target(state, metrics: metrics)
            #expect(shape.d <= metrics.dcap, "\(state)")
            #expect(shape.w + shape.e <= NotchLayout.sideLimit(metrics: metrics), "\(state)")
        }
    }

    /// N 185 between auxiliary areas 100 and 101 pt wide: the side limit is 92.5 + 100 − 8 = 184.5 pt, so a
    /// 400 pt notice (w + e = 205) must be pulled in.
    @Test func narrowAuxiliaryAreasClampTheWidth() {
        let narrow = NotchMetrics(
            fixture: .init(size: CGSize(width: 386, height: 1117), leftAuxWidth: 100, rightAuxWidth: 101, h: 32, m: 34))
        #expect(narrow.n == 185)
        #expect(NotchLayout.sideLimit(metrics: narrow) == 184.5)
        let shape = NotchLayout.target(.notice(width: 400), metrics: narrow)
        #expect(shape.w + shape.e == 184.5)
        #expect(shape.w == 179.5)
    }

    @Test func slotTable() {
        #expect(NotchLayout.slotX == [0, 48, 80, 112, 152, 184, 236, 268])
        #expect(NotchLayout.contentWidth == 296)
        #expect(NotchLayout.slotX.last.map { $0 + 28 } == NotchLayout.contentWidth)
    }
}
