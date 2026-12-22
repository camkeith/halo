import AppKit
import HaloCore
import HaloPlatform
import HaloUI
import Observation

/// Always-on over the app's live parts (add-always-on tasks 5.1 to 5.3 and 5.12): the controller, the consent sheet,
/// the transcripts and the Settings pane's model. The app delegate makes one once the library opened, only when
/// `AlwaysOnOffer.isEnabled`, and passes on the two things its own loops hear: call activity and the output route.
@MainActor final class AlwaysOnWiring {
    struct Parts {
        var settings: AlwaysOnSettings
        var library: any AlwaysOnLibrary
        var termsAccepted: @MainActor () -> Bool
        var askForTerms: @MainActor () -> Void
        /// The hub's `.standing` client and its events.
        var microphone: any MeetingMicSource
        var microphoneEvents: AsyncStream<MicrophoneCaptureEvent>
        var speech: any AlwaysOnSpeech
        /// The main dictation language (observable).
        var language: @MainActor @Sendable () -> DictationLanguage
        /// An engine serves the language and the voice detector is installed (observable).
        var speechReady: @MainActor () -> Bool
        /// The microphone Halo's picker names (observable).
        var microphoneSetting: @MainActor () -> MicrophoneSelection
        var environment: AlwaysOnEnvironment.Sources
        /// Caches the output's latency, so an own-sound stop reads no Core Audio property (D6.9).
        var route: OutputRouteObserver
        /// Halo's output plays on headphones, not in the room.
        var onHeadphones: @MainActor (OutputRouteObserver) -> Bool = { $0.route == .headphones }
        /// Key-downs and settles, with those not settled yet replayed.
        var dictations: AsyncStream<DictationSignal>
        var meetingActivity: @MainActor () -> MeetingActivity
        /// A meeting's transcript pass runs or waits (observable).
        var meetingPassWaits: @MainActor () -> Bool
        /// The recordings and replies Halo plays now (observable).
        var ownSounds: @MainActor () -> Set<AlwaysOnOwnSound>
        /// One conversation's final pass, and how to stop it.
        var transcribe: @MainActor (String) async -> Bool
        var cancelTranscript: @MainActor (String) -> Void
        /// The On or Off chord as menus show it, nil when the owner cleared it.
        var chord: @MainActor () -> String?
        /// The voice detector's state, and its download.
        var detector: @MainActor () -> AlwaysOnConsentState.Detector
        var downloadDetector: @MainActor () async -> Bool
        var openPolicy: @MainActor () -> Void
        var toast: @MainActor (NoticeCenter.FeatureToast) -> Bool
        var retireToast: @MainActor (String) -> Void
        var announce: @MainActor (String) -> Void
        var lowPower: @MainActor () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled }
        /// Where macOS says that the Mac goes to sleep, and that Low Power Mode changed.
        var workspaceNotifications = NSWorkspace.shared.notificationCenter
        var notifications = NotificationCenter.default
        /// Makes a recorder that calls the closure after each conversation it ended.
        var makeRecorder:
            @MainActor (
                RecorderParts, any AlwaysOnLibrary, AlwaysOnRewrites, @escaping @MainActor @Sendable () -> Void
            ) -> any AlwaysOnRecording = { AlwaysOnWiring.recorder($0, library: $1, rewrites: $2, ended: $3) }
    }

    let controller: AlwaysOnController
    let settings: AlwaysOnSettingsModel
    let consent = AlwaysOnConsentWindowController()
    private let transcripts: AlwaysOnTranscripts
    private let parts: Parts
    private var tasks: [Task<Void, Never>] = []
    private var observers: [(NotificationCenter, any NSObjectProtocol)] = []

    init(_ parts: Parts) {
        self.parts = parts
        let settings = parts.settings
        let transcripts = AlwaysOnTranscripts(
            .init(
                library: parts.library, transcribe: parts.transcribe, cancel: parts.cancelTranscript,
                meetingWaits: parts.meetingPassWaits, lowPower: parts.lowPower,
                log: { HaloLog.app.notice("\($0, privacy: .public)") }))
        self.transcripts = transcripts
        let rewrites = AlwaysOnRewrites()
        let microphone = StandingMicrophone(parts.microphone)
        let recorder = RecorderParts(
            settings: settings, microphone: microphone, speech: parts.speech, language: parts.language,
            route: parts.route)
        let consent = consent
        let controller = AlwaysOnController(
            .init(
                settings: settings, environment: AlwaysOnEnvironment(sources: parts.environment),
                library: { parts.library }, termsAccepted: parts.termsAccepted, askForTerms: parts.askForTerms,
                speechReady: parts.speechReady,
                makeRecorder: { library in
                    microphone.allow()
                    return parts.makeRecorder(recorder, library, rewrites) { transcripts.update() }
                },
                dropDemand: { microphone.drop() }, rewrites: rewrites,
                showConsent: { agreed in
                    consent.show(
                        text: settings.consentText(chord: parts.chord()), detector: parts.detector,
                        download: parts.downloadDetector, accepted: agreed)
                },
                toast: parts.toast, retireToast: parts.retireToast, announce: parts.announce))
        self.controller = controller
        self.settings = AlwaysOnSettingsModel(
            settings: settings, controller: { [weak controller] in controller }, openPolicy: parts.openPolicy)
    }

    isolated deinit {
        for task in tasks { task.cancel() }
        for (center, token) in observers { center.removeObserver(token) }
    }

    /// Applies the keep windows, takes up the transcripts an earlier run left, listens to the app, and returns to
    /// the state the owner chose (D4).
    func start() {
        settings.library = parts.library
        let settings = settings
        Task { await settings.apply() }
        let dictations = parts.dictations
        let microphone = parts.microphoneEvents
        tasks = [
            Task { [weak controller] in
                for await signal in dictations { controller?.dictationSignal(signal) }
            },
            Task { [weak controller] in
                for await event in microphone where event == .noInputDevice { controller?.microphoneLost() }
            },
        ]
        outputRouteChanged()
        observe(parts.meetingActivity) { $0.controller.meetingActivityChanged($1) }
        observe(parts.microphoneSetting) { wiring, _ in wiring.controller.microphoneSelectionChanged() }
        let parts = parts
        let needs: @MainActor () -> SpeechNeeds = {
            SpeechNeeds(language: parts.language(), ready: parts.speechReady())
        }
        observe(needs) { wiring, _ in wiring.controller.speechReadinessChanged() }
        observe(parts.ownSounds) { wiring, _ in wiring.ownSoundsChanged() }
        observe(parts.meetingPassWaits) { wiring, _ in wiring.transcripts.update() }
        listen(parts.workspaceNotifications, NSWorkspace.willSleepNotification) { $0.controller.systemWillSleep() }
        listen(parts.notifications, .NSProcessInfoPowerStateDidChange) { $0.transcripts.update() }
        controller.restore()
    }

    /// The output route changed: a call or a sound of Halo's own on headphones is not in the room.
    func outputRouteChanged() {
        controller.outputRouteChanged(headphones: parts.onHeadphones(parts.route))
        ownSoundsChanged()
    }

    /// The chord's action (D11). Only the controller may start a recording (lint guard `alwaysOnStart`).
    func shortcutPressed(_ action: ShortcutAction) {
        switch action {
        case .toggleAlwaysOn: controller.toggle(from: .shortcut)
        case .pauseAlwaysOn: controller.togglePause(from: .shortcut)
        default: break
        }
    }

    /// A take of Teach Halo Your Words began or ended. The person speaks it, so headphones change nothing.
    func calibration(listening: Bool) { controller.ownSound(.calibration, playing: listening) }

    /// On headphones nothing Halo plays reaches the microphone.
    private func ownSoundsChanged() {
        let sounds = parts.onHeadphones(parts.route) ? [] : parts.ownSounds()
        for sound in AlwaysOnOwnSound.allCases where sound != .calibration {
            controller.ownSound(sound, playing: sounds.contains(sound))
        }
    }

    /// The `.standing` client, shut from the instant the controller drops its demand until the next recorder is made.
    /// A recorder that was still on its way to `startInput()` when Off, a pause or sleep came would open the
    /// microphone after it.
    @MainActor private final class StandingMicrophone: MeetingMicSource {
        private let client: any MeetingMicSource
        private var allowed = false

        init(_ client: any MeetingMicSource) { self.client = client }

        func allow() { allowed = true }

        func drop() {
            allowed = false
            client.stopInput()
        }

        func startInput() throws {
            guard allowed else { throw CancellationError() }
            try client.startInput()
        }

        func stopInput() { client.stopInput() }

        nonisolated func timedChunks() -> AsyncStream<TimedChunk> { client.timedChunks() }
    }

    /// What a recorder is made from.
    struct RecorderParts {
        var settings: AlwaysOnSettings
        var microphone: any MeetingMicSource
        var speech: any AlwaysOnSpeech
        var language: @MainActor @Sendable () -> DictationLanguage
        var route: OutputRouteObserver
        var timebase = MachTimebase.live
        var hostNow: @Sendable () -> UInt64 = { mach_absolute_time() }
    }

    /// The recorder over the standing client, the voice detector and the library (task 5.12): it shares the
    /// controller's late zeroing and reads the route observer's cached latency.
    static func recorder(
        _ parts: RecorderParts, library: any AlwaysOnLibrary, rewrites: AlwaysOnRewrites,
        ended: @escaping @MainActor @Sendable () -> Void
    ) -> AlwaysOnRecorder {
        let language = parts.language
        let settings = parts.settings
        let route = parts.route
        let options: @MainActor @Sendable () -> AlwaysOnConversationOptions = {
            AlwaysOnConversationOptions(
                language: language().rawValue, textSeconds: settings.textRetention.seconds,
                audioSeconds: settings.audioRetention.seconds)
        }
        return AlwaysOnRecorder(
            AlwaysOnRecorder.Dependencies(
                source: parts.microphone,
                detector: AlwaysOnSpeechDetector(speech: parts.speech, language: { await language() }),
                sink: AlwaysOnJournalSink(
                    library: library, options: { await options() }, ended: { _ in Task { await ended() } },
                    timebase: parts.timebase, hostNow: parts.hostNow),
                timebase: parts.timebase, rewrites: rewrites, outputLatency: { route.outputLatency }))
    }

    // MARK: Listening

    private struct SpeechNeeds: Equatable {
        var language: DictationLanguage
        var ready: Bool
    }

    /// Calls `changed` now, and again whenever `read` answers something else.
    private func observe<Value: Equatable>(
        _ read: @escaping @MainActor () -> Value, last: Value? = nil,
        _ changed: @escaping @MainActor (AlwaysOnWiring, Value) -> Void
    ) {
        let latest = Latest<Value>()
        let value = withObservationTracking(read) { [weak self] in
            Task { @MainActor in self?.observe(read, last: latest.value, changed) }
        }
        latest.value = value
        if value != last { changed(self, value) }
    }

    @MainActor private final class Latest<Value> {
        var value: Value?
    }

    private func listen(
        _ center: NotificationCenter, _ name: Notification.Name, _ heard: @escaping @MainActor (AlwaysOnWiring) -> Void
    ) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self { heard(self) }
            }
        }
        observers.append((center, token))
    }
}
