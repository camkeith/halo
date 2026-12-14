#if DEBUG
    import AppKit
    import HaloCore
    import HaloUI
    import SwiftUI

    /// Fixed bars for `make snapshots`. Nothing is live: the level is a constant, and the actions do nothing.
    @MainActor enum FloatingBarFixtures {
        enum Sample {
            case listening, writing, ready, paused, notice, savedToDictations, recovered
            /// Push-to-talk Writing after 1 s while the speech model recompiles after a macOS update
            /// (add-model-self-test D16).
            case gettingReady
            /// A learning or Teach Halo notice (add-personalization D17).
            case personal(FloatingBarNotice)
        }

        /// The learning and Teach Halo notices, by snapshot name, for the bar and the island (D19).
        static let personalNotices: [(name: String, notice: FloatingBarNotice)] = [
            ("learned", .learned(term: "Siobhan", alias: "Shivon")),
            ("teach-confirm", .teachHaloConfirm(text: "Mairéad")),
            ("teach-needs-selection", .teachHaloNeedsSelection),
            ("teach-needs-copy", .teachHaloNeedsCopy),
            ("teach-too-long", .teachHaloTooLong),
        ]

        static func personal(_ name: String) -> FloatingBarNotice {
            personalNotices.first { $0.name == name }?.notice ?? .teachHaloNeedsSelection
        }

        /// Parakeet Ultra failed its SHA-256 at launch, with and without Offline (add-model-self-test D17).
        static func damaged(offline: Bool) -> FloatingBarNotice {
            DamagedModels.notice(for: [ModelRegistry.parakeetUltra.id], offline: offline)
                ?? .modelDamaged(names: [], bytes: 0, offline: offline)
        }

        /// Parakeet Ultra failed its check after onboarding (add-model-self-test D11).
        static let checkFailed: FloatingBarNotice =
            FailedChecks.notice(for: [ModelRegistry.parakeetUltra.id]) ?? .modelCheckFailed(names: [])

        static func window(_ sample: Sample) -> NSWindow {
            let model = model(sample)
            let view = FloatingBarView(model: model, level: { level(sample) }, pause: {}, hide: {})
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: model.size.width + 80, height: model.size.height + 80),
                styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Halo"
            window.contentView = NSHostingView(
                rootView: ZStack {
                    HaloTokens.Color.ground.color
                    view
                })
            return window
        }

        private static func model(_ sample: Sample) -> FloatingBarModel {
            let started = Date().addingTimeInterval(-8)
            switch sample {
            case .listening:
                return FloatingBarModel(kind: .listening(labeled: true), fill: 0.72, startedAt: started)
            case .writing:
                return FloatingBarModel(
                    kind: .writing(labeled: true), fill: 0.72, showStreak: true, startedAt: started)
            case .ready:
                return FloatingBarModel(
                    kind: .ready(labeled: true), fill: FloatingBarMotion.lowerLobeFraction, startedAt: started)
            case .paused:
                return FloatingBarModel(
                    kind: .paused(labeled: true), fill: 0.4, startedAt: started, frozenElapsed: 12)
            case .notice:
                return FloatingBarModel(kind: .notice(.copiedInstead(appName: "Notes")))
            case .savedToDictations:
                return FloatingBarModel(kind: .notice(.noTextField(saved: true)))
            case .recovered:
                return FloatingBarModel(kind: .notice(.recovered(count: 2)))
            case .gettingReady:
                return FloatingBarModel(
                    kind: .writing(labeled: false), fill: 0.72, showStreak: true, startedAt: started,
                    writingNote: .afterMacOSUpdate)
            case .personal(let notice):
                return FloatingBarModel(kind: .notice(notice))
            }
        }

        private static func level(_ sample: Sample) -> Double {
            switch sample {
            case .listening: -16
            case .paused: -36
            default: -60
            }
        }
    }
#endif
