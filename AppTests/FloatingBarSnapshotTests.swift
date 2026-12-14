#if DEBUG
    import AppKit
    import Testing

    @testable import Halo

    @Suite(.serialized) @MainActor struct FloatingBarSnapshotTests {
        @Test(
            .disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"),
            .timeLimit(.minutes(1)), arguments: ["light", "dark"]
        )
        func longNoticeCopyIsVisible(appearance: String) async throws {
            let dark = appearance == "dark"
            let window = FloatingBarFixtures.window(.noticeD5Word)
            defer { WindowSnapshot.dismiss(window) }
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.center()
            // Like the live bar, the notice must be readable without taking key focus.
            window.orderFrontRegardless()
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .seconds(1.5))

            try #require(window.isVisible && !window.isKeyWindow)
            guard let image = try await captureForCheck(window) else { return }
            let bitmap = NSBitmapImageRep(cgImage: image)
            let scale = window.backingScaleFactor
            // The fixture centers the 320 pt card with 40 pt margins. The 224 pt copy column starts 48 pt
            // inside the card. Exclude the icons, rounded edges, title bar and shadow from the sample.
            let textX = Int((40 + 48) * scale)
            let textWidth = Int(224 * scale)
            let contentHeight = try #require(window.contentView?.bounds.height)
            let minY = bitmap.pixelsHigh - Int((contentHeight - 46) * scale)
            let maxY = bitmap.pixelsHigh - Int(46 * scale)
            try #require(minY >= 0 && minY < maxY && maxY <= bitmap.pixelsHigh)
            try #require(textX + textWidth <= bitmap.pixelsWide)
            var strongPixels = 0
            for y in minY..<maxY {
                for x in textX..<(textX + textWidth) {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                        color.alphaComponent > 0.95
                    else { continue }
                    let luma =
                        0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
                    if dark ? luma > 0.55 : luma < 0.48 { strongPixels += 1 }
                }
            }
            #expect(
                strongPixels > Int(80 * scale * scale),
                "Notice copy is washed out (\(appearance)): \(strongPixels) strong pixels")
        }
    }

    /// The bar never activates Halo, so its controls' tags show only when the panel allows tooltips while Halo is
    /// inactive (QA F12, review of #179).
    @Suite @MainActor struct FloatingBarPanelTests {
        @Test func tooltipsShowWhileHaloIsInactive() {
            let panel = FloatingBarPanel(level: { -60 }, pause: {}, hide: {}, open: {})
            #expect(panel.allowsToolTipsWhenApplicationIsInactive)
            #expect(panel.styleMask.contains(.nonactivatingPanel))
        }
    }
#endif
