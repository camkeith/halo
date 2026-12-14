#if DEBUG
    import AppKit
    import HaloUI
    import SwiftUI

    /// The live mark's family window for `make snapshots` (onboarding-live-mark D2, D13): the bar's 28 pt well and the
    /// plate's 96 pt mark side by side for each state, live and under Reduce Motion, plus the notch island's
    /// rendition of the same mark for comparison. Fixed values only; nothing is live except each mark's own display link.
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
            case .failed: return step(writing, .notice(NoticeCatalog.d11()), at: 3)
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

        /// The notch draws the same shared mark on the hull, with the island's ghost (improve-notch-island D11).
        private var notch: some View {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
                Text("Notch (shared mark on the hull)")
                    .haloTextStyle(HaloTokens.Typography.headline)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                HStack(spacing: HaloTokens.Spacing.lg) {
                    ForEach(LiveMarkFixtures.Sample.allCases, id: \.self) { sample in
                        let level = sample.level
                        ZStack {
                            Capsule().fill(HaloTokens.Color.islandHull.color)
                            NotchWingMark(
                                model: LiveMarkFixtures.model(sample, reduceMotion: false), level: { level },
                                ghostOpacity: HaloTokens.Island.ghostOpacity)
                        }
                        .frame(width: 56, height: 28)
                        .environment(\.colorScheme, .dark)
                    }
                }
            }
        }
    }
#endif
