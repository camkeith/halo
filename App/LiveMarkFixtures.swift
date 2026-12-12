#if DEBUG
    import AppKit
    import HaloUI
    import SwiftUI

    /// The live mark's family window for `make snapshots` (onboarding-live-mark D2, D13): the bar's 28 pt well and the
    /// plate's 96 pt mark side by side for each state, live and under Reduce Motion, plus the notch island's
    /// renderer for comparison. Fixed values only; nothing is live except each mark's own display link.
    @MainActor enum LiveMarkFixtures {
        enum Sample: CaseIterable {
            case quiet, good, loud, writing, ready, paused, failed

            var name: String {
                switch self {
                case .quiet: "Listening -40 dBFS"
                case .good: "Listening -24 dBFS"
                case .loud: "Listening -8 dBFS"
                case .writing: "Writing"
                case .ready: "Ready"
                case .paused: "Paused"
                case .failed: "Failed (bar: notice)"
                }
            }

            var level: Double {
                switch self {
                case .quiet: -40
                case .loud: -8
                default: -24
                }
            }
        }

        /// Illustrative (upper, lower) lobe levels for the island's wing mark.
        static let notchPairs: [(low: CGFloat, high: CGFloat)] = [(0.3, 0.1), (0.6, 0.4), (0.9, 0.7)]

        static func familyWindow() -> NSWindow {
            let hosting = NSHostingView(rootView: FamilyView())
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: hosting.fittingSize),
                styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            window.title = "Live Mark"
            window.titlebarAppearsTransparent = true
            window.contentView = hosting
            window.setContentSize(hosting.fittingSize)
            return window
        }

        /// The model each sample shows, stepped through the plate's own helper from a fixed start.
        static func model(_ sample: Sample, reduceMotion: Bool) -> FloatingBarModel {
            let start = Date(timeIntervalSince1970: 1_796_306_551)
            func step(_ model: FloatingBarModel, _ input: FloatingBarInput.Kind, at seconds: TimeInterval)
                -> FloatingBarModel
            {
                OnboardingLiveMark.step(
                    model, input: input, reduceMotion: reduceMotion, at: start.addingTimeInterval(seconds)
                ).model
            }
            var listening = step(.hidden, .listening(labeled: false), at: 0)
            // The plate's model carries the stopped marker; the fill the link would have sampled freezes paused.
            listening.fill = FloatingBarReducer.fillFraction(sample.level)
            let writing = step(step(listening, .finalizing, at: 2), .finalizing, at: 2 + FloatingBarMotion.writingDelay)
            switch sample {
            case .quiet, .good, .loud: return listening
            case .writing: return writing
            case .ready: return step(writing, .inserted, at: 3)
            case .paused: return step(listening, .paused, at: 2)
            case .failed: return step(writing, .failed(.transcriptionFailed), at: 3)
            }
        }
    }

    private struct FamilyView: View {
        var body: some View {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xl2) {
                group("Live", reduceMotion: false)
                group("Reduce Motion", reduceMotion: true)
                notch
            }
            .padding(24)
            .fixedSize()
            .background(HaloTokens.Color.ground.color.ignoresSafeArea())
        }

        private func group(_ title: String, reduceMotion: Bool) -> some View {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
                Text(title)
                    .haloTextStyle(HaloTokens.Typography.headline)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                HStack(alignment: .top, spacing: HaloTokens.Spacing.lg) {
                    ForEach(LiveMarkFixtures.Sample.allCases, id: \.self) { sample in
                        cell(sample, reduceMotion: reduceMotion)
                    }
                }
            }
        }

        private func cell(_ sample: LiveMarkFixtures.Sample, reduceMotion: Bool) -> some View {
            let model = LiveMarkFixtures.model(sample, reduceMotion: reduceMotion)
            let level = sample.level
            return VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                Text(sample.name)
                    .haloTextStyle(HaloTokens.Typography.caption)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                // The bar's well.
                LiveMarkView(model: model, level: { level })
                    .frame(width: 28, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: HaloTokens.Radius.lg, style: .continuous)
                            .fill(HaloTokens.Color.surface.color))
                // The plate's mark on Lydite stone, as `PlateView` draws it.
                LiveMarkView(model: model, level: { level }, ribbonHeight: HaloBrand.plateMarkRibbonHeight)
                    .frame(width: 96, height: 96)
                    .padding(HaloTokens.Spacing.md)
                    .background(
                        RoundedRectangle(cornerRadius: HaloTokens.Radius.xl, style: .continuous)
                            .fill(HaloTokens.Color.surface.color)
                    )
                    .environment(\.colorScheme, .dark)
            }
            .frame(width: 120, alignment: .leading)
        }

        private var notch: some View {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
                Text("Notch (island renderer, unchanged)")
                    .haloTextStyle(HaloTokens.Typography.headline)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                HStack(spacing: HaloTokens.Spacing.lg) {
                    ForEach(LiveMarkFixtures.notchPairs.indices, id: \.self) { index in
                        let pair = LiveMarkFixtures.notchPairs[index]
                        ZStack {
                            Capsule().fill(HaloTokens.Color.islandHull.color)
                            if let image = MeterRibbon.image(low: pair.low, high: pair.high) {
                                Image(decorative: image, scale: 2)
                                    .frame(width: MeterRibbon.box.width, height: MeterRibbon.box.height)
                            }
                        }
                        .frame(width: 56, height: 28)
                    }
                }
            }
        }
    }
#endif
