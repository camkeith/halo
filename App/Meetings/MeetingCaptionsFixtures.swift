#if DEBUG
    import AppKit
    import HaloCore
    import HaloUI
    import SwiftUI

    /// The live captions card for `make snapshots` (add-notch-meetings D13): the production panel, placed by the
    /// production frame math over a plain window that stands in for a display, under a drawn housing or beside the
    /// meeting bar. Only these fixtures let the panel be captured; the live one keeps `sharingType = .none`.
    @MainActor enum MeetingCaptionsFixtures {
        enum Sample { case notch, bar, long, paused, unavailable, speakers }

        static func window(_ sample: Sample) -> NSWindow {
            let size = CGSize(width: 640, height: 260)
            let backdrop = NSWindow(
                contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable], backing: .buffered,
                defer: false)
            backdrop.title = "Halo"
            let display = backdrop.convertToScreen(backdrop.contentLayoutRect)
            let atNotch = sample != .bar
            let metrics = NotchMetrics(
                frame: display, visibleFrame: display.divided(atDistance: 32, from: .maxYEdge).remainder,
                leftAuxWidth: (size.width - 185) / 2, rightAuxWidth: (size.width - 185) / 2, auxHeight: 32,
                safeTop: 32, scale: 2)
            let bar = FloatingBarFrame.frame(usable: display, size: FloatingBarFrame.meetingSize, avoiding: nil)
            backdrop.contentView = NSHostingView(
                rootView: ZStack(alignment: atNotch ? .top : .bottom) {
                    HaloTokens.Color.ground.color
                    if atNotch {
                        UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10)
                            .fill(HaloTokens.Color.islandHull.color)
                            .frame(width: metrics.n, height: metrics.h)
                    } else {
                        FloatingBarView(
                            model: FloatingBarReducer.meeting(
                                FloatingBarModel(), .recording(elapsed: 724, level: -18), reduceMotion: false),
                            level: { -18 }, pause: {}, hide: {}
                        )
                        .padding(.bottom, bar.minY - display.minY - FloatingBarFrame.shadowMargin)
                    }
                })
            let panel = MeetingCaptionsPanel()
            panel.sharingType = .readOnly
            // The stand-in display is too small for a toast's corner, which the live placement keeps free.
            panel.render(
                state(sample),
                at: .init(anchor: atNotch ? .notch(metrics) : .bar(bar), visible: display), avoidsToasts: false)
            backdrop.addChildWindow(panel, ordered: .above)
            return backdrop
        }

        /// One segment said at `start`, with the tentative words right after it.
        private static func update(_ text: String, volatile: String = "", at start: Int) -> LiveTranscriptUpdate {
            let segment = LiveTranscriptSegment(startMilliseconds: start, endMilliseconds: start + 2_000, text: text)
            return LiveTranscriptUpdate(
                confirmed: [segment], volatile: volatile, speech: [], transcribed: 0..<start + 2_000)
        }

        private static func state(_ sample: Sample) -> MeetingCaptionsState {
            var tail = MeetingCaptionTail()
            tail.apply(update("I can send the budget to the team on Friday.", at: 1_000), of: .me)
            tail.apply(update("Good, then marketing", volatile: "waits for the", at: 4_000), of: .others)
            if sample == .long {
                let turn =
                    "We looked at the plan again this morning and most of it holds, but the launch depends on the "
                    + "contract, and the contract is late, so I would rather move the date once than twice."
                tail.apply(update(turn, at: 10_000), of: .me)
                tail.apply(update(turn, volatile: "and Jon agrees", at: 14_000), of: .others)
            }
            return .make(
                tail, paused: sample == .paused, inPerson: false, needsCallAudio: sample == .speakers,
                othersLabel: sample == .long ? "Cameron and the design team" : nil, language: "Japanese",
                support: sample == .unavailable ? .afterMeeting : .live)
        }
    }
#endif
