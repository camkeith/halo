import AppKit
import HaloUI
import Testing

@testable import Halo

/// The onboarding and Diagnostics windows as whole windows (design.md D15): their token sizes and style, the column's
/// scroll view running under the titlebar to the trailing edge, no onboarding step that scrolls, and the ground token
/// at the column's top and trailing edges. Windows come from the snapshot fixtures, so none gets an autosave name.
@Suite @MainActor struct OnboardingWindowTests {
    @Test(arguments: ["welcome", "try-result"])
    func onboardingFrame(fixture: String) async throws {
        let inputs = fixture == "welcome" ? OnboardingFixtures.welcome : OnboardingFixtures.tryResult
        let window = OnboardingFixtures.window(inputs)
        defer { window.close() }
        try await show(window)

        let content = try #require(window.contentView)
        #expect(content.bounds.size == NSSize(width: 760, height: 520))
        #expect(!window.styleMask.contains(.resizable))
        #expect(window.styleMask.contains(.fullSizeContentView))
        #expect(window.titlebarAppearsTransparent)
        #expect(window.standardWindowButton(.zoomButton)?.isHidden == true)
        #expect(window.frameAutosaveName.isEmpty)
        try expectColumnSpansWindow(window)
    }

    @Test func diagnosticsFrame() async throws {
        let window = OnboardingFixtures.diagnosticsWindow(OnboardingFixtures.diagnostics)
        defer { window.close() }
        try await show(window)

        let content = try #require(window.contentView)
        #expect(content.bounds.width == HaloTokens.Layout.diagnosticsWindowWidth)
        // macOS shortens the window on a screen that is too small for it, such as a hosted runner's.
        let available = try #require(window.screen).visibleFrame.height
        if available >= HaloTokens.Layout.diagnosticsWindowHeight {
            #expect(content.bounds.height == HaloTokens.Layout.diagnosticsWindowHeight)
        } else {
            #expect(content.bounds.height <= available)
        }
        // Diagnostics shows its title, so its titlebar is not transparent; the ground still runs under it.
        #expect(window.styleMask.contains(.resizable))
        #expect(window.styleMask.contains(.fullSizeContentView))
        #expect(window.frameAutosaveName.isEmpty)
        try expectColumnSpansWindow(window)
    }

    /// On a small screen the window is shorter than it opens, and its column shrinks with it instead of being cut off.
    @Test func diagnosticsFitsASmallScreen() async throws {
        let window = OnboardingFixtures.diagnosticsWindow(OnboardingFixtures.diagnostics)
        defer { window.close() }
        let height = HaloTokens.Layout.diagnosticsWindowMinHeight
        #expect(window.contentMinSize.height == height)
        window.setContentSize(NSSize(width: HaloTokens.Layout.diagnosticsWindowWidth, height: height))
        try await show(window)
        #expect(window.contentView?.bounds.height == height)
        try expectColumnSpansWindow(window)
    }

