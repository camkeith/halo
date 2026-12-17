#if DEBUG
    import AppKit
    @_spi(NotchDiagnostics) @testable import HaloUI
    import SwiftUI
    import Testing

    /// The wing mark is the bar's live mark with the island's ghost (improve-notch-island D11, task 7.1).
    @Suite @MainActor struct NotchWingMarkTests {
        private let listening = FloatingBarModel(kind: .listening(labeled: false), fill: 0.4)

        private func hostedMark(_ view: some View, systemReduceMotion: Bool = false) -> HourglassMarkView? {
            NotchWingMark.withSystemReduceMotionOverride(systemReduceMotion) {
                let host = NSHostingView(rootView: view.environment(\.colorScheme, .dark))
                host.frame = CGRect(x: 0, y: 0, width: 40, height: 40)
                host.layoutSubtreeIfNeeded()
                return Self.find(in: host)
            }
        }

        private static func find(in view: NSView) -> HourglassMarkView? {
            if let mark = view as? HourglassMarkView { return mark }
            for sub in view.subviews {
                if let mark = find(in: sub) { return mark }
            }
            return nil
        }

        @Test func islandInstanceUsesTheIslandGhost() throws {
            let mark = try #require(
                hostedMark(
                    NotchWingMark(
                        model: listening, level: { -30 }, ribbonHeight: 18,
                        ghostOpacity: HaloTokens.Island.ghostOpacity)))
            #expect(abs(mark.ghostLayerOpacity - 0.45) < 0.0001)
            #expect(HaloTokens.Island.ghostOpacity == 0.45)
        }

        @Test func barInstanceKeepsItsToken() throws {
            let mark = try #require(hostedMark(NotchWingMark(model: listening, level: { -30 })))
            #expect(abs(Double(mark.ghostLayerOpacity) - Double(FloatingBarMotion.ghostOpacity)) < 0.0001)
            let bar = HourglassMarkView(frame: CGRect(x: 0, y: 0, width: 28, height: 28))
            bar.apply(listening)
            #expect(abs(Double(bar.ghostLayerOpacity) - Double(FloatingBarMotion.ghostOpacity)) < 0.0001)
        }

        @Test func bothMotionInputsCanChooseTheStillMark() {
            let view = NotchWingMark(model: listening, level: { -30 })
            #expect(hostedMark(view, systemReduceMotion: true) == nil)
            #expect(hostedMark(view, systemReduceMotion: false) != nil)
            var reduced = listening
            reduced.reduceMotion = true
            #expect(hostedMark(NotchWingMark(model: reduced, level: { -30 })) == nil)
        }

        @Test func changingTheGhostUpdatesAShownMark() {
            let mark = HourglassMarkView(frame: CGRect(x: 0, y: 0, width: 28, height: 28))
            mark.apply(listening)
            mark.ghostOpacity = HaloTokens.Island.ghostOpacity
            #expect(abs(mark.ghostLayerOpacity - 0.45) < 0.0001)
            mark.apply(FloatingBarModel(kind: .ready(labeled: false), fill: 0.5))
            #expect(abs(mark.ghostLayerOpacity - 0.45) < 0.0001)
        }
    }
#endif
