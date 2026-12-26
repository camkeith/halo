import AppKit
import HaloCore
import SwiftUI
import Testing

@testable import HaloUI

/// The live captions card's words, size and place (add-notch-meetings D13).
@Suite struct MeetingCaptionsTests {
    private typealias State = MeetingCaptionsState
    private typealias Frame = MeetingCaptionsFrame

    private static func tail(me: String? = nil, others: String? = nil) -> MeetingCaptionTail {
        var tail = MeetingCaptionTail()
        if let me { tail.apply(update(me, at: 1_000), of: .me) }
        if let others { tail.apply(update(others, at: 2_000), of: .others) }
        return tail
    }

    private static func update(_ text: String, at start: Int) -> LiveTranscriptUpdate {
        LiveTranscriptUpdate(
            confirmed: [LiveTranscriptSegment(startMilliseconds: start, endMilliseconds: start + 500, text: text)],
            volatile: "", speech: [])
    }

    private static func state(
        _ tail: MeetingCaptionTail, paused: Bool = false, inPerson: Bool = false, needsCallAudio: Bool = false,
        label: String? = nil, support: MeetingLanguageSupport = .live
    ) -> State {
        State.make(
            tail, paused: paused, inPerson: inPerson, needsCallAudio: needsCallAudio, othersLabel: label,
            language: "Japanese", support: support)
    }

    // MARK: Words

