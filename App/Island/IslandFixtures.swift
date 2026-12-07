#if DEBUG
    import AppKit
    import HaloUI
    import SwiftUI

    /// Fixed island notices for `make snapshots` (fix-secure-field-history D11). The body is the live width
    /// (`BodyWidth.noticeBody(kind:)`) over the black hull, and the hosting view is dark, as `IslandHost` draws it, so
    /// the light and dark PNGs are the same by design.
    @MainActor enum IslandFixtures {
        static func secureFieldNoticeWindow() -> NSWindow {
            let kind = NoticeKind.secureField
            let size = CGSize(width: BodyWidth.noticeBody(kind: kind), height: BodyWidth.noticeHeight)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: size.width + 80, height: size.height + 80),
                styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Halo"
            let host = NSHostingView(
                rootView: ZStack {
                    HaloTokens.Color.islandHull.color
                    IslandBodyView(content: .notice(kind, kind.title, "OK"))
                        .frame(width: size.width, height: size.height)
                })
            host.appearance = NSAppearance(named: .darkAqua)
            window.contentView = host
            return window
        }
    }
#endif
