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
            /// Push-to-talk Writing after 1 s while the speech model recompiles after a macOS update
            /// (add-model-self-test D16).
            case gettingReady
            // improve-notch-island task 15.1: the card's longest notices and O16's capture-only state.
            case noticeD12, noticeB2Long, noticeD5Word, noticeM4, pttHiddenIndicator
            /// A dictation refused at a password field (fix-secure-field-history D5).
            case secureField
            /// Listening past an hour: the timer reads h:mm:ss and the bar is 268 pt wide.
            case listeningHour
            /// Push-to-talk: the narrow bar.
            case pushToTalk
            /// More than one dictation language (add-writing-styles-and-languages D7): the code after the label.
            case languageListening, languagePushToTalk, languagePaused, languageWriting
            /// A voice command (add-voice-commands D12).
            case command
        }

        static func window(_ sample: Sample, hovered: Bool = false) -> NSWindow {
            let model = model(sample)
            let view = FloatingBarView(
                model: model, level: { level(sample) }, pause: {}, hide: {}, hovered: hovered)
            let size = model.size(at: Date())
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: size.width + 80, height: size.height + 80),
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
            let panel = FloatingBarPanel(level: { level(sample) }, pause: {}, hide: {}, open: {})
            panel.update(model: model, level: { level(sample) }, pause: {}, hide: {}, open: {})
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
            let spanish = ShownLanguage(code: "ES", name: "Spanish")
            switch sample {
            case .listening:
                return FloatingBarModel(kind: .listening(labeled: true), fill: 0.72, startedAt: started)
            case .listeningHour:
                return FloatingBarModel(
                    kind: .listening(labeled: true), fill: 0.72, startedAt: Date().addingTimeInterval(-3_730))
            case .pushToTalk:
                return FloatingBarModel(kind: .listening(labeled: false), fill: 0.72, startedAt: started)
            case .command:
                return FloatingBarModel(
                    kind: .listening(labeled: false), fill: 0.72, startedAt: started, command: true)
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
                return FloatingBarModel(kind: .notice(NoticeCatalog.d1(app: "Notes")))
            case .savedToDictations:
                return FloatingBarModel(kind: .notice(NoticeCatalog.d2()))
            case .recovered:
                return FloatingBarModel(kind: .notice(NoticeCatalog.l1(count: 2)))
            case .meeting(let state):
                return FloatingBarReducer.meeting(FloatingBarModel(), state, reduceMotion: false)
            case .meetingNotice(let notice):
                return FloatingBarModel(kind: .meetingNotice(notice))
            case .gettingReady:
                return FloatingBarModel(
                    kind: .writing(labeled: false), fill: 0.72, showStreak: true, startedAt: started,
                    writingNote: .afterMacOSUpdate)
            case .secureField:
                return FloatingBarModel(kind: .notice(NoticeCatalog.d9()))
            case .noticeD12:
                return FloatingBarModel(kind: .notice(NoticeCatalog.d12()))
            case .noticeB2Long:
                return FloatingBarModel(kind: .notice(NoticeCatalog.b2(device: "MacBook Pro Microphone")))
            case .noticeD5Word:
                return FloatingBarModel(kind: .notice(NoticeCatalog.d5(app: "Microsoft Word")))
            case .noticeM4:
                return FloatingBarModel(
                    kind: .notice(
                        NoticeCatalog.m4(
                            modelID: "parakeet-ultra", modelName: "Parakeet Ultra", neededGB: 2.4, freeGB: 0.8)))
            case .languageListening:
                return FloatingBarModel(
                    kind: .listening(labeled: true), fill: 0.72, startedAt: started, language: spanish)
            case .languagePushToTalk:
                return FloatingBarModel(
                    kind: .listening(labeled: false), fill: 0.72, startedAt: started, language: spanish)
            case .languagePaused:
                return FloatingBarModel(
                    kind: .paused(labeled: true), fill: 0.4, startedAt: started, frozenElapsed: 12, language: spanish)
            case .languageWriting:
                return FloatingBarModel(
                    kind: .writing(labeled: true), fill: 0.72, showStreak: true, startedAt: started,
                    language: spanish)
            case .pttHiddenIndicator:
                return FloatingBarReducer.step(
                    .hidden,
                    FloatingBarInput(
                        kind: .listening(labeled: false), levelDBFS: level(sample), reduceMotion: false,
                        at: started, markOnly: true))
            }
        }

        private static func level(_ sample: Sample) -> Double {
            switch sample {
            case .listening, .listeningHour, .pushToTalk, .command, .pttHiddenIndicator, .languageListening,
                .languagePushToTalk:
                -16
            case .meeting(.recording(_, let level)): level
            case .paused, .languagePaused: -36
            default: -60
            }
        }
    }
#endif