    @Test func everyRowNamesItsSpeaker() {
        let both = Self.tail(me: "I agree.", others: "Shall we ship it?")
        #expect(
            Self.state(both).rows == [
                .init(speaker: .me, name: "Me", text: "I agree."),
                .init(speaker: .others, name: "Others", text: "Shall we ship it?"),
            ])
        #expect(Self.state(both, label: "Jon").rows.map(\.name) == ["Me", "Jon"])
        #expect(Self.state(both, label: "").rows.map(\.name) == ["Me", "Others"])
        // One room has one track, named as on its page, and never a call row.
        #expect(Self.state(both, inPerson: true).rows.map(\.name) == ["In the room"])
    }

    @Test func withoutWordsItSaysWhy() {
        let words = Self.tail(me: "I agree.")
        #expect(Self.state(.init()) == State(message: "The next words show here."))
        #expect(Self.state(words, paused: true) == State(message: "Recording paused"))
        #expect(
            Self.state(words, support: .afterMeeting)
                == State(
                    message: "Live captions aren't available in Japanese. "
                        + "Halo writes the transcript when the meeting ends."))
        #expect(Self.state(words, support: .none).message == MeetingViewState.noEngine("Japanese"))
        #expect(Self.state(words, support: .none).rows.isEmpty)
        #expect(Self.state(Self.tail(others: "Echo"), inPerson: true) == State(message: State.waiting))
        // On speakers without the call's own audio no words show, not even earlier ones.
        #expect(Self.state(words, needsCallAudio: true) == State(message: State.needsCallAudio))
        #expect(Self.state(words, paused: true, needsCallAudio: true).message == "Recording paused")
        #expect(
            Self.state(words, needsCallAudio: true, support: .none).message == MeetingViewState.noEngine("Japanese"))
    }

    // MARK: Size

    @MainActor private static func height(_ state: State) -> CGFloat {
        let size = NSHostingView(rootView: MeetingCaptionsView(state: state, hostMaterial: true)).fittingSize
        #expect(size.width == Frame.width + 2 * FloatingBarFrame.shadowMargin)
        return size.height - 2 * FloatingBarFrame.shadowMargin
    }

    @MainActor @Test func aRowIsAtMostTwoLinesHoweverLongItsWords() {
        let padding = 2 * HaloTokens.Spacing.sm
        let name = HaloTokens.Typography.label.lineHeight
        let line = HaloTokens.Typography.readingHuman.lineHeight
        #expect(abs(Self.height(Self.state(Self.tail(me: "Yes."))) - (padding + name + line)) <= 1)
        let long = String(repeating: "budget ", count: 28)
        let two = padding + name + 2 * line
        #expect(abs(Self.height(Self.state(Self.tail(me: long))) - two) <= 1)
        #expect(
            abs(
                Self.height(Self.state(Self.tail(me: long, others: long)))
                    - (two + HaloTokens.Spacing.sm + name + 2 * line)) <= 1)
        // A long name stays on its line.
        let label = String(repeating: "Cameron and Jon ", count: 12)
        #expect(abs(Self.height(Self.state(Self.tail(others: long), label: label)) - two) <= 1)
    }

    /// Of a text longer than two lines the card shows the end, the words said last.
    @MainActor @Test func aLongRowShowsItsLastLines() throws {
        func image(_ text: String) throws -> Data {
            let state = State(rows: [.init(speaker: .me, name: "Me", text: text)])
            let renderer = ImageRenderer(
                content: MeetingCaptionsView(state: state, hostMaterial: true)
                    .background(HaloTokens.Color.ground.color).environment(\.colorScheme, .light))
            let image = try #require(renderer.cgImage)
            return try #require(NSBitmapImageRep(cgImage: image).tiffRepresentation)
        }
        let shown = try image("One\nTwo\nThree\nFour")
        #expect(try image("Six\nTen\nThree\nFour") == shown, "the lines before the last two do not show")
        #expect(try image("One\nTwo\nThree\nNine") != shown, "the last line shows")
        #expect(try image("One\nTwo\nEight\nFour") != shown, "and the one before it")
    }

    // MARK: Place

    @Test func itHangsUnderTheHousing() {
        let metrics = NotchMetrics.thisMac
        let size = CGSize(width: Frame.width, height: 140)
        let frame = Frame.frame(anchor: .notch(metrics), visible: metrics.visibleFrame, size: size)
        #expect(frame.midX == metrics.cx)
        #expect(frame.maxY == metrics.top - metrics.t - 8)
        #expect(frame.size == size)
    }

    @Test func itSitsBelowTheBarWhenItFitsAndAboveItOtherwise() {
        let visible = CGRect(x: 0, y: 80, width: 1_512, height: 860)
        let size = CGSize(width: Frame.width, height: 140)
        let bottom = CGRect(x: 600, y: 92, width: 312, height: 36)
        let above = Frame.frame(anchor: .bar(bottom), visible: visible, size: size)
        #expect(above.minY == bottom.maxY + 8 && above.midX == bottom.midX)
        let top = CGRect(x: 600, y: 890, width: 312, height: 36)
        let below = Frame.frame(anchor: .bar(top), visible: visible, size: size)
        #expect(below.maxY == top.minY - 8 && below.midX == top.midX)
        // A bar near an edge: the card stays on the display.
        let corner = CGRect(x: 4, y: 890, width: 312, height: 36)
        #expect(Frame.frame(anchor: .bar(corner), visible: visible, size: size).minX == visible.minX)
    }

    @Test(arguments: [false, true]) func aDraggedBarTriesAboveBeforeMovingSideways(rightToLeft: Bool) {
        let visible = CGRect(x: -900, y: 40, width: 768, height: 500)
        let bar = CGRect(x: visible.minX + (rightToLeft ? 128 : 400), y: 210, width: 240, height: 40)
        let size = CGSize(width: Frame.width, height: 80)
        let frame = Frame.frame(anchor: .bar(bar), visible: visible, size: size, rightToLeft: rightToLeft)
        #expect(frame.minY == bar.maxY + Frame.gap)
        #expect(frame.midX == bar.midX)
        #expect(visible.contains(frame))
        #expect(!frame.intersects(bar))
        #expect(!frame.intersects(Frame.toastArea(visible: visible, rightToLeft: rightToLeft)))
    }

    @Test(arguments: [false, true]) func aShortDisplayFitsTheCardBesideTheBar(rightToLeft: Bool) {
        let visible = CGRect(x: 130, y: -340, width: 860, height: 195)
        let bar = CGRect(x: visible.minX + (rightToLeft ? 0 : 620), y: -262, width: 240, height: 40)
        let size = CGSize(width: Frame.width, height: 88)
        let frame = Frame.frame(anchor: .bar(bar), visible: visible, size: size, rightToLeft: rightToLeft)
        #expect(visible.contains(frame))
        #expect(!frame.intersects(bar))
        #expect(!frame.intersects(Frame.toastArea(visible: visible, rightToLeft: rightToLeft)))
    }

    /// The card never covers a toast (correction of task 4.5): on every display width, in both directions, for the
    /// bar's own places and with a tall card.
    @Test func itNeverMeetsAToast() {
        for width in stride(from: CGFloat(500), through: 2_600, by: 50) {
            for rightToLeft in [false, true] {
                let visible = CGRect(x: 100, y: 60, width: width, height: 800)
                let toast = Frame.toastArea(visible: visible, rightToLeft: rightToLeft)
                #expect(visible.contains(toast))
                for height in [CGFloat(54), 140] {
                    for bar in [
                        FloatingBarFrame.frame(usable: visible, size: FloatingBarFrame.meetingSize, avoiding: nil),
                        CGRect(x: visible.midX - 156, y: visible.maxY - 48, width: 312, height: 36),
                    ] {
                        let frame = Frame.frame(
                            anchor: .bar(bar), visible: visible, size: CGSize(width: Frame.width, height: height),
                            rightToLeft: rightToLeft)
                        #expect(!frame.intersects(toast), "\(width) \(rightToLeft) \(bar)")
                        #expect(!frame.intersects(bar), "\(width) \(rightToLeft) \(bar)")
                        #expect(visible.contains(frame), "\(width) \(rightToLeft) \(bar)")
                    }
                }
            }
        }
    }

    /// `toastSize` is the largest card `NotificationToast` can draw.
    @MainActor @Test func theToastAreaHoldsTheLargestToast() {
        let long = String(repeating: "word ", count: 80)
        let toast = NotificationToast(
            message: long, detail: long, actionTitle: "Record", onAction: {},
            secondaryAction: .init(title: "Not now") {}, onDismiss: {})
        let height = NSHostingView(rootView: toast.frame(width: Frame.toastSize.width)).fittingSize.height
        #expect(height <= Frame.toastSize.height, "\(height)")
        #expect(height > Frame.toastSize.height - 24, "the area is much larger than any toast")
    }
}
