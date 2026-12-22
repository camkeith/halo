import HaloPlatform
import Testing

@testable import Halo

/// The `.standing` microphone behind `AlwaysOnWiring`'s gate (add-always-on D20), with a recorder that reaches
/// `startInput()` and its own stop only when the test says so.
@MainActor @Suite struct AlwaysOnMicrophoneGateTests {
    private final class Latch: Sendable {
        private let pair = AsyncStream.makeStream(of: Void.self)

        func open() {
            pair.continuation.yield()
            pair.continuation.finish()
        }

        func wait() async { for await _ in pair.stream { return } }
    }

    private final class LateRecorder: AlwaysOnRecording {
        let events: AsyncStream<AlwaysOnRecorderEvent>
        let mayOpen = Latch()
        let mayClose = Latch()
        private let continuation: AsyncStream<AlwaysOnRecorderEvent>.Continuation
        private let microphone: any MeetingMicSource

        init(_ microphone: any MeetingMicSource) {
            self.microphone = microphone
            (events, continuation) = AsyncStream.makeStream(of: AlwaysOnRecorderEvent.self)
        }

        func start() async throws {
            await mayOpen.wait()
            try await MainActor.run { try microphone.startInput() }
        }

        func stop(at hostTime: UInt64, signalsDelivered: Bool) async {
            continuation.finish()
            await mayClose.wait()
            await MainActor.run { microphone.stopInput() }
        }

        func dictation(_ signal: DictationSignal, at hostTime: UInt64) async {}
        func ownSound(playing: Bool, at hostTime: UInt64) async {}
    }

    @MainActor private final class Recorders {
        var all: [LateRecorder] = []
    }

    /// `body` gets a wiring that is on, whose first recorder has not reached the microphone.
    private static func withLateRecorders(
        _ body: @MainActor (AlwaysOnWiring, AlwaysOnOrder, Recorders) async -> Void
    ) async {
        let app = AlwaysOnWiringTests.App()
        let recorders = Recorders()
        await AlwaysOnWiringTests.with(
            app,
            change: { parts in
                parts.makeRecorder = { made, _, _, _ in
                    let recorder = LateRecorder(made.microphone)
                    recorders.all.append(recorder)
                    return recorder
                }
            },
            { wiring in
                wiring.controller.turnOn(from: .menu)
                await body(wiring, app.microphoneUse, recorders)
                // Nothing waits for a latch when the wiring turns off.
                for recorder in recorders.all {
                    recorder.mayOpen.open()
                    recorder.mayClose.open()
                }
            })
    }

    @Test(arguments: ["pause", "off", "sleep"]) func aStopThatComesFirstKeepsTheMicrophoneShut(how: String) async {
        await Self.withLateRecorders { wiring, use, recorders in
            for _ in 0..<20 { await Task.yield() }
            switch how {
            case "pause": wiring.controller.pause(from: .menu)
            case "off": wiring.controller.turnOff(from: .menu)
            default: wiring.controller.systemWillSleep()
            }
            recorders.all[0].mayOpen.open()
            recorders.all[0].mayClose.open()
            await wiring.controller.settle()
            #expect(!use.all.contains("open"), "\(how): \(use.all)")
        }
    }

    /// Off shuts the input at once, not when the recorder's own stop gets there.
    @Test func offClosesTheMicrophoneBeforeTheRecorderStops() async {
        await Self.withLateRecorders { wiring, use, recorders in
            recorders.all[0].mayOpen.open()
            await wiring.controller.settle()
            #expect(use.all == ["open"])
            wiring.controller.turnOff(from: .menu)
            #expect(use.all == ["open", "close"])
        }
    }

    /// Pause and Resume while the first recorder is still on its way: it ends recording, with the input open.
    @Test func pauseAndResumeDuringAStartEndsOpen() async {
        await Self.withLateRecorders { wiring, use, recorders in
            for _ in 0..<20 { await Task.yield() }
            wiring.controller.pause(from: .menu)
            wiring.controller.resume(from: .menu)
            #expect(recorders.all.count == 2)
            for recorder in recorders.all { recorder.mayOpen.open() }
            recorders.all[0].mayClose.open()
            await wiring.controller.settle()
            #expect(use.all.last == "open", "\(use.all)")
            #expect(wiring.controller.state == .recording)
        }
    }
}
