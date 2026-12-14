#if DEBUG
    import AppKit
    import HaloUI
    import SwiftUI

    /// Fixed island notices for `make snapshots` (add-personalization D19): the island's notice body on its hull, in
    /// a window, as `FloatingBarFixtures.window` shows the bar. The island is always dark, so the body keeps the dark
    /// appearance in both captures, as `IslandHost` sets it.
    @MainActor enum IslandFixtures {
        static func window(_ notice: FloatingBarNotice) -> NSWindow {
            // The island's mapping of a learning or Teach Halo notice (`IslandHost.currentNotice`).
            let body = IslandBodyView(
                content: .notice(.noField, notice.message, notice.actionTitle ?? "OK"))
            let size = CGSize(width: BodyWidth.noticeFloor, height: BodyWidth.noticeHeight)
            let radius = HaloTokens.Island.bodyRadiusOpen
            let host = NSHostingView(
                rootView:
                    body
                    .frame(width: size.width, height: size.height)
                    .background(
                        UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius)
                            .fill(HaloTokens.Color.islandHull.color)))
            return window(host: host, size: size)
        }

        /// Ask's working ring on the closed island's trailing side (add-ask D22): the notch housing and the ring wing.
        static func askRingWindow(count: Int, writing: Bool) -> NSWindow {
            let housing = CGSize(width: 180, height: 32)
            let ring = AskWorkingRing(count: count, writing: writing, reduceMotion: true)
            let row = HStack(spacing: 0) {
                Rectangle().fill(HaloTokens.Color.islandHull.color)
                    .frame(width: housing.width, height: housing.height)
                ring.padding(.horizontal, HaloTokens.Spacing.sm)
                    .frame(height: housing.height)
                    .background(
                        UnevenRoundedRectangle(bottomTrailingRadius: HaloTokens.Radius.md)
                            .fill(HaloTokens.Color.islandHull.color))
            }
            let size = CGSize(width: housing.width + 48, height: housing.height)
            return window(host: NSHostingView(rootView: row.frame(width: size.width, height: size.height)), size: size)
        }

        /// The open dial at rest with Quick Ask's control and its chord.
        static func dialWindow(quickAskChord: String?) -> NSWindow {
            let model = DialModel(
                lastText: "Ship the Ask build on Friday.", quickAskAvailable: true, quickAskChord: quickAskChord)
            let body = IslandBodyView(content: .dial(model))
            let size = CGSize(width: 420, height: 120)
            let radius = HaloTokens.Island.bodyRadiusOpen
            let host = NSHostingView(
                rootView:
                    body
                    .frame(width: size.width, height: size.height)
                    .background(
                        UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius)
                            .fill(HaloTokens.Color.islandHull.color)))
            return window(host: host, size: size)
        }

        private static func window(host: NSView, size: CGSize) -> NSWindow {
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
