import AppKit
import HaloCore
import Observation
import SwiftUI
import Testing

@testable import Halo
@testable import HaloUI

/// The chapter strip in the library window (add-meeting-replay D8, the chapter audit of 2026-12-20): chapters that
/// come or go, as a summary written, undone or redacted brings them, never move the line under the reader.
@MainActor @Suite(.serialized) struct MeetingChapterWindowTests {
    private static let count = 300

    private static let input = MeetingViewInput(
        id: "m", title: "Weekly sync", startedAt: Date(timeIntervalSince1970: 1_796_652_120),
        durationMilliseconds: count * 2_000, language: .init(id: "en", name: "English"), phase: .done,
        segments: (0..<count).map { index in
            MeetingSegmentInput(
                id: "s\(index)", speaker: index.isMultiple(of: 2) ? .me : .others,
                startMilliseconds: index * 2_000, endMilliseconds: index * 2_000 + 1_800,
                text: "Segment \(index) with a few more words to wrap", isFinal: true)
        })

    private static let chapters = (0..<6).map { index in
        MeetingChapter(
            startMilliseconds: index * 100_000, endMilliseconds: (index + 1) * 100_000, title: "Part \(index + 1)",
            source: .topic)
    }

    private static func window(cited: String?) async throws -> (NSWindow, MeetingPlaybackController) {
        let playback = MeetingPlaybackController.fixture(input)
        var state = LibraryFixtures.shipped(.section(.meetings))
        state.path = [.item(.meeting, input.id)]
        let window = LibraryFixtures.window(
            state,
            ownerView: LibraryOwnerViews.fixed(
                DictationsFixtures.state(.list), meeting: .make(input), cited: cited, playback: playback))
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(800))
        return (window, playback)
    }

    /// Whether the page is offered the strip's room: the final pass finishing while the page is open.
    @MainActor @Observable final class RoomOffer {
        var offered = false
    }

    /// The meeting page, offered the room when `offer` says so, as `MeetingItemRoot` offers it when the meeting's
    /// phase turns done.
    struct OfferedColumn: View {
        let state: MeetingViewState
        let playback: MeetingPlaybackController
        let offer: RoomOffer

        var body: some View {
            MeetingItemColumn(
                state: state, actions: MeetingViewActions(), playback: playback, chapterRoom: offer.offered)
        }
    }

    private static func window(offer: RoomOffer) async throws -> (NSWindow, MeetingPlaybackController) {
        let playback = MeetingPlaybackController.fixture(input)
        var state = LibraryFixtures.shipped(.section(.meetings))
        state.path = [.item(.meeting, input.id)]
        let meeting = MeetingViewState.make(input)
        let window = LibraryFixtures.window(
            state,
            ownerView: { ref in
                guard case .item(.meeting, _) = ref else { return nil }
                return AnyView(OfferedColumn(state: meeting, playback: playback, offer: offer))
            })
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(800))
        return (window, playback)
    }

    /// The meeting page's scroll view: the one around its lines, not the sidebar's.
    private static func page(in window: NSWindow) throws -> NSScrollView {
        let line = try #require(all(ReadingTextView.self, in: window.contentView).first)
        return try #require(line.enclosingScrollView)
    }

    private static func all<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
        guard let view else { return [] }
        return ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }

    /// Where a line stands in the window, or nil when it is not built.
    private static func place(_ index: Int, in window: NSWindow) -> CGFloat? {
        all(ReadingTextView.self, in: window.contentView)
            .first { $0.string.hasPrefix("Segment \(index) ") && !$0.isHiddenOrHasHiddenAncestor }
            .map { $0.convert($0.bounds, to: nil).minY }
    }

    /// The first line fully in view, below the strip's room.
    private static func reading(in window: NSWindow) throws -> Int {
        let scroll = try #require(all(NSScrollView.self, in: window.contentView).first { $0.documentView != nil })
        let shown = scroll.convert(scroll.contentView.frame, to: nil)
        let lines = all(ReadingTextView.self, in: window.contentView).filter { !$0.isHiddenOrHasHiddenAncestor }
        let index = lines.compactMap { line -> (Int, CGFloat)? in
            let frame = line.convert(line.bounds, to: nil)
            guard frame.maxY < shown.maxY - 80, frame.minY > shown.minY + 80,
                let number = Int(line.string.split(separator: " ")[1])
            else { return nil }
            return (number, frame.minY)
        }.max { $0.1 < $1.1 }?.0
        return try #require(index)
    }

    private static func settle(_ window: NSWindow) async throws {
        try await Task.sleep(for: .milliseconds(400))
        window.contentView?.layoutSubtreeIfNeeded()
    }

    /// Opened at a cited line (the page goes there before the audio is ready), or scrolled by the person: chapters
    /// coming, changing and going leave the line where it is.
    @Test(arguments: [nil, "s120"]) func chaptersComingAndGoingMoveNoLine(_ cited: String?) async throws {
        let (window, playback) = try await Self.window(cited: cited)
        defer { window.close() }
        if cited == nil {
            let scroll = try #require(
                Self.all(NSScrollView.self, in: window.contentView).first { $0.documentView != nil })
            scroll.contentView.scroll(to: NSPoint(x: 0, y: 3_000))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        try await Self.settle(window)
        let line = try Self.reading(in: window)
        let before = try #require(Self.place(line, in: window))
        let owner = MeetingPlaybackController.fixtureOwner
        for (step, chapters) in [Self.chapters, Array(Self.chapters.prefix(2)), [], Self.chapters].enumerated() {
            playback.setChapters(chapters, marks: [], owner: owner)
            try await Self.settle(window)
            #expect(playback.shownChapters.count == chapters.count, "step \(step)")
            let after = try #require(Self.place(line, in: window), "step \(step)")
            #expect(abs(after - before) < 1, "step \(step): line \(line) moved from \(before) to \(after)")
        }
    }

    /// The final pass finishes while the page is open, under the window's toolbar: the room comes as a margin below
    /// the toolbar's. Read mid-call, the line under the reader stays; at the page's top, the header and every line
    /// move down by the room, once. The chapters that come after it move nothing.
    @Test(arguments: [false, true]) func theRoomAtTheFinishMovesNoLine(_ atTop: Bool) async throws {
        let offer = RoomOffer()
        let (window, playback) = try await Self.window(offer: offer)
        defer { window.close() }
        let scroll = try Self.page(in: window)
        if !atTop {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: 3_000))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        try await Self.settle(window)
        let inset = scroll.contentInsets.top
        let line = try Self.reading(in: window)
        let before = try #require(Self.place(line, in: window))
        offer.offered = true
        try await Self.settle(window)
        let room = MeetingChapterTitleStrip.height
        #expect(
            abs(scroll.contentInsets.top - inset - room) < 1,
            "the top margin went from \(inset) to \(scroll.contentInsets.top)")
        let after = try #require(Self.place(line, in: window))
        // The window's coordinates run up: a line that moves down has a smaller y.
        let expected = atTop ? before - room : before
        #expect(abs(after - expected) < 1, "at the top \(atTop): line \(line) went from \(before) to \(after)")
        playback.setChapters(Self.chapters, marks: [], owner: MeetingPlaybackController.fixtureOwner)
        try await Self.settle(window)
        #expect(playback.shownChapters.count == Self.chapters.count)
        let withChapters = try #require(Self.place(line, in: window))
        #expect(abs(withChapters - after) < 1, "the chapters moved line \(line) from \(after) to \(withChapters)")
    }
}
