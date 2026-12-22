#if DEBUG
    import AppKit
    import AVFoundation
    import HaloCore
    import HaloPlatform

    /// Debug only: streams a 16 kHz mono WAV named by `-HaloTranscribeFile` to the speech service, cleans each
    /// transcript with `DictationCleanup.run` (no caret context, the app's cleanup settings) and writes the cleaned
    /// text to `<path>.txt` (add-speech-service D11, add-dictation-cleanup D9). Each repetition logs
    /// `transcribe file cleanup=<route> cleanupReason=<code> cleanupTrip=<code|none> cleanupMs=<n|none>`, codes only.
    /// Launch arguments only, never `UserDefaults`.
    ///
    /// With `-HaloTranscribeInsert YES` each repetition's cleaned text also goes through the live `TextInserter` into
    /// the frontmost app and logs the D15 `dictation done` line, with `endToInsertMs` from `finishSession` to the
    /// verified insertion (add-dictation D16); cleanup is then routed for the frontmost app. `-HaloTranscribeInsertBundle <bundle id>` names the only app it may
    /// type into; any other frontmost app, and Halo itself, log `outcome=failed reason=wrongTarget` and get nothing.
    /// The latency recipe also passes its private scratch path and file identity. This selects the AX-only route.
    enum SpeechDebugTrigger {
        static func runIfRequested(client: SpeechServiceClient, dictation: DictationWiring) async {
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
            let insert = value("-HaloTranscribeInsert") == "YES"
            let insertBundle = value("-HaloTranscribeInsertBundle")
            let scratch: (document: DebugScratchDocument, pid: pid_t)?
            let scratchFlags = [
                "-HaloTranscribeInsertDocument", "-HaloTranscribeInsertDocumentIdentity",
                "-HaloTranscribeInsertDirectoryIdentity", "-HaloTranscribeInsertRefusal",
                "-HaloTranscribeInsertRefusalIdentity",
            ]
            if insert, scratchFlags.contains(where: arguments.contains) {
                let scratchPath = value("-HaloTranscribeInsertDocument")
                let directoryIdentity = value("-HaloTranscribeInsertDirectoryIdentity")
                let refusal: DebugScratchRefusal? =
                    if let scratchPath, let directoryIdentity,
                        let path = value("-HaloTranscribeInsertRefusal"),
                        let identity = value("-HaloTranscribeInsertRefusalIdentity")
                    {
                        DebugScratchRefusal(
                            path: path, identity: identity, scratchPath: scratchPath,
                            directoryIdentity: directoryIdentity)
                    } else {
                        nil
                    }
                let editors = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TextEdit")
                guard refusal != nil, insertBundle == "com.apple.TextEdit", editors.count == 1,
                    let editor = editors.first,
                    let scratchPath, let directoryIdentity,
                    let identity = value("-HaloTranscribeInsertDocumentIdentity"),
                    let document = DebugScratchDocument(
                        path: scratchPath, identity: identity, directoryIdentity: directoryIdentity)
                else {
                    HaloLog.speech.notice("debug transcribe failed: wrongTarget")
                    do {
                        if try refusal?.report() != true {
                            HaloLog.speech.notice("debug transcribe refusal marker unavailable")
                        }
                    } catch {
                        HaloLog.speech.notice(
                            "debug transcribe refusal write failed: \(caseName(error), privacy: .public)")
                    }
                    return
                }
                scratch = (document, editor.processIdentifier)
            } else {
                scratch = nil
            }

            // Wait for a loading Parakeet model, so the run is not routed past it to a fallback, and for a loading
            // cleanup model, so cleanup is not routed to the rules. Each `prepare` retries a missing model and reports
            // it `.loading` again, so a ready model also ends the wait.
            let parakeet: [SpeechEngineID] = [.ultra, .parakeetV2]
            let deadline = ContinuousClock.now + .seconds(180)
            while ContinuousClock.now < deadline, let status = try? await client.prepare(),
                (language.isUltraLanguage && !parakeet.contains(where: { status.engines[$0] == .ready })
                    && parakeet.contains(where: { status.engines[$0] == .loading }))
                    || status.cleanup == .loading
            {
                try? await Task.sleep(for: .seconds(1))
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
                    let target = insert ? FrontmostApp.current() : nil
                    let cleaned = await DictationCleanup.run(
                        text: transcript.text, language: transcript.language, bundleID: target?.bundleID,
                        context: nil, settings: dictation.cleanupSettings, cleaner: dictation.cleaner,
                        lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled, clock: SystemInsertionClock())
                    HaloLog.speech.notice("\(fileLine(cleaned), privacy: .public)")
                    text = cleaned.text
                    if insert {
                        await self.insert(
                            transcript, cleaned: cleaned, target: target, finishStart: finishStart,
                            bundle: insertBundle, scratch: scratch, through: dictation)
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

        /// The per-repetition cleanup line: codes and milliseconds only, never the text (add-dictation-cleanup D9).
        static func fileLine(_ cleaned: CleanedTranscript) -> String {
            "transcribe file cleanup=\(cleaned.route.rawValue) cleanupReason=\(cleaned.reason.rawValue)"
                + " cleanupTrip=\(cleaned.trip?.rawValue ?? "none")"
                + " cleanupMs=\(cleaned.milliseconds.map(String.init) ?? "none")"
        }

        /// Inserts one repetition's cleaned text into the frontmost app read before cleanup, and logs its
        /// `dictation done` line.
        private static func insert(
            _ transcript: Transcript, cleaned: CleanedTranscript, target app: FrontmostApp?,
            finishStart: ContinuousClock.Instant, bundle: String?,
            scratch: (document: DebugScratchDocument, pid: pid_t)?,
            through dictation: DictationWiring
        ) async {
            func log(_ outcome: (outcome: String, reason: String), _ insertion: InsertionResult?, _ end: Int?) {
                let line = DictationController.doneLine(
                    mode: .pushToTalk, outcome: outcome, insertion: insertion, engine: transcript.engine,
                    audioMilliseconds: transcript.audioMilliseconds, endToInsertMilliseconds: end, pauses: 0,
                    cleanup: cleaned)
                HaloLog.app.notice("\(line, privacy: .public)")
            }
            guard let app, app.pid != ProcessInfo.processInfo.processIdentifier,
                bundle == nil || app.bundleID == bundle
            else { return log(("failed", "wrongTarget"), nil, nil) }
            let words = cleaned.text
            guard !words.isEmpty else { return log(DictationController.codes(.failed(.nothingHeard)), nil, nil) }
            let target = await InsertionTarget.capture(
                app: app, readFocus: DictationWiring.typingAllowed(app), accessibility: dictation.accessibility)
            if let scratch {
                guard app.pid == scratch.pid else { return log(("failed", "wrongTarget"), nil, nil) }
                let result = await dictation.inserter.insertInScratch(words, target: target) { token in
                    await dictation.accessibility.writeToScratch(
                        words, token: token, pid: app.pid, document: scratch.document)
                }
                switch result {
                case .wrongTarget: log(("failed", "wrongTarget"), nil, nil)
                case .failed: log(("failed", "scratchWriteFailed"), nil, nil)
                case .completed(let insertion):
                    let end = milliseconds(finishStart.duration(to: .now))
                    log(DictationController.codes(insertion.outcome), insertion, end)
                }
                return
            }
            var landedAt: ContinuousClock.Instant?
            // One writer at a time, as a live dictation (add-voice-commands round 3).
            await dictation.inserter.queue.enter(.dictation)
            let result = await dictation.inserter.insert(words, into: target) { _ in landedAt = .now }
            dictation.inserter.queue.leave()
            let end = landedAt.map { milliseconds(finishStart.duration(to: $0)) }
            log(DictationController.codes(result.outcome), result, end)
        }

        private static func milliseconds(_ duration: Duration) -> Int {
            let parts = duration.components
            return Int((Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15).rounded())
        }

        private struct UnsupportedFormat: Error {}

        /// The file's samples; anything but 16 kHz mono is refused.
        static func readSamples(path: String) throws -> [Float] {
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
