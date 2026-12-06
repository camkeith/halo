#if DEBUG
    import AVFoundation
    import HaloCore
    import HaloPlatform

    /// Debug only: streams a 16 kHz mono WAV named by `-HaloTranscribeFile` to the speech service and writes the
    /// transcript to `<path>.txt` (add-speech-service D11). Launch arguments only, never `UserDefaults`.
    ///
    /// With `-HaloTranscribeInsert YES` each repetition's transcript also goes through the live `TextInserter` into
    /// the frontmost app and logs the D15 `dictation done` line, with `endToInsertMs` from `finishSession` to the
    /// verified insertion (add-dictation D16). `-HaloTranscribeInsertBundle <bundle id>` names the only app it may
    /// type into; any other frontmost app, and Halo itself, log `outcome=failed reason=wrongTarget` and get nothing.
    enum SpeechDebugTrigger {
        static func runIfRequested(client: SpeechServiceClient, dictation: DictationWiring?) async {
            let arguments = ProcessInfo.processInfo.arguments
            func value(_ name: String) -> String? {
                guard let index = arguments.firstIndex(of: name), arguments.indices.contains(index + 1) else {
                    return nil
                }
                return arguments[index + 1]
            }
            guard let path = value("-HaloTranscribeFile") else { return }
            guard let language = DictationLanguage(rawValue: value("-HaloTranscribeLanguage") ?? "en") else {
                HaloLog.speech.notice("debug transcribe failed: unknown language")
                return
            }
            guard let repetitions = Int(value("-HaloTranscribeRepeat") ?? "1"), repetitions > 0 else {
                HaloLog.speech.notice("debug transcribe failed: bad repeat count")
                return
            }
            let insert = value("-HaloTranscribeInsert") == "YES" ? dictation : nil
            let insertBundle = value("-HaloTranscribeInsertBundle")

            // Wait for a loading Parakeet model, so the run is not routed past it to a fallback. Each `prepare`
            // retries a missing model and reports it `.loading` again, so a ready Parakeet model also ends the wait.
            if language.isUltraLanguage {
                let parakeet: [SpeechEngineID] = [.ultra, .parakeetV2]
                let deadline = ContinuousClock.now + .seconds(180)
                while ContinuousClock.now < deadline, let status = try? await client.prepare(),
                    !parakeet.contains(where: { status.engines[$0] == .ready }),
                    parakeet.contains(where: { status.engines[$0] == .loading })
                {
                    try? await Task.sleep(for: .seconds(1))
                }
            }

            let samples: [Float]
            do {
                samples = try readSamples(path: path)
            } catch {
                HaloLog.speech.notice("debug transcribe failed: \(caseName(error), privacy: .public)")
                return
            }

            let chunkSize = SpeechAudioFormat.sampleRate / 10
            var text: String?
            for _ in 0..<repetitions {
                // Longer than the ANE's 9 to 11 s release, so every repetition starts cold (D11).
                try? await Task.sleep(for: .seconds(12))
                await client.prewarm(language)
                let sessionID = UUID()
                do {
                    _ = try await client.beginSession(SpeechSessionRequest(sessionID: sessionID, language: language))
                    for start in stride(from: 0, to: samples.count, by: chunkSize) {
                        if start > 0 { try? await Task.sleep(for: .milliseconds(100)) }
                        let chunk = Array(samples[start..<min(start + chunkSize, samples.count)])
                        await client.appendAudio(sessionID: sessionID, samples: chunk)
                    }
                    let finishStart = ContinuousClock.now
                    let transcript = try await client.finishSession(sessionID: sessionID)
                    text = transcript.text
                    if let insert {
                        await self.insert(transcript, finishStart: finishStart, bundle: insertBundle, through: insert)
                    }
                } catch {
                    HaloLog.speech.notice(
                        "debug transcribe failed: \(caseName(error), privacy: .public) language=\(language.rawValue, privacy: .public)"
                    )
                }
            }
            guard let text else { return }
            do {
                try text.write(to: URL(filePath: path + ".txt"), atomically: true, encoding: .utf8)
            } catch {
                HaloLog.speech.notice("debug transcribe write failed: \(caseName(error), privacy: .public)")
            }
        }

        /// Inserts one repetition's transcript into the frontmost app and logs its `dictation done` line.
        private static func insert(
            _ transcript: Transcript, finishStart: ContinuousClock.Instant, bundle: String?,
            through dictation: DictationWiring
        ) async {
            func log(_ outcome: (outcome: String, reason: String), _ insertion: InsertionResult?, _ end: Int?) {
                let line = DictationController.doneLine(
                    mode: .pushToTalk, outcome: outcome, insertion: insertion, engine: transcript.engine,
                    audioMilliseconds: transcript.audioMilliseconds, endToInsertMilliseconds: end, pauses: 0)
                HaloLog.app.notice("\(line, privacy: .public)")
            }
            guard let app = FrontmostApp.current(), app.pid != ProcessInfo.processInfo.processIdentifier,
                bundle == nil || app.bundleID == bundle
            else { return log(("failed", "wrongTarget"), nil, nil) }
            let words = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty else { return log(DictationController.codes(.failed(.nothingHeard)), nil, nil) }
            let target = await InsertionTarget.capture(
                app: app, readFocus: DictationWiring.typingAllowed(app), accessibility: dictation.accessibility)
            var landedAt: ContinuousClock.Instant?
            let result = await dictation.inserter.insert(words, into: target) { _ in landedAt = .now }
            let end = landedAt.map { milliseconds(finishStart.duration(to: $0)) }
            log(DictationController.codes(result.outcome), result, end)
        }

        private static func milliseconds(_ duration: Duration) -> Int {
            let parts = duration.components
            return Int((Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15).rounded())
        }

        private struct UnsupportedFormat: Error {}

        /// The file's samples; anything but 16 kHz mono is refused.
        private static func readSamples(path: String) throws -> [Float] {
            let file = try AVAudioFile(forReading: URL(filePath: path))
            let format = file.processingFormat
            guard format.sampleRate == Double(SpeechAudioFormat.sampleRate), format.channelCount == 1,
                let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length))
            else { throw UnsupportedFormat() }
            try file.read(into: buffer)
            guard let channel = buffer.floatChannelData?[0] else { throw UnsupportedFormat() }
            return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        }

        /// The error's case or type, never its message (which can carry a path or text).
        private static func caseName(_ error: any Error) -> String {
            let mirror = Mirror(reflecting: error)
            if mirror.displayStyle == .enum {
                return mirror.children.first?.label ?? String(describing: error)
            }
            let nsError = error as NSError
            return "\(type(of: error)) \(nsError.domain) \(nsError.code)"
        }
    }
#endif
