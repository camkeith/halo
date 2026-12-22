import AppKit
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
        var ownSounds: Set<AlwaysOnOwnSound> = []
        @ObservationIgnored var input = AlwaysOnRig.builtIn
        @ObservationIgnored var headphones = false
        @ObservationIgnored var lowPower = false
        @ObservationIgnored var lowPowerReads = 0
        @ObservationIgnored var transcribed: [String] = []
        @ObservationIgnored var toasts: [String] = []
        /// Each opening and closing of the microphone, in order.
        @ObservationIgnored let microphoneUse = AlwaysOnOrder()
        @ObservationIgnored let dictations = AsyncStream.makeStream(of: DictationSignal.self)
        @ObservationIgnored let workspace = NotificationCenter()
        @ObservationIgnored let center = NotificationCenter()
        /// True: recorders are fakes, kept here, and `conversationEnded` is what they call after a conversation.
        @ObservationIgnored let fakesRecorders: Bool
        @ObservationIgnored var recorders: [FakeAlwaysOnRecorder] = []
        @ObservationIgnored var conversationEnded: @MainActor () -> Void = {}

        init(fakesRecorders: Bool = false) { self.fakesRecorders = fakesRecorders }
    }

    private final class SilentMicrophone: MeetingMicSource {
        private let use: AlwaysOnOrder

        init(_ use: AlwaysOnOrder) { self.use = use }

        func startInput() throws { use.note("open") }
        func stopInput() { use.note("close") }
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
        var parts = AlwaysOnWiring.Parts(
            settings: settings, library: library, termsAccepted: { true }, askForTerms: {},
            microphone: SilentMicrophone(app.microphoneUse),
            microphoneEvents: microphoneEvents, speech: NoSpeech(), language: { app.language },
            speechReady: { app.speechReady }, microphoneSetting: { app.microphone },
            environment: AlwaysOnEnvironment.Sources(
                events: { AsyncStream { _ in } }, resolvedInput: { app.input }, microphoneAllowed: { true },
                lid: { .open }, secureInput: { false }, freeSpace: { nil }, power: { .mains },
                tick: { try await Task.sleep(for: .seconds(3_600)) }),
            route: OutputRouteObserver(onChange: { _ in }, latency: { 0 }), dictations: app.dictations.stream,
            meetingActivity: { app.meeting }, meetingPassWaits: { app.meetingPassWaits },
            ownSounds: { app.ownSounds },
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
            }, retireToast: { _ in }, announce: { _ in })
        parts.onHeadphones = { _ in app.headphones }
        parts.lowPower = {
            app.lowPowerReads += 1
            return app.lowPower
        }
        parts.workspaceNotifications = app.workspace
        parts.notifications = app.center
        if app.fakesRecorders {
            parts.makeRecorder = { _, _, _, ended in
                app.conversationEnded = ended
                let recorder = FakeAlwaysOnRecorder()
                app.recorders.append(recorder)
                return recorder
            }
        }
        return AlwaysOnWiring(parts)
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

    /// Without its signals a dictation would be kept a second time, as something overheard.
    @Test func aDictationReachesTheRecorder() async {
        let app = App(fakesRecorders: true)
        await Self.with(app) { wiring in
            wiring.controller.turnOn(from: .menu)
            await wiring.controller.settle()
            let id = UUID()
            app.dictations.continuation.yield(.keyDown(sessionID: id, uptimeNanoseconds: 1))
            #expect(await eventually { app.recorders.first?.keyDowns == [id] })
        }
    }

    /// What Halo plays is muted while it comes out of the speakers. On headphones it is not in the room.
    @Test func itsOwnSoundsAreMutedOnlyOnSpeakers() async {
        let app = App(fakesRecorders: true)
        await Self.with(app) { wiring in
            wiring.controller.turnOn(from: .menu)
            await wiring.controller.settle()
            app.ownSounds = [.meetingPlayer]
            #expect(await eventually { app.recorders.first?.ownSounds == [true] })
            app.headphones = true
            wiring.outputRouteChanged()
            await wiring.controller.settle()
            #expect(app.recorders.first?.ownSounds == [true, false])
            app.headphones = false
            wiring.outputRouteChanged()
            app.ownSounds = []
            #expect(await eventually { app.recorders.first?.ownSounds == [true, false, true, false] })
        }
    }

    @Test func theOutputRouteDecidesWhetherACallPauses() async {
        let app = App()
        await Self.with(app) { wiring in
            wiring.controller.turnOn(from: .menu)
            var call = CallActivity.idle
            call.inputAndOutput = [
                AudioProcess(objectID: 1, pid: 1, bundleID: "test.call", runsInput: true, runsOutput: true)
            ]
            call.headphones = true
            wiring.controller.callActivityChanged(call)
            #expect(wiring.controller.state == .recording)
            wiring.outputRouteChanged()
            #expect(wiring.controller.state == .paused([.callOnSpeakers]))
            app.headphones = true
            wiring.outputRouteChanged()
            #expect(wiring.controller.state == .recording)
        }
    }

    /// The environment hears of sleep too, a turn later; here only the notification itself says it.
    @Test func sleepPausesAsItIsPosted() async {
        let app = App()
        await Self.with(app) { wiring in
            wiring.controller.turnOn(from: .menu)
            app.workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
            #expect(await eventually { wiring.controller.state == .paused([.asleep]) })
        }
    }

    /// A pause that lands while the recorder is on its way to the microphone: it never opens after the pause.
    @Test func aPauseWhileTheRecorderStartsNeverOpensTheMicrophoneAfterwards() async {
        for turns in 0..<12 {
            let app = App()
            await Self.with(app) { wiring in
                wiring.controller.turnOn(from: .menu)
                for _ in 0..<turns {
                    await Task.yield()
                    // Holds the main actor, so an opening that is on its way waits behind the pause.
                    usleep(2_000)
                }
                app.microphoneUse.note("pause")
                wiring.controller.pause(from: .menu)
                await wiring.controller.settle()
                let use = app.microphoneUse.all
                #expect(use.drop { $0 != "pause" }.contains("open") == false, "after \(turns) turns: \(use)")
                wiring.controller.resume(from: .menu)
                await wiring.controller.settle()
                #expect(app.microphoneUse.all.last == "open", "Resume left the microphone closed")
            }
        }
    }

    @Test func aFinishedConversationStartsItsTranscript() async {
        let app = App(fakesRecorders: true)
        let library = InMemoryAlwaysOnLibrary()
        await Self.with(app, library: library) { wiring in
            wiring.controller.turnOn(from: .menu)
            #expect(await eventually { library.waitingReads == 1 })
            library.setWaiting([AlwaysOnWaitingConversation(id: "ended", audioExpiresAt: .distantPast)])
            app.conversationEnded()
            #expect(await eventually { app.transcribed == ["ended"] })
        }
    }

    @Test func theEndOfLowPowerModeStartsTheTranscriptThatWaited() async {
        let app = App()
        app.lowPower = true
        let library = InMemoryAlwaysOnLibrary()
        library.setWaiting([
            AlwaysOnWaitingConversation(id: "waited", audioExpiresAt: Date().addingTimeInterval(86_400))
        ])
        await Self.with(app, library: library) { _ in
            #expect(await eventually { app.lowPowerReads == 1 })
            #expect(app.transcribed.isEmpty)
            app.lowPower = false
            app.center.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
            #expect(await eventually { app.transcribed == ["waited"] })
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
