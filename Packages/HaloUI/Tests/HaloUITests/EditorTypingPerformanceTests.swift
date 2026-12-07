import AppKit
import HaloNotes
import HaloUI
import XCTest

/// The typing gate (design D5, synthesis section 7, R26): on a 50,000-word note in styled
/// source mode, 2,000 insertions and 500 deletions at 20 positions, each timed from the call
/// to the end of viewport layout and the styler's main-thread work. Opt-in, never in CI:
/// `HALO_PERF_TESTS=1 swift test -c release --package-path Packages/HaloUI --filter EditorTypingPerformanceTests`.
/// Public API only.
final class EditorTypingPerformanceTests: XCTestCase {
    @MainActor func testTypingInALargeNote() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HALO_PERF_TESTS"] == "1", "set HALO_PERF_TESTS=1")
        try HaloFonts.registerBundledFonts()
        let text = NoteFixture.large(words: 50_000, seed: 15)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 900), styleMask: [.titled, .resizable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 760, height: 900))
        let view = HaloTextView(frame: NSRect(x: 0, y: 0, width: 760, height: 900))
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        scrollView.documentView = view
        window.contentView = scrollView
        view.load(text, runs: [])
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "EditorTypingPerformanceTests"))
        let styler = SourceStyler(readingStyle: ReadingStyle(defaults: defaults))
        view.sourceStyler = styler
        await styler.waitUntilIdle()
        let layout = try XCTUnwrap(view.textLayoutManager)

        let positions = Self.positions(in: text)
        XCTAssertEqual(positions.count, 20)
        var samples: [Double] = []
        var withoutViewport = 0
        let clock = ContinuousClock()
        func measure(_ edit: () -> Void) {
            let start = clock.now
            edit()
            let controller = layout.textViewportLayoutController
            controller.layoutViewport()
            if let viewport = controller.viewportRange {
                layout.ensureLayout(for: viewport)
            } else {
                withoutViewport += 1
            }
            let elapsed = clock.now - start
            samples.append(Double(elapsed.components.attoseconds) / 1e15 + Double(elapsed.components.seconds) * 1000)
        }
        let letters = Array("halo notes type ")
        var shift = 0
        for position in positions {
            view.setSelectedRange(NSRange(location: position + shift, length: 0))
            view.scrollRangeToVisible(view.selectedRange())
            for index in 0..<100 {
                measure {
                    view.insertText(String(letters[index % letters.count]), replacementRange: view.selectedRange())
                }
            }
            for _ in 0..<25 { measure { view.deleteBackward(nil) } }
            shift += 75
            await styler.waitUntilIdle()
        }
        XCTAssertEqual(samples.count, 2_500)
        XCTAssertEqual(withoutViewport, 0, "every sample laid out a viewport")
        XCTAssertFalse(view.didSwitchToTextKit1)
        let sorted = samples.sorted()
        func percentile(_ p: Double) -> Double {
            sorted[min(sorted.count - 1, Int((Double(sorted.count) * p).rounded(.up)) - 1)]
        }
        let p50 = percentile(0.50)
        let p95 = percentile(0.95)
        let p99 = percentile(0.99)
        print(
            String(format: "editor typing p50=%.2fms p95=%.2fms p99=%.2fms max=%.2fms", p50, p95, p99, sorted.last ?? 0)
        )
        XCTAssertLessThan(p95, 16)
        XCTAssertLessThan(p99, 33)
    }

    /// Start, middle, end, and blocks of each kind spread through the note.
    static func positions(in text: String) -> [Int] {
        let string = text as NSString
        let blocks = BlockScanner.scanAll(string)
        func inside(_ block: BlockScanner.ScannedBlock) -> Int { block.range.location + min(4, block.range.length) }
        func spread(_ matches: (BlockScanner.ScannedBlock) -> Bool, _ count: Int) -> [Int] {
            let found = blocks.filter(matches)
            guard !found.isEmpty else { return [] }
            return (0..<count).map { inside(found[($0 * 2 + 1) * found.count / (count * 2)]) }
        }
        var positions = [inside(blocks.first { $0.kind == .paragraph }!), string.length / 2, string.length]
        positions += spread({ $0.kind == .paragraph }, 4)
        positions += spread({ if case .listItem = $0.kind { true } else { false } }, 4)
        positions += spread({ $0.kind == .tableRow && !string.substring(with: $0.range).contains("---") }, 3)
        positions += spread({ if case .heading = $0.kind { true } else { false } }, 3)
        positions += spread({ if case .codeBlock = $0.kind { true } else { false } }, 3)
        return positions.sorted()
    }
}
