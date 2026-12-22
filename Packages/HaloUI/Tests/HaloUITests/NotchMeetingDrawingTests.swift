import SwiftUI
import Testing

@testable import HaloUI

/// What the island draws for an open meeting, in pixels (add-notch-meetings D1): the dot is gold only while the
/// meeting records, and a paused meeting's mark carries the pause badge.
@Suite @MainActor struct NotchMeetingDrawingTests {
    private let metrics = NotchMetrics.thisMac

    /// The full form. Reduce Motion draws the still mark; the moving one is an AppKit view, for which the renderer
    /// draws a placeholder.
    private func full(paused: Bool, reduceMotion: Bool = true) -> NotchContentState {
        let bar: MeetingBarState = paused ? .paused(elapsed: 60) : .recording(elapsed: 60, level: -24)
        let model = FloatingBarReducer.meeting(.hidden, bar, reduceMotion: reduceMotion)
        var state = NotchContentState(metrics: metrics, shape: .meeting, leading: .live(model))
        state.meetingDot = paused ? .paused : .recording
        return state
    }

    private func settled(paused: Bool) -> NotchContentState {
        var state = NotchContentState(metrics: metrics, shape: .meetingSettled)
        state.meetingDot = paused ? .paused : .recording
        return state
    }

    /// The sRGB values the content draws in `rect`, a panel rect in points, at 2x over the island's black.
    private func pixels(_ state: NotchContentState, in rect: CGRect) throws -> [UInt32] {
        let renderer = ImageRenderer(
            content: NotchContentView(state: state).background(HaloTokens.Color.islandHull.color)
                .environment(\.colorScheme, .dark))
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        let area = rect.applying(CGAffineTransform(scaleX: 2, y: 2)).integral
        let crop = try #require(image.cropping(to: area))
        let context = try #require(
            CGContext(
                data: nil, width: crop.width, height: crop.height, bitsPerComponent: 8, bytesPerRow: crop.width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return (0..<crop.width * crop.height).map {
            UInt32(bytes[$0 * 4]) << 16 | UInt32(bytes[$0 * 4 + 1]) << 8 | UInt32(bytes[$0 * 4 + 2])
        }
    }

    private func dotPixels(_ state: NotchContentState) throws -> [UInt32] {
        let frame = try #require(state.meetingDotFrame)
        return try pixels(state, in: frame.offsetBy(dx: state.panelSize.width / 2, dy: 0))
    }

    /// How many pixels are `token`'s dark color, one step of rounding apart at most.
    private func count(_ token: ColorToken, in pixels: [UInt32]) -> Int {
        func near(_ a: UInt32, _ b: UInt32) -> Bool {
            [16, 8, 0].allSatisfy { abs(Int(a >> $0 & 0xff) - Int(b >> $0 & 0xff)) <= 1 }
        }
        return pixels.count { near($0, token.dark) }
    }

    /// Red over blue: gold is warm, the neutral inks are not.
    private func warmth(_ pixels: [UInt32]) -> Int {
        pixels.map { Int($0 >> 16 & 0xff) - Int($0 & 0xff) }.max() ?? 0
    }

    @Test func theDotIsGoldWhileRecording() throws {
        for state in [full(paused: false), settled(paused: false)] {
            let dot = try dotPixels(state)
            // An 8 pt circle at 2x fills about 200 of its 256 pixels.
            #expect(count(HaloTokens.Color.goldInk, in: dot) > 150, "\(state.shape)")
        }
    }

    @Test func aPausedMeetingsDotIsInk3AndNeverGold() throws {
        let beside = try dotPixels(full(paused: true))
        #expect(count(HaloTokens.Color.ink3, in: beside) > 150)
        #expect(warmth(beside) <= 4)

        // Settled, it is the pause symbol: two ink-3 bars with a gap between them, where a dot is filled.
        let state = settled(paused: true)
        let alone = try dotPixels(state)
        #expect(count(HaloTokens.Color.ink3, in: alone) > 40)
        #expect(warmth(alone) <= 4)
        let frame = try #require(state.meetingDotFrame)
        let middle = CGRect(
            x: state.panelSize.width / 2 + frame.midX - 0.25, y: frame.midY - 0.25, width: 0.5, height: 0.5)
        #expect(count(HaloTokens.Color.ink3, in: try pixels(state, in: middle)) == 0)
    }

    @Test func aPausedMeetingsMarkCarriesThePauseBadge() throws {
        // The badge's circle in the 28 pt mark's bottom trailing corner, 1 pt in from both edges. The moving mark,
        // because the still glyph has pause bars of its own in that corner.
        let side: CGFloat = HaloTokens.Island.badge + 3
        let markCenter = metrics.n / 2 + NotchContentState.wingGap + 9
        func badge(_ state: NotchContentState) throws -> [UInt32] {
            let corner = CGPoint(x: state.panelSize.width / 2 - markCenter + 14, y: metrics.h / 2 + 14)
            return try pixels(
                state, in: CGRect(x: corner.x - 1 - side, y: corner.y - 1 - side, width: side, height: side))
        }
        let paused = try badge(full(paused: true, reduceMotion: false))
        #expect(count(HaloTokens.Color.ink2, in: paused) > 60)
        #expect(count(HaloTokens.Color.goldInk, in: paused) == 0)
        let recording = try badge(full(paused: false, reduceMotion: false))
        #expect(count(HaloTokens.Color.ink2, in: recording) == 0)
    }
}
