#if DEBUG
    import AppKit
    import HaloUI
    import SwiftUI

    /// Fixed island notices for `make snapshots` (add-personalization D19, fix-secure-field-history D11): the island's
    /// notice body on its hull, in a window, as `FloatingBarFixtures.window` shows the bar. The island is always dark,
    /// so the body keeps the dark appearance in both captures, as `IslandHost` sets it.
    @MainActor enum IslandFixtures {
        static func window(_ notice: FloatingBarNotice) -> NSWindow {
            // The island's mapping of a learning or Teach Halo notice (`IslandHost.currentNotice`).
            window(
                IslandBodyView(content: .notice(.noField, notice.message, notice.actionTitle ?? "OK")),
                width: BodyWidth.noticeFloor)
        }

        /// The password field notice at its live width (`BodyWidth.noticeBody(kind:)`).
        static func secureFieldNoticeWindow() -> NSWindow {
            let kind = NoticeKind.secureField
            return window(
                IslandBodyView(content: .notice(kind, kind.title, "OK")), width: BodyWidth.noticeBody(kind: kind))
        }

        private static func window(_ body: IslandBodyView, width: CGFloat) -> NSWindow {
            let size = CGSize(width: width, height: BodyWidth.noticeHeight)
            let radius = HaloTokens.Island.bodyRadiusOpen
            let host = NSHostingView(
                rootView:
                    body
                    .frame(width: size.width, height: size.height)
                    .background(
                        UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius)
                            .fill(HaloTokens.Color.islandHull.color)))
            host.appearance = NSAppearance(named: .darkAqua)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: size.width + 80, height: size.height + 80),
                styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Halo"
            // A plain container: the ground follows the window's appearance, the body stays dark.
            let container = NSView()
            let ground = NSHostingView(rootView: HaloTokens.Color.ground.color)
            for view in [ground, host] as [NSView] {
                view.translatesAutoresizingMaskIntoConstraints = false
                container.addSubview(view)
            }
            NSLayoutConstraint.activate([
                ground.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                ground.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                ground.topAnchor.constraint(equalTo: container.topAnchor),
                ground.bottomAnchor.constraint(equalTo: container.bottomAnchor),
                host.centerXAnchor.constraint(equalTo: container.centerXAnchor),
                host.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                host.widthAnchor.constraint(equalToConstant: size.width),
                host.heightAnchor.constraint(equalToConstant: size.height),
            ])
            window.contentView = container
            return window
        }
    }
#endif
