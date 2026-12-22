import AppKit
import SwiftUI
import Testing

@testable import HaloUI

/// The page's return to a long line while the other side replies, with a clock the test moves. In the reader's suite,
/// because it sets the process-wide motion switch.
extension MeetingReplayReaderTests {
    @MainActor private final class ReturnPage {
        let clock = Clock()
        let reader: MeetingReplayReader
        let window: NSWindow
        let host: NSHostingView<AnyView>
        var position = 0.0

        init(_ segments: [MeetingSegmentInput], height: CGFloat) {
            let clock = clock
            reader = MeetingReplayReader(now: { clock.now }, mouseIsDown: { false })
            reader.setLines(segments.map { line($0.id, $0.startMilliseconds, $0.endMilliseconds) })
            host = NSHostingView(
                rootView: AnyView(
                    MeetingView(state: state(segments), actions: MeetingViewActions(), replay: reader)
                        .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: 90) }))
            window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 800, height: height), styleMask: [.titled, .resizable],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            reader.update(isAvailable: true, isEngaged: true, isPlaying: true, rate: 1, seeks: 0)
        }

        func frame(_ step: Double, audio: Double? = nil) async {
            clock.now += step
            position += audio ?? step
            reader.advance(to: position)
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    private static func spoken(_ index: Int, _ start: Int, _ end: Int, _ words: Int) -> MeetingSegmentInput {
        MeetingSegmentInput(
            id: "s\(index)", speaker: index == 6 ? .others : .me, startMilliseconds: start, endMilliseconds: end,
            text: "Line \(index) "
                + (0..<words).map { ["we", "ship", "Monday", "together"][$0 % 4] }
                .joined(separator: " "), isFinal: true)
    }

    /// One side speaks for a minute and the other replies now and then. Under Reduce Motion the page comes back to the
    /// long line at once, and nobody touches it, so following lasts.
    @Test func aReturnToALongLineIsNotThePersons() async throws {
        PlayerMotion.override = true
        defer { PlayerMotion.override = nil }
        var stopped: [String] = []
        for height in [500.0, 600, 700] {
            var segments = (0..<6).map { Self.spoken($0, $0 * 1_000, $0 * 1_000 + 900, 5) }
            segments.append(Self.spoken(6, 6_000, 66_000, 300))
            for start in stride(from: 8_000, to: 64_000, by: 4_000) {
                segments.append(Self.spoken(segments.count, start, start + 700, 2))
            }
            let page = ReturnPage(segments, height: height)
            defer { page.window.close() }
            let length = (segments[6].text as NSString).length
            page.reader.highlight = { id, seconds in
                guard id == "s6" else { return nil }
                let at = min(max(Int((seconds - 6) / 60 * Double(length)), 1), length)
                return ReadingHighlight(
                    playedUpperBound: at, current: NSRange(location: at - 1, length: 1), currentMilliseconds: 100)
            }
            for _ in 0..<10 { await page.frame(0.05, audio: 0) }
            page.position = 5.9
            page.reader.update(isAvailable: true, isEngaged: true, isPlaying: true, rate: 1, seeks: 1)
            while page.position < 40, page.reader.isFollowing { await page.frame(0.1) }
            if !page.reader.isFollowing { stopped.append("height \(Int(height)) at \(Int(page.position)) s") }
        }
        #expect(stopped.isEmpty)
    }
}
