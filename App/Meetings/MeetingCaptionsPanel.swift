import AppKit
import HaloCore
import HaloData
import HaloPlatform
import HaloUI
import SwiftUI

/// Draws the live captions card; the controller's tests use a fake.
@MainActor protocol MeetingCaptionsSurface: AnyObject {
    func show(_ state: MeetingCaptionsState, at place: MeetingCaptionsController.Place)
    func hide()
}

/// The live captions card (add-notch-meetings D13): the last words of each side, under the notch or beside the floating
/// bar, whichever draws the meeting. It decides when the card shows, and it is the only place that keeps the words. The
/// coordinator hands them over only while the card shows, they stay in memory, and they are gone when it hides. Nothing
/// here is logged or announced.
@MainActor final class MeetingCaptionsController {
    struct Place: Equatable {
        var anchor: MeetingCaptionsFrame.Anchor
        /// The display's usable frame.
        var visible: CGRect
    }

    struct Dependencies {
        var coordinator: MeetingCoordinator
        /// Where the card hangs now; nil while Halo may not draw it (`place(...)`).
        var place: @MainActor () -> Place?
        /// The meeting's stored language, call audio label and In person switch. Read when the card shows and after one
        /// of them changed, never on every caption.
        var meeting: @MainActor (String) async -> MeetingRecord?
        var languageSupport: @MainActor (DictationLanguage) -> MeetingLanguageSupport
        /// The card's panel, made when it first shows.
        var makeSurface: @MainActor () -> any MeetingCaptionsSurface = { MeetingCaptionsPanel() }
        var locale = Locale.current
    }

    private let deps: Dependencies
    private var tail = MeetingCaptionTail()
    /// The meeting whose words the card collects; nil while it is off, hidden or without a meeting.
    private(set) var meetingID: String?
    private var record: MeetingRecord?
    private var reading: Task<Void, Never>?
    private var surface: (any MeetingCaptionsSurface)?
    private var shown: (state: MeetingCaptionsState, place: Place)?
    private var screens: (any NSObjectProtocol)?

    init(_ deps: Dependencies) {
        self.deps = deps
        deps.coordinator.onLanguageChanged = { [weak self] in self?.languageChanged() }
        screens = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // After the notch and the bar took their new places.
            Task { @MainActor in self?.refresh() }
        }
        observe()
    }

    isolated deinit {
        if let screens { NotificationCenter.default.removeObserver(screens) }
    }

    /// The card goes where the meeting is drawn (D6): under the housing while the notch draws it, beside the bar while
    /// the bar does. While Halo is hidden for an hour, hidden for presenting or on a locked screen, there is no card.
    static func place(
        presentation: FloatingBarStateMap.Presentation, meetingOnNotch: Bool, metrics: NotchMetrics?,
        bar: (bar: CGRect, usable: CGRect)?
    ) -> Place? {
        switch presentation {
        case .yieldsToIsland:
            guard meetingOnNotch, let metrics else { return nil }
            return Place(anchor: .notch(metrics), visible: metrics.visibleFrame)
        case .shows:
            return bar.map { Place(anchor: .bar($0.bar), visible: $0.usable) }
        case .hidden, .presenting, .screenUnavailable, .captureOnly:
            return nil
        }
    }

    private func observe() {
        withObservationTracking {
            _ = deps.coordinator.showsLiveCaptions
            _ = deps.coordinator.activity
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
        refresh()
    }

    /// Shows, moves, updates or hides the card. The floating bar calls it whenever what the bar shows changed, on
    /// either surface.
    func refresh() {
        let coordinator = deps.coordinator
        guard coordinator.showsLiveCaptions, coordinator.activity.isOpen, let id = coordinator.currentMeetingID,
            let place = deps.place()
        else { return hide() }
        if meetingID != id {
            hide()
            meetingID = id
            coordinator.onCaption = { [weak self] track, update in self?.heard(track, update) }
        }
        guard let record else { return readMeeting(id) }
        let language = record.language.flatMap(DictationLanguage.init(rawValue:)) ?? .en
        let paused = if case .paused = coordinator.activity { true } else { false }
        let state = MeetingCaptionsState.make(
            tail, paused: paused, inPerson: record.inPerson, othersLabel: record.speakerOthers,
            language: MeetingPageModel.languageName(language, locale: deps.locale),
            support: deps.languageSupport(language))
        guard shown?.state != state || shown?.place != place else { return }
        shown = (state, place)
        let surface = surface ?? deps.makeSurface()
        self.surface = surface
        surface.show(state, at: place)
    }

    /// The meeting's call audio label or In person switch may have changed (its page): read them again.
    func detailsChanged() {
        if let meetingID { readMeeting(meetingID, again: true) }
    }

    private func languageChanged() {
        tail.clear()
        detailsChanged()
    }

    private func heard(_ track: MeetingTrack, _ update: LiveTranscriptUpdate) {
        tail.apply(
            speaker: track == .me ? .me : .others, confirmed: update.confirmed.map(\.text), volatile: update.volatile,
            at: deps.coordinator.elapsedMilliseconds)
        refresh()
    }

    private func readMeeting(_ id: String, again: Bool = false) {
        guard again || reading == nil else { return }
        reading?.cancel()
        reading = Task { [weak self, read = deps.meeting] in
            let record = await read(id)
            guard let self, !Task.isCancelled else { return }
            reading = nil
            guard meetingID == id, let record else { return }
            self.record = record
            refresh()
        }
    }

    /// The card goes and its words are forgotten; the coordinator stops handing any over.
    private func hide() {
        deps.coordinator.onCaption = nil
        tail.clear()
        meetingID = nil
        record = nil
        reading?.cancel()
        reading = nil
        guard shown != nil else { return }
        shown = nil
        surface?.hide()
    }

    #if DEBUG
        /// The words kept now, for the tests that nothing stays after the card hides.
        var keptRows: [MeetingCaptionTail.Row] { tail.rows }
    #endif
}

