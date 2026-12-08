#if DEBUG
    import AppKit
    import HaloUI
    import SwiftUI

    extension GraphRendererSpikeFixture {
        static func makeWindow(canvas: GraphRendererSpikeView) -> NSWindow {
            let window = MainWindowController.makeWindow(state: state) { reference in
                guard case .section(.graph) = reference else { return nil }
                return AnyView(GraphRendererSpikeHost(canvas: canvas))
            }
            window.title = "Graph Renderer Spike"
            window.center()
            return window
        }
    }

    private struct GraphRendererSpikeHost: View {
        let canvas: GraphRendererSpikeView

        var body: some View {
            ScrollView([.horizontal, .vertical]) {
                GraphRendererSpikeRepresentable(canvas: canvas)
                    .containerRelativeFrame([.horizontal, .vertical])
            }
            .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
        }
    }

    private struct GraphRendererSpikeRepresentable: NSViewRepresentable {
        let canvas: GraphRendererSpikeView

        func makeNSView(context: Context) -> GraphRendererSpikeView { canvas }
        func updateNSView(_ nsView: GraphRendererSpikeView, context: Context) {}
    }
#endif
