import SwiftUI

/// The main window's content: a sidebar with one Home row and the empty state as the detail (design.md D4).
public struct MainWindowView: View {
    private enum Destination: Hashable {
        case home
    }

    @State private var selection: Destination? = .home

    public init() {}

    public var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Label("Home", systemImage: "house")
                    .tag(Destination.home)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(
                min: HaloTokens.Layout.sidebarMin,
                ideal: HaloTokens.Layout.sidebarIdeal,
                max: HaloTokens.Layout.sidebarMax
            )
        } detail: {
            EmptyStateView()
                .navigationTitle("Home")
        }
        // The hosting controller makes this the window's minimum size (design.md R17).
        .frame(minWidth: HaloTokens.Layout.mainWindowWidthMin, minHeight: HaloTokens.Layout.mainWindowHeightMin)
    }
}

#Preview("Light") {
    let _ = try? HaloFonts.registerBundledFonts()
    MainWindowView()
        .preferredColorScheme(.light)
}

#Preview("Dark") {
    let _ = try? HaloFonts.registerBundledFonts()
    MainWindowView()
        .preferredColorScheme(.dark)
}
