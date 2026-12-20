import AppKit
import HaloCore
import SwiftUI
import Testing

@testable import HaloUI

/// The meeting player's Chapters list (add-meeting-replay task 3.5).
@Suite @MainActor struct ChapterListViewTests {
    private static let chapters = [
        MeetingChapter(startMilliseconds: 0, endMilliseconds: 256_000, title: "Start", source: .start),
        MeetingChapter(startMilliseconds: 256_000, endMilliseconds: 600_000, title: "Thermal", source: .topic),
        MeetingChapter(startMilliseconds: 600_000, endMilliseconds: 900_000, title: "Budget", source: .topic),
    ]

    @Test func itOpensOnTheCurrentChapterOrTheFirst() {
        #expect(ChapterListState(chapters: Self.chapters, currentID: 256_000).selectedID == 256_000)
        #expect(ChapterListState(chapters: Self.chapters, currentID: nil).selectedID == 0)
        #expect(ChapterListState(chapters: Self.chapters, currentID: 12).selectedID == 0)
        #expect(ChapterListState(chapters: [], currentID: nil).selectedID == nil)
    }

    @Test func arrowsMoveReturnPlaysAndEscapeCloses() {
        var state = ChapterListState(chapters: Self.chapters, currentID: 0)
        #expect(state.handle(.up) == .none)
        #expect(state.selectedID == 0)
        #expect(state.handle(.down) == .none)
        #expect(state.handle(.down) == .none)
        #expect(state.handle(.down) == .none)
        #expect(state.selectedID == 600_000)
        #expect(state.handle(.up) == .none)
        #expect(state.handle(.returnKey) == .play(Self.chapters[1]))
        // Playing leaves the list open and the current chapter is what playback says.
        #expect(state.currentID == 0)
        #expect(state.handle(.escape) == .close)

        var empty = ChapterListState(chapters: [], currentID: nil)
        #expect(empty.handle(.down) == .none)
        #expect(empty.handle(.returnKey) == .none)
        #expect(empty.handle(.escape) == .close)
    }

    @Test func aClickPlaysAndChoosesTheRow() {
        var state = ChapterListState(chapters: Self.chapters, currentID: 0)
        #expect(state.choose(Self.chapters[2]) == .play(Self.chapters[2]))
        #expect(state.selectedID == 600_000)
        let gone = MeetingChapter(startMilliseconds: 5, endMilliseconds: 6, title: "Gone", source: .topic)
        #expect(state.choose(gone) == .none)
    }

    @Test func newChaptersKeepTheChosenRowWhileItIsThere() {
        var state = ChapterListState(chapters: Self.chapters, currentID: 0)
        _ = state.handle(.down)
        state.update(chapters: Self.chapters, currentID: 600_000)
        #expect(state.selectedID == 256_000)
        #expect(state.currentID == 600_000)
        let replaced = [
            MeetingChapter(
                startMilliseconds: 0, endMilliseconds: 300_000, title: "so where were we", source: .firstWords),
            MeetingChapter(startMilliseconds: 300_000, endMilliseconds: 900_000, title: "next up", source: .firstWords),
        ]
        state.update(chapters: replaced, currentID: 300_000)
        #expect(state.selectedID == 300_000)
        state.update(chapters: [], currentID: nil)
        #expect(state.selectedID == nil)
    }

    @Test func voiceOverReadsTheTitleTheStartAndWhetherItIsCurrent() {
        let state = ChapterListState(chapters: Self.chapters, currentID: 256_000)
        #expect(state.spoken(Self.chapters[1]) == "Thermal, starts at 4:16, current")
        #expect(state.spoken(Self.chapters[2]) == "Budget, starts at 10:00")
        let long = MeetingChapter(
            startMilliseconds: 3_725_000, endMilliseconds: 3_800_000, title: "Hiring", source: .topic)
        #expect(state.spoken(long) == "Hiring, starts at 1:02:05")
    }

    @Test func theHostedListLabelsEachRow() throws {
        let view = ChapterListView(chapters: Self.chapters, currentID: 256_000, play: { _ in }, close: {})
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: ChapterListView.width, height: ChapterListView.height(rows: 3))
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        let app = NSApplication.shared
        app.setValue(true, forKey: "accessibilityEnabled")
        app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: true))
        defer {
            app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: false))
            app.setValue(false, forKey: "accessibilityEnabled")
        }
        host.layoutSubtreeIfNeeded()
        var labels: [String] = []
        func walk(_ element: NSObject, depth: Int) {
            func attribute(_ name: String) -> Any? {
                let selector = NSSelectorFromString(name)
                return element.responds(to: selector) ? element.perform(selector)?.takeUnretainedValue() : nil
            }
            if let label = attribute("accessibilityLabel") as? String, label.contains("starts at") {
                labels.append(label)
            }
            guard depth < 40 else { return }
            for case let child as NSObject in attribute("accessibilityChildren") as? [Any] ?? [] {
                walk(child, depth: depth + 1)
            }
        }
        walk(host, depth: 0)
        #expect(labels.contains("Thermal, starts at 4:16, current"))
        #expect(labels.contains("Start, starts at 0:00"))
    }

    @Test func tenRowsFitAndMoreScroll() {
        #expect(ChapterListView.height(rows: 10) == ChapterListView.height(rows: 40))
        #expect(ChapterListView.height(rows: 3) < ChapterListView.height(rows: 10))
        #expect(ChapterListView.height(rows: 0) == ChapterListView.height(rows: 1))
    }
}