    /// Every onboarding step fits its window: the column's document is never taller than what it shows.
    @Test func noOnboardingStepScrolls() async throws {
        // The Any app guide panels are panels, not steps, so they have no column.
        let entries = WindowSnapshot.windows.filter {
            $0.name.hasPrefix("onboarding-") && !$0.name.hasPrefix("onboarding-anywhere-panel-")
        }
        #expect(entries.count == 86)
        // A key or chord conflict may scroll the Shortcuts step, with the actions row pinned (add-onboarding-shortcuts
        // D15); the step scrolls a chord conflict into view.
        let mayScroll: Set = [
            "onboarding-shortcuts-globe", "onboarding-shortcuts-voiceover", "onboarding-shortcuts-taken",
            "onboarding-shortcuts-other-app",
        ]
        for entry in entries where !mayScroll.contains(entry.name) {
            let window = entry.make()
            defer { window.close() }
            try await show(window)
            let column = try #require(columnScrollView(in: window), "\(entry.name): no column scroll view")
            let document = try #require(column.documentView, "\(entry.name): no document view")
            let visible = column.contentView.bounds.height
            #expect(
                document.frame.height <= visible + 1,
                "\(entry.name) scrolls: document \(document.frame.height) pt, visible \(visible) pt")
        }
    }

    @Test(
        .disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"),
        .timeLimit(.minutes(1)),
        arguments: ["light", "dark"]
    )
    func columnEdgesAreGround(appearance: String) async throws {
        let name: NSAppearance.Name = appearance == "dark" ? .darkAqua : .aqua
        let window = OnboardingFixtures.window(OnboardingFixtures.welcome)
        defer { window.close() }
        window.appearance = NSAppearance(named: name)
        window.center()
        window.orderFront(nil)
        try await Task.sleep(for: .seconds(1.5))
        guard let image = try await captureForCheck(window) else { return }
        let bitmap = NSBitmapImageRep(cgImage: image)

        let scale = window.backingScaleFactor
        let width = window.frame.width
        let height = window.frame.height
        let scrollView = try #require(columnScrollView(in: window), "no column scroll view")
        let column = scrollView.convert(scrollView.bounds, to: nil)
        // Points to pixels. colorAt(x:y:) has a top-left origin, so y is measured down from the window's top edge.
        func px(_ points: CGFloat) -> Int { Int((points * scale).rounded(.down)) }

        let top = rgba(bitmap, px(column.midX), px(4))
        let trailing = rgba(bitmap, px(width - 4), px(height / 2))
        if [top, trailing].allSatisfy({ $0.a == 0 || isBlack($0) }) {
            Issue.record("capture is blank; the GUI session must be awake and unlocked")
            return
        }

        let token = HaloTokens.Color.ground.value(for: name)
        let ground = RGBA(r: Int(token >> 16 & 0xff), g: Int(token >> 8 & 0xff), b: Int(token & 0xff), a: 255)
        #expect(top.matches(ground, within: 2), "top \(top.hex) is not the ground \(ground.hex) (\(appearance))")
        #expect(
            trailing.matches(ground, within: 2),
            "trailing edge \(trailing.hex) is not the ground \(ground.hex) (\(appearance))")

        // The plate's top edge is 40 pt below the window's (12 pt below the 28 pt titlebar band): ground 2 pt above
        // it, the plate's Lydite surface (grain allowed) 2 pt below it, away from the mark and the corners.
        let plateToken = HaloTokens.Color.surface.value(for: .darkAqua)
        let plate = RGBA(
            r: Int(plateToken >> 16 & 0xff), g: Int(plateToken >> 8 & 0xff), b: Int(plateToken & 0xff), a: 255)
        let abovePlate = rgba(bitmap, px(200), px(38))
        let plateTop = rgba(bitmap, px(200), px(42))
        #expect(
            abovePlate.matches(ground, within: 2),
            "38 pt from the top \(abovePlate.hex) is not the ground \(ground.hex) (\(appearance))")
        #expect(
            plateTop.matches(plate, within: 8),
            "42 pt from the top \(plateTop.hex) is not the plate \(plate.hex) (\(appearance))")
    }
}

@MainActor private func show(_ window: NSWindow) async throws {
    window.orderFront(nil)
    window.contentView?.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(200))
}

/// The column's outermost scroll view, which runs from the window's top edge (under the titlebar) to its bottom and
/// trailing edges.
@MainActor private func expectColumnSpansWindow(_ window: NSWindow) throws {
    let content = try #require(window.contentView)
    let bounds = content.bounds
    let column = try #require(columnScrollView(in: window), "no column scroll view")
    let rect = column.convert(column.bounds, to: nil)
    let report = "column \(NSStringFromRect(rect)), bounds \(NSStringFromRect(bounds))"
    #expect(abs(rect.minY - bounds.minY) <= 0.5 && abs(rect.maxY - bounds.maxY) <= 0.5, "\(report)")
    #expect(abs(rect.maxX - bounds.maxX) <= 0.5, "\(report)")
}

/// The one scroll view that sits in no other scroll view.
@MainActor private func columnScrollView(in window: NSWindow) -> NSScrollView? {
    guard let content = window.contentView else { return nil }
    let outermost = descendants(of: content).compactMap { $0 as? NSScrollView }.filter { !hasScrollViewAncestor($0) }
    return outermost.count == 1 ? outermost[0] : nil
}

/// A pixel's 8-bit channels as the capture stores them, read as they are (fix-main-window-chrome D7 "Colors").
private struct RGBA {
    let r: Int
    let g: Int
    let b: Int
    let a: Int

    var hex: String { String(format: "#%02x%02x%02x", r, g, b) }

    func matches(_ other: RGBA, within tolerance: Int) -> Bool {
        abs(r - other.r) <= tolerance && abs(g - other.g) <= tolerance && abs(b - other.b) <= tolerance
    }
}

private func rgba(_ bitmap: NSBitmapImageRep, _ x: Int, _ y: Int) -> RGBA {
    guard let color = bitmap.colorAt(x: x, y: y) else { return RGBA(r: 0, g: 0, b: 0, a: 0) }
    func byte(_ component: CGFloat) -> Int { Int((component * 255).rounded()) }
    return RGBA(
        r: byte(color.redComponent),
        g: byte(color.greenComponent),
        b: byte(color.blueComponent),
        a: byte(color.alphaComponent)
    )
}

private func isBlack(_ color: RGBA) -> Bool { color.r == 0 && color.g == 0 && color.b == 0 }

@MainActor private func descendants(of view: NSView) -> [NSView] {
    view.subviews.flatMap { [$0] + descendants(of: $0) }
}

@MainActor private func hasScrollViewAncestor(_ view: NSView) -> Bool {
    var parent = view.superview
    while let current = parent {
        if current is NSScrollView { return true }
        parent = current.superview
    }
    return false
}
