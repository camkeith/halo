#if DEBUG
    import AppKit
    import HaloUI
    import SwiftUI

    /// Fixed bars for `make snapshots`. Nothing is live: the level is a constant, and the actions do nothing.
    @MainActor enum FloatingBarFixtures {
        enum Sample {
            case listening, writing, ready, paused, notice, savedToDictations, recovered
            /// Meeting mode (add-meeting-capture D15).
            case meeting(MeetingBarState)
            case meetingNotice(MeetingNotice)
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
            ("not-saved-out-of-space", .notSaved(outOfSpace: true)),
        ]

        static func personal(_ name: String) -> FloatingBarNotice {
            personalNotices.first { $0.name == name }?.notice ?? .teachHaloNeedsSelection
        }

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

        /// The same sample in the production host (issue #118): a real `FloatingBarPanel` (borderless,
        /// non-activating, clear, glass composited by the window server) as a child of a plain ground window, so the
        /// capture shows the panel's glass over a neutral backdrop rather than the owner's desktop. Only this fixture
        /// lets the panel be captured; the live panel keeps `sharingType = .none`.
        static func panel(_ sample: Sample) -> NSWindow {
            let model = model(sample)
            let backdrop = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: model.size.width + 160, height: model.size.height + 120),
                styleMask: [.titled, .closable], backing: .buffered, defer: false)
            backdrop.title = "Halo"
            backdrop.contentView = NSHostingView(rootView: HaloTokens.Color.ground.color)
            let actions = FloatingBarPanel.Actions(
                level: { level(sample) }, pause: {}, hide: {}, open: {}, cancel: {}, stop: {}, noticeAction: { _ in })
            let panel = FloatingBarPanel(actions: actions)
            panel.update(model: model, actions: actions)
            panel.sharingType = .readOnly
            let content = backdrop.contentLayoutRect
            let bar = CGRect(
                x: backdrop.frame.minX + content.midX - model.size.width / 2,
                y: backdrop.frame.minY + content.midY - model.size.height / 2,
                width: model.size.width, height: model.size.height)
            panel.setFrame(FloatingBarFrame.panelFrame(around: bar), display: true)
            backdrop.addChildWindow(panel, ordered: .above)
            return backdrop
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
            case .meeting(let state):
                return FloatingBarReducer.meeting(FloatingBarModel(), state, reduceMotion: false)
            case .meetingNotice(let notice):
                return FloatingBarModel(kind: .notice(.meeting(notice)))
            case .personal(let notice):
                return FloatingBarModel(kind: .notice(notice))
            }
        }

        private static func level(_ sample: Sample) -> Double {
            switch sample {
            case .listening: -16
            case .meeting(.recording(_, let level)): level
            case .paused: -36
            default: -60
            }
        }
    }
#endif
