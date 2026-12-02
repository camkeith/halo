#if DEBUG
    import AVFoundation
    import HaloCore

    /// Debug only: streams a 16 kHz mono WAV named by `-HaloTranscribeFile` to the speech service and writes the
    /// transcript to `<path>.txt` (add-speech-service D11). Launch arguments only, never `UserDefaults`.
    enum SpeechDebugTrigger {
        static func runIfRequested(client: SpeechServiceClient) async {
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
                    text = try await client.finishSession(sessionID: sessionID).text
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
