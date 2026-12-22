import Foundation
import HaloCore
import HaloPlatform
import Observation
import Testing

@testable import Halo

/// Always-on over the app's observable parts (add-always-on tasks 5.1, 5.6 and 5.12): what the controller hears
/// without anyone calling it. No microphone, speech service, store or notification.
@MainActor @Suite struct AlwaysOnWiringTests {
    /// The app as the wiring reads it.
    @MainActor @Observable final class App {
        var language = DictationLanguage.en
        var speechReady = true
        var microphone = MicrophoneSelection.automatic
        var meeting = MeetingActivity.idle
        var meetingPassWaits = false
        @ObservationIgnored var input = AlwaysOnRig.builtIn
        @ObservationIgnored var transcribed: [String] = []
        @ObservationIgnored var toasts: [String] = []
    }

    private final class SilentMicrophone: MeetingMicSource {
        func startInput() throws {}
        func stopInput() {}
        func timedChunks() -> AsyncStream<TimedChunk> { AsyncStream { _ in } }
    }

    private final class NoSpeech: AlwaysOnSpeech {
        func beginSession(_ request: SpeechSessionRequest) async throws -> SpeechEngineID { .ultra }
        func appendAudioForUpdate(sessionID: UUID, samples: [Float]) async throws -> LiveTranscriptUpdate {
            LiveTranscriptUpdate(confirmed: [], volatile: "", speech: [])
        }
        func cancelSession(sessionID: UUID) async {}
    }

    private static func wiring(
        _ app: App, library: InMemoryAlwaysOnLibrary = InMemoryAlwaysOnLibrary(), suite: String,
        microphoneEvents: AsyncStream<MicrophoneCaptureEvent> = AsyncStream { _ in }
    ) -> AlwaysOnWiring {
        let settings = AlwaysOnSettings(defaults: UserDefaults(suiteName: suite)!, domain: suite)
        settings.recordConsent(at: Date(timeIntervalSince1970: 0))
        return AlwaysOnWiring(
            AlwaysOnWiring.Parts(
                settings: settings, library: library, termsAccepted: { true }, askForTerms: {},
                microphone: SilentMicrophone(),
                microphoneEvents: microphoneEvents, speech: NoSpeech(), language: { app.language },
                speechReady: { app.speechReady }, microphoneSetting: { app.microphone },
                environment: AlwaysOnEnvironment.Sources(
                    events: { AsyncStream { _ in } }, resolvedInput: { app.input }, microphoneAllowed: { true },
                    lid: { .open }, secureInput: { false }, freeSpace: { nil }, power: { .mains },
                    tick: { try await Task.sleep(for: .seconds(3_600)) }),
                route: OutputRouteObserver(onChange: { _ in }, latency: { 0 }), dictations: AsyncStream { _ in },
                meetingActivity: { app.meeting }, meetingPassWaits: { app.meetingPassWaits }, ownSounds: { [] },
                transcribe: { id in
                    app.transcribed.append(id)
                    library.setWaiting([])
                    return true
                },
                cancelTranscript: { _ in }, chord: { nil }, detector: { .installed }, downloadDetector: { true },
                openPolicy: {},
                toast: {
                    app.toasts.append($0.title)
                    return true
                }, retireToast: { _ in }, announce: { _ in }))
    }

    /// Runs `body` with a wiring over a defaults suite that is removed after it.
    private static func with(
        _ app: App, library: InMemoryAlwaysOnLibrary = InMemoryAlwaysOnLibrary(),
        microphoneEvents: AsyncStream<MicrophoneCaptureEvent> = AsyncStream { _ in },
        _ body: (AlwaysOnWiring) async throws -> Void
    ) async rethrows {
        let suite = "io.github.camkeith.halo.always-on-wiring-tests.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let wiring = wiring(app, library: library, suite: suite, microphoneEvents: microphoneEvents)
        wiring.start()
        try await body(wiring)
        wiring.controller.turnOff(from: .menu)
        await wiring.controller.settle()
    }

    @Test func theShortcutsReachTheController() async {
        await Self.with(App()) { wiring in
            #expect(wiring.controller.state == .off, "Start turned Always-on on")
            wiring.shortcutPressed(.pauseAlwaysOn)
            #expect(wiring.controller.state == .off)
            wiring.shortcutPressed(.toggleAlwaysOn)
            #expect(wiring.controller.state == .recording)
            wiring.shortcutPressed(.pauseAlwaysOn)
            #expect(wiring.controller.state == .paused([.owner]))
            wiring.shortcutPressed(.recordMeeting)
            #expect(wiring.controller.state == .paused([.owner]))
            wiring.shortcutPressed(.toggleAlwaysOn)
            #expect(wiring.controller.state == .off)
        }
    }

    @Test func itFollowsTheMeetingTheEngineAndTheMicrophonePicker() async {
        let app = App()
        await Self.with(app) { wiring in
            wiring.controller.turnOn(from: .menu)
            for _ in 0..<2 {
                app.meeting = .recording("m")
                #expect(await eventually { wiring.controller.state == .paused([.meeting]) })
                app.meeting = .processing("m")
                #expect(await eventually { wiring.controller.state == .recording })
            }
            app.speechReady = false
            #expect(await eventually { wiring.controller.state == .paused([.speechUnavailable]) })
            app.speechReady = true
            #expect(await eventually { wiring.controller.state == .recording })
            app.input = AlwaysOnRig.bluetooth
            app.microphone = .device(uid: AlwaysOnRig.bluetooth.uid)
            #expect(await eventually { wiring.controller.state == .paused([.bluetoothMicrophone]) })
        }
    }

    @Test func aLostInputPauses() async {
        let (events, continuation) = AsyncStream.makeStream(of: MicrophoneCaptureEvent.self)
        await Self.with(App(), microphoneEvents: events) { wiring in
            wiring.controller.turnOn(from: .menu)
            continuation.yield(.deviceChanged)
            continuation.yield(.noInputDevice)
            #expect(await eventually { wiring.controller.state == .paused([.microphoneUnavailable]) })
        }
    }

    /// An earlier run's conversations are transcribed once no meeting's pass waits, with Always-on off.
    @Test func waitingConversationsAreTakenUpAtLaunchAfterMeetings() async {
        let app = App()
        app.meetingPassWaits = true
        let library = InMemoryAlwaysOnLibrary()
        library.setWaiting([AlwaysOnWaitingConversation(id: "left", audioExpiresAt: .distantPast)])
        await Self.with(app, library: library) { wiring in
            try? await Task.sleep(for: .milliseconds(30))
            #expect(app.transcribed.isEmpty)
            app.meetingPassWaits = false
            #expect(await eventually { app.transcribed == ["left"] })
            #expect(wiring.controller.state == .off)
        }
        #expect(library.calls.contains(.retention(textSeconds: 90 * 86_400, audioSeconds: 86_400)))
    }
}
