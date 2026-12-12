#if DEBUG
    import Foundation
    import HaloCore
    import HaloPlatform
    import Synchronization
    import Testing

    @testable import Halo

    /// `G0_LOAD=meeting` (add-meeting-capture D20, task 11.3) with a fake speech service: the plan accepts it, the
    /// load records both tracks through live sessions and ends them, and each decoded live window is one step.
    @Suite @MainActor struct G0MeetingLoadTests {
        /// Answers every update at once; counts the samples per track.
        final class CountingCaptioner: MeetingCaptioner {
            func update(_ track: MeetingTrack, samples: [Float], at index: Int) async -> LiveTranscriptUpdate? {
                LiveTranscriptUpdate(confirmed: [], volatile: "", speech: [])
            }
        }

        @Test func thePlanAcceptsTheMeetingLoad() throws {
            let json = """
                {"fixtures": ["/tmp/g0/10s.wav"], "pairs": 2, "load": "meeting", "gapMilliseconds": 0,
                 "output": "/tmp/g0/g0.jsonl"}
                """
            #expect(try G0Plan.read(Data(json.utf8)).load == "meeting")
            #expect(G0Plan.makeLoad("meeting") == nil)
            #expect(G0Plan.makeLoad("meeting", speech: FakeMeetingSpeech(), fixture: [0.1])?.name == "meeting")
        }

        @Test func oneStepPerDecodedWindow() async {
            let timer = WindowTimer(CountingCaptioner())
            let second = [Float](repeating: 0.1, count: SpeechAudioFormat.sampleRate)
            // Windows decode at 13 s and every 11 s after: 13 and 24 s in the first 30 s, on each track.
            for index in 0..<30 {
                _ = await timer.update(.me, samples: second, at: index * SpeechAudioFormat.sampleRate)
                _ = await timer.update(.others, samples: second, at: index * SpeechAudioFormat.sampleRate)
            }
            #expect(timer.steps().count == 4)
            // A resume's 22 s of zeros arrive in one update: two windows (35 and 46 s), its time split between them.
            _ = await timer.update(.me, samples: [Float](repeating: 0, count: 22 * 16_000), at: 30 * 16_000)
            #expect(timer.steps().count == 6)
            timer.reset()
            #expect(timer.steps().isEmpty)
            #expect(WindowTimer.windows(13 * 16_000 - 1) == 0)
            #expect(WindowTimer.windows(13 * 16_000) == 1)
            #expect(WindowTimer.windows(24 * 16_000) == 2)
        }

        @Test func theLoadRecordsBothTracksThroughLiveSessionsAndEndsThem() async throws {
            let speech = FakeMeetingSpeech()
            let fixture = (0..<16_000).map { Float(sin(Double($0) * 0.05)) * 0.2 }
            let load = MeetingLoad(speech: speech, fixture: fixture)
            await load.start()
            #expect(
                await eventually {
                    !speech.liveBegins(.me).isEmpty && !speech.liveBegins(.others).isEmpty
                })
            await load.stop()
            // Paused between trials: the sessions stay open for the next trial.
            #expect(speech.snapshot.finished.isEmpty)
            #expect(load.steps().isEmpty)
            await load.start()
            await load.stop()
            await load.finish()
            #expect(Set(speech.snapshot.finished.map(\.track)) == [.me, .others])
            #expect(speech.snapshot.finished.allSatisfy { $0.kind == .meetingLive })
            #expect(speech.liveBegins(.me).count == 1)
        }
    }
#endif
