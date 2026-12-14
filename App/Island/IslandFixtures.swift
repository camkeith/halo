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
            return window(body, size: CGSize(width: BodyWidth.noticeFloor, height: BodyWidth.noticeHeight))
        }

        /// The dial states a first open shows: no dictation yet, the last dictation, capturing, and a hovered Copy.
        enum Dial: CaseIterable {
            case rest, restLast, capturing, hover
        }

        static func window(_ dial: Dial) -> NSWindow {
            let model: DialModel =
                switch dial {
                case .rest: DialModel(hasLastDictation: false)
                case .restLast:
                    DialModel(
                        lastText: "Send the revised deck to Priya before Thursday's review.",
                        hallmark: "on this Mac · Parakeet · 0.38 s")
                case .capturing:
                    DialModel(layout: .capturing, stateLabel: "Listening", destination: "Into Notes")
                case .hover:
                    DialModel(hoveredID: "copy", lastText: "Lunch at noon works.", hallmark: "on this Mac · Parakeet")
                }
            return window(
                IslandBodyView(content: .dial(model)), size: CGSize(width: BodyWidth.dialNeed, height: model.bodyHeight)
            )
        }

        private static func window<Body: View>(_ body: Body, size: CGSize) -> NSWindow {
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
