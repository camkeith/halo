import AppKit
import HaloCore
import SwiftUI
import Testing

@testable import HaloUI

/// The panel's window takes the height its view reports, so that height must not depend on the window's. It did: the
/// header's words were cut to fit a lower window, the panel went between two heights for ever once a command of three
/// lines had its result (or one of two lines was stopped), and Halo stopped answering.
@MainActor @Suite(.serialized) struct CommandPanelSettleTests {
    private static let words =
        "make the third paragraph a little friendlier and shorter for Jon and Cameron because they read it on a phone and "

    /// One, two, three and four lines, each run as the app does. The panel ends one line higher each time.
    @Test(arguments: ["result", "stopped", "message"]) func thePanelShowsTheWholeCommand(end: String) async throws {
        let last: CommandPanelState.Content =
            switch end {
            case "result": .result(.blocks([.text("Friday works.")]))
            case "stopped": .stopped(nil)
            default: .message(.unusable)
            }
        var ends: [CGFloat] = []
        for count in [30, 90, 150, 300] {
            let text = String(String(repeating: Self.words, count: 3).prefix(count))
            let started = Date()
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 464, width: CommandPanelFrame.width, height: 136),
                styleMask: [.borderless],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            var heights: [CGFloat] = [136]
            func view(_ content: CommandPanelState.Content) -> CommandPanelView {
                CommandPanelView(
                    state: CommandPanelState(instruction: text, kind: .change, content: content, startedAt: started),
                    instruction: .constant(text),
                    actions: .init(resize: { height in
                        // Bounded, so a loop fails here and does not hang the run.
                        guard height != heights.last, heights.count < 60 else { return }
                        heights.append(height)
                        window.setFrame(
                            NSRect(x: 0, y: 600 - height, width: CommandPanelFrame.width, height: height),
                            display: true)
                    }))
            }
            let host = NSHostingView(rootView: view(.typing))
            host.sizingOptions = []
            window.contentView = host
            for content in [.typing, .working(.reading, .blocks([])), last] as [CommandPanelState.Content] {
                host.rootView = view(content)
                for _ in 0..<30 { try? await Task.sleep(for: .milliseconds(5)) }
            }
            #expect(heights.count < 25, "\(count) characters: \(heights.suffix(4))")
            ends.append(try #require(heights.last))
            window.contentView = nil
        }
        #expect(zip(ends, ends.dropFirst()).allSatisfy { $1 >= $0 + 15 }, "\(ends)")
    }
}