/// The card's panel. It never takes the keyboard or a click, and it stays under Halo's toasts and the notch, so an open
/// dial covers it. Screen sharing may still show it, like every Halo panel (docs/legal/privacy.md).
@MainActor final class MeetingCaptionsPanel: NSPanel, MeetingCaptionsSurface {
    /// One below the bar and the toasts (`.statusBar`, 25), above every ordinary window.
    static let cardLevel = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1)

    private let hosting: NSHostingView<MeetingCaptionsView>

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        hosting = NSHostingView(rootView: MeetingCaptionsView(state: MeetingCaptionsState(), hostMaterial: true))
        let size = CGSize(width: MeetingCaptionsFrame.width, height: 60)
        super.init(
            contentRect: FloatingBarFrame.panelFrame(around: CGRect(origin: .zero, size: size)),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        // AppKit resets the window level when it starts floating.
        level = Self.cardLevel
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        animationBehavior = .none
        sharingType = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        contentView = FloatingBarPanel.container(hosting: hosting, size: frame.size)
    }

    /// Draws `state` and takes its place. `avoidsToasts` is false only for the snapshots' small stand-in display.
    func render(_ state: MeetingCaptionsState, at place: MeetingCaptionsController.Place, avoidsToasts: Bool = true) {
        hosting.rootView = MeetingCaptionsView(state: state, hostMaterial: true)
        let margin = 2 * FloatingBarFrame.shadowMargin
        let size = CGSize(
            width: MeetingCaptionsFrame.width, height: ceil(hosting.fittingSize.height) - margin)
        let card = MeetingCaptionsFrame.frame(
            anchor: place.anchor, visible: place.visible, size: size,
            rightToLeft: hosting.userInterfaceLayoutDirection == .rightToLeft, avoidsToasts: avoidsToasts)
        setFrame(FloatingBarFrame.panelFrame(around: card), display: true)
    }

    func show(_ state: MeetingCaptionsState, at place: MeetingCaptionsController.Place) {
        render(state, at: place)
        guard !isVisible else { return }
        orderFrontRegardless()
        // Reduce Motion: the card is simply there.
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            alphaValue = 1
            return
        }
        alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = HaloTokens.Motion.quick
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1
        }
    }

    func hide() {
        orderOut(nil)
        // The words leave the view too.
        hosting.rootView = MeetingCaptionsView(state: MeetingCaptionsState(), hostMaterial: true)
    }
}
