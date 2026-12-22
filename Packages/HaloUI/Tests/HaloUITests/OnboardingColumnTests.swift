import AppKit
import SwiftUI
import Testing

@testable import HaloUI

/// The onboarding column's content keeps its place and width when a scroll bar that always shows takes 17 pt of the
/// column. The Shortcuts step did not have them to give, so the scroll view centered it 5 pt to the left.
@Suite @MainActor struct OnboardingColumnTests {
    @Test func aPermanentScrollBarMovesNothing() throws {
        let window = HaloTokens.Onboarding.windowWidth
        let whole = try drawn(width: window)
        let narrowed = try drawn(width: window - 17)
        // From the plate to the trailing inset, where the bar stands, and above the pinned actions row.
        let scale = whole.pixelsHigh / Int(HaloTokens.Onboarding.windowHeight)
        let columns = Int(HaloTokens.Onboarding.plateWidth) * scale..<Int(window - 40) * scale
        let rows = 0..<(whole.pixelsHigh - 100 * scale)
        let colors = Set(rows.compactMap { whole.colorAt(x: columns.lowerBound + 60 * scale, y: $0) })
        try #require(colors.count > 2, "the step is drawn")
        for y in rows {
            let moved = columns.first { whole.colorAt(x: $0, y: y) != narrowed.colorAt(x: $0, y: y) }
            #expect(moved == nil, "row \(y) changes at \(moved ?? 0)")
            if moved != nil { break }
        }
    }

    private func drawn(width: CGFloat) throws -> NSBitmapImageRep {
        let sheet = ShortcutSheet.make(
            key: .fn, behavior: .hold, keySpace: true, toggle: nil,
            pause: KeyChord(KeyChord.space, [.control, .shift]), paste: KeyChord("v", [.control, .command]),
            copy: KeyChord("c", [.control, .command]), windowRows: [])
        let state = OnboardingViewState(
            currentStep: .shortcuts, numberedSteps: [.microphone, .typing, .tryIt, .shortcuts, .anywhere],
            typingListName: "Accessibility", appName: "Halo",
            shortcuts: ShortcutsStepState(selectedKey: .fn, sheet: sheet))
        let size = CGSize(width: width, height: HaloTokens.Onboarding.windowHeight)
        let host = NSHostingView(
            rootView: OnboardingView(state: state, actions: OnboardingActions()).frame(
                width: size.width, height: size.height))
        host.appearance = NSAppearance(named: .aqua)
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep
    }
}
