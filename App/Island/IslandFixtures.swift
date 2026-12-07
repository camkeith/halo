#if DEBUG
    import AppKit
    import HaloUI
    import SwiftUI

    /// Fixed notch island notices for `make snapshots`: the no-field notice for each place the words went
    /// (add-notes-editor D17), drawn as `IslandHost` draws its body, in the island's dark appearance on its hull.
    @MainActor enum IslandFixtures {
        static func noFieldWindow(_ savedTo: NoFieldDestinations) -> NSWindow {
            let copy = NoticeKind.noFieldNotice(savedTo: savedTo)
            let body = IslandBodyView(content: .notice(.noField, copy.title, copy.action))
                .background(
                    HaloTokens.Color.islandHull.color,
                    in: UnevenRoundedRectangle(
                        bottomLeadingRadius: HaloTokens.Island.bodyRadiusOpen,
                        bottomTrailingRadius: HaloTokens.Island.bodyRadiusOpen, style: .continuous)
                )
                .environment(\.colorScheme, .dark)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: BodyWidth.noticeFloor + 80, height: BodyWidth.noticeHeight + 80),
                styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Halo"
            window.contentView = NSHostingView(
                rootView: ZStack {
                    HaloTokens.Color.ground.color
                    body
                })
            return window
        }
    }
#endif
