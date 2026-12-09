#if DEBUG
    import AppKit

    @MainActor
    enum SnapshotGeometry {
        nonisolated static func hasRequiredWindows(
            _ requested: [CGWindowID], available: Set<CGWindowID>, requiredChildCount: Int
        ) -> Bool {
            guard let root = requested.first, available.contains(root) else { return false }
            guard requiredChildCount > 0 else { return true }
            return requested.count > requiredChildCount && available.isSuperset(of: requested)
        }

        static func visibleTree(
            rootedAt window: NSWindow, isVisible: (NSWindow) -> Bool = { $0.isVisible }
        ) -> [NSWindow] {
            var windows: [NSWindow] = []
            var seen: Set<ObjectIdentifier> = []
            func visit(_ current: NSWindow) {
                guard seen.insert(ObjectIdentifier(current)).inserted else { return }
                windows.append(current)
                let owned = [current.attachedSheet].compactMap { $0 } + (current.childWindows ?? [])
                for child in owned where isVisible(child) {
                    visit(child)
                }
            }
            visit(window)
            return windows
        }

        static func capture(
            _ window: NSWindow,
            on display: CGRect,
            isVisible: (NSWindow) -> Bool = { $0.isVisible }
        ) -> (sourceRect: CGRect, windows: [NSWindow]) {
            let windows = visibleTree(rootedAt: window, isVisible: isVisible)
            let frame = windows.reduce(CGRect.null) { $0.union($1.frame) }.intersection(display)
            guard !frame.isEmpty else { return (.zero, windows) }
            // ScreenCaptureKit measures from the display's top-left corner.
            let sourceRect = CGRect(
                x: frame.minX - display.minX, y: display.maxY - frame.maxY,
                width: frame.width, height: frame.height)
            return (sourceRect, windows)
        }
    }
#endif
