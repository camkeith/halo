import AppKit
import HaloCore
import SwiftUI
import Testing

@testable import HaloUI

/// Audit attacks on the Chapters list: key storms, chapters replaced while it is open, and titles of chapters that are
/// gone (a redacted summary) never staying on screen.
@Suite @MainActor struct ChapterListAttackTests {
    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private static func chapters(_ starts: [Int], prefix: String) -> [MeetingChapter] {
        starts.enumerated().map { index, start in
            MeetingChapter(
                startMilliseconds: start,
                endMilliseconds: index + 1 < starts.count ? starts[index + 1] : start + 60_000,
                title: "\(prefix) \(start)", source: index == 0 && prefix == "Start" ? .start : .topic)
        }
    }

    /// Whatever keys, clicks and new chapters come, the chosen row is one of the chapters shown (or none when there are
    /// none), Return plays only a chapter that is shown, and the current mark is what playback said.
    @Test func aStormOfKeysClicksAndNewChaptersKeepsTheChoiceOnAShownRow() {
        var generator = Seeded(state: 11)
        var shown = Self.chapters([0, 60_000, 120_000], prefix: "Thermal")
        var state = ChapterListState(chapters: shown, currentID: nil)
        for step in 0..<20_000 {
            switch Int.random(in: 0..<10, using: &generator) {
            case 0...3:
                let key = [ChapterListState.Key.up, .down, .returnKey, .escape].randomElement(using: &generator)!
                let effect = state.handle(key)
                switch effect {
                case .play(let chapter): #expect(shown.contains(chapter), "step \(step)")
                case .close: #expect(key == .escape)
                case .none: #expect(key != .escape)
                }
            case 4:
                if let chapter = shown.randomElement(using: &generator) {
                    #expect(state.choose(chapter) == .play(chapter))
                }
            case 5:
                let stale = MeetingChapter(
                    startMilliseconds: -1, endMilliseconds: 0, title: "Gone", source: .topic)
                #expect(state.choose(stale) == .none)
            case 6...7:
                let count = Int.random(in: 0...14, using: &generator)
                let starts = (0..<count).map { $0 * 30_000 + Int.random(in: 0..<2, using: &generator) * 15_000 }
                shown = Self.chapters(Array(Set(starts)).sorted(), prefix: Bool.random(using: &generator) ? "A" : "B")
                state.update(chapters: shown, currentID: shown.randomElement(using: &generator)?.id)
            default:
                let current = Bool.random(using: &generator) ? shown.randomElement(using: &generator)?.id : 999_999
                state.update(chapters: shown, currentID: current)
                #expect(state.currentID == current)
            }
            if shown.isEmpty {
                #expect(state.selectedID == nil && state.selected == nil, "step \(step)")
            } else {
                #expect(shown.contains { $0.id == state.selectedID }, "step \(step)")
                #expect(state.selected.map { shown.contains($0) } == true)
            }
        }
    }

    /// A title made of the first words keeps its row height and the spoken form still says where it starts.
    @Test func longAndOddTitlesStillSayWhereTheyStart() {
        let titles = ["", String(repeating: "budget ", count: 200), "Jon, Cameron, and the plan", "\u{200B}", "\n"]
        for title in titles {
            let chapter = MeetingChapter(
                startMilliseconds: 4 * 3_600_000 + 61_000, endMilliseconds: 4 * 3_600_000 + 70_000, title: title,
                source: .firstWords)
            let state = ChapterListState(chapters: [chapter], currentID: chapter.id)
            #expect(state.spoken(chapter).hasSuffix("starts at 4:01:01, current"))
        }
    }

    /// The list is open when a Redact or Summarize Again replaces the chapters: no row of the old ones stays.
    @Test func replacedChaptersLeaveNoOldTitleOnScreen() async throws {
        let old = Self.chapters([0, 256_000, 600_000], prefix: "Secret")
        let new = Self.chapters([0, 300_000], prefix: "Budget")
        let host = NSHostingView(
            rootView: AnyView(ChapterListView(chapters: old, currentID: 256_000, play: { _ in }, close: {})))
        host.frame = NSRect(x: 0, y: 0, width: ChapterListView.width, height: ChapterListView.height(rows: 3))
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        #expect(Self.labels(host).contains("Secret 256000, starts at 4:16, current"))
        host.rootView = AnyView(ChapterListView(chapters: new, currentID: nil, play: { _ in }, close: {}))
        var labels: [String] = []
        for _ in 0..<50 {
            host.layoutSubtreeIfNeeded()
            labels = Self.labels(host)
            if !labels.contains(where: { $0.hasPrefix("Secret") }) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!labels.contains { $0.hasPrefix("Secret") }, "\(labels)")
        #expect(labels.contains("Budget 300000, starts at 5:00"), "\(labels)")
        // Emptied while open: no row at all.
        host.rootView = AnyView(ChapterListView(chapters: [], currentID: nil, play: { _ in }, close: {}))
        for _ in 0..<50 {
            host.layoutSubtreeIfNeeded()
            labels = Self.labels(host)
            if labels.isEmpty { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(labels.isEmpty, "\(labels)")
    }

    private static func labels(_ host: NSView) -> [String] {
        let app = NSApplication.shared
        app.setValue(true, forKey: "accessibilityEnabled")
        app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: true))
        defer {
            app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: false))
            app.setValue(false, forKey: "accessibilityEnabled")
        }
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
        return labels
    }
}
