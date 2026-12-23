#if DEBUG
    import AppKit
    import HaloCore
    import HaloModels
    import HaloPlatform

    /// Debug only: drives the language model service from launch arguments, never from `UserDefaults`
    /// (add-llm-service D18, D20). Logs carry ids, milliseconds, rates and byte counts only; the prompt and the
    /// reply go only to the `-HaloLLMOutput` file.
    ///
    /// - `-HaloLLMPrompt <text>` with optional `-HaloLLMModel <id>` (default: the tier default when installed) and
    ///   `-HaloLLMOutput <absolute file>`: one `agent` generation, logged, then quit.
    /// - `-HaloLLMDemo preemption`: a 16k-token `notes` request and, 1 s later, an interactive prompt; quit when both
    ///   finish. The service logs `llm preempted background` and `llm resumed`.
    /// - `-HaloLLMPressure warning|critical`: the service runs its pressure handler (a Release service ignores it).
    /// - `-HaloLLMLoad background-prefill|switch-loop|load-loop|ask-two-streams`: a G0 load condition until the app
    ///   quits. `ask-two-streams` is Ask's chat load (add-ask K8): two interactive streaming requests at once, in a
    ///   loop; `make g0 G0_LOAD=ask-two-streams` runs it as the G0 load (`LLMConditionLoad`).
    enum LLMDebugTrigger {
        /// About 16k tokens of filler for the background request.
        static let fillerSentence = "The committee reviewed the quarterly figures and agreed to meet again next week. "
        static let fillerRepeats = 1_100

        @MainActor static func runIfRequested(client: LLMServiceClient, installs: ResourceCoordinator) async {
            let arguments = ProcessInfo.processInfo.arguments
            func value(_ name: String) -> String? {
                guard let index = arguments.firstIndex(of: name), arguments.indices.contains(index + 1) else {
                    return nil
                }
                return arguments[index + 1]
            }
            let installed = ModelRegistry.languageModels.filter {
                if case .ready = installs.readiness[$0.id] { return true }
                return false
            }
            var pressure: LLMPressure?
            if let level = value("-HaloLLMPressure") {
                guard let parsed = LLMPressure(rawValue: level), parsed != .normal else {
                    HaloLog.llm.notice("llm debug failed: unknown pressure level")
                    return
                }
                pressure = parsed
            }
            // Alone, the pressure goes to this instance's service; with the demo it lands mid-request (task 9.6).
            if let pressure, value("-HaloLLMDemo") == nil {
                await sendPressure(pressure, client: client)
                return
            }
            let tierDefault = HardwareModelTiers.recommend(memoryBytes: ProcessInfo.processInfo.physicalMemory)
                .assistantModelID
            let requested = value("-HaloLLMModel")
            let spec =
                installed.first { $0.id == (requested ?? tierDefault) }
                ?? (requested == nil ? installed.first : nil)
            // The prompt and the demo quit when done, also after a failure, so `open -W` returns.
            if let prompt = value("-HaloLLMPrompt") {
                if let spec {
                    await runPrompt(prompt, spec: spec, output: value("-HaloLLMOutput"), client: client)
                } else {
                    fail("no installed model")
                }
                Relaunch.terminate()
            } else if value("-HaloLLMDemo") == "preemption" {
                if let spec {
                    await runPreemptionDemo(spec: spec, pressure: pressure, client: client)
                } else {
                    fail("no installed model")
                }
                Relaunch.terminate()
            } else if let condition = value("-HaloLLMLoad") {
                await runLoad(condition, spec: spec, installed: installed, client: client)
            }
        }

        private static func fail(_ reason: String) {
            HaloLog.llm.notice("llm debug failed: \(reason, privacy: .public)")
        }

        private static func activate(_ spec: ModelSpec, loadNow: Bool, client: LLMServiceClient) async -> Bool {
            do {
                let outcome = try await client.activate(ActivateRequest(spec: spec, loadNow: loadNow))
                switch outcome {
                case .ready, .selected: return true
                case .queued: fail("activate queued")
                case .refused(let error): fail("activate refused \(String(describing: error))")
                }
            } catch {
                fail("activate \(String(describing: error))")
            }
            return false
        }

        private static func runPrompt(_ prompt: String, spec: ModelSpec, output: String?, client: LLMServiceClient)
            async
        {
            guard await activate(spec, loadNow: false, client: client) else { return }
            let request = LLMRequest(role: .agent, messages: [LLMMessage(role: .user, content: prompt)], maxTokens: 512)
            let result: LLMResult
            do {
                result = try await client.generate(request)
            } catch {
                return fail("generate \(String(describing: error))")
            }
            let stats = result.stats
            HaloLog.llm.notice(
                "llm prompt model=\(stats.modelID, privacy: .public) loadMs=\(stats.loadMilliseconds) prefillTokPerSec=\(stats.prefillTokensPerSecond, privacy: .public) decodeTokPerSec=\(stats.decodeTokensPerSecond, privacy: .public) peakBytes=\(stats.peakBytes) ttftMs=\(stats.timeToFirstTokenMilliseconds) finish=\(result.finish.rawValue, privacy: .public)"
            )
            if let status = try? await client.status() {
                HaloLog.llm.notice("llm prompt status lastExit=\(status.lastExit.rawValue, privacy: .public)")
            }
            guard let output else { return }
            do {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(result).write(to: URL(fileURLWithPath: output), options: .atomic)
            } catch {
                fail("output not written")
            }
        }

        /// Two interactive streaming requests at once, as two Ask chats write, until cancelled. Events are dropped:
        /// the load only keeps the GPU busy the way Ask does.
        static func askTwoStreams(client: LLMServiceClient) async {
            func stream(_ index: Int) async -> Bool {
                (try? await client.generateStreaming(askStreamRequest(index)) { _ in }) != nil
            }
            while !Task.isCancelled {
                async let first = stream(1)
                async let second = stream(2)
                guard await first, await second else { return fail("generateStreaming") }
            }
        }

        /// One stream of the load, with the whole tool list as an answer with tools has it (add-agent-tools 3.7). A
        /// call that the model writes is not run.
        static func askStreamRequest(_ index: Int) -> LLMRequest {
            var request = LLMRequest(
                role: .agent,
                messages: [
                    LLMMessage(role: .user, content: "Write a short paragraph about meeting \(index) of the week.")
                ], maxTokens: 256)
            request.tools = AgentTools.offered(changes: true)
            return request
        }

        private static func backgroundRequest() -> LLMRequest {
            let text = String(repeating: fillerSentence, count: fillerRepeats)
            return LLMRequest(
                role: .notes, messages: [LLMMessage(role: .user, content: "Summarize the notes.\n\n" + text)],
                maxTokens: 64)
        }

        private static func sendPressure(_ pressure: LLMPressure, client: LLMServiceClient) async {
            await client.simulatePressure(pressure)
            HaloLog.llm.notice("llm debug pressure sent level=\(pressure.rawValue, privacy: .public)")
        }

        /// With `pressure`, it is sent 1 s into the interactive request, while the background request still runs.
        private static func runPreemptionDemo(spec: ModelSpec, pressure: LLMPressure?, client: LLMServiceClient)
            async
        {
            guard await activate(spec, loadNow: true, client: client) else { return }
            async let background = client.generate(backgroundRequest())
            try? await Task.sleep(for: .seconds(1))
            if let pressure {
                Task {
                    try? await Task.sleep(for: .seconds(1))
                    await sendPressure(pressure, client: client)
                }
            }
            let interactive = LLMRequest(
                role: .agent, messages: [LLMMessage(role: .user, content: "Reply with exactly the word OK")],
                maxTokens: 16)
            let foreground = try? await client.generate(interactive)
            let back = try? await background
            HaloLog.llm.notice(
                "llm demo preemption interactive=\(foreground?.finish.rawValue ?? "error", privacy: .public) background=\(back?.finish.rawValue ?? "error", privacy: .public) preemptions=\(back?.stats.preemptions ?? 0)"
            )
            // Quitting at once would end the service before its drain; give it time to exit by itself.
            if pressure == .critical { try? await Task.sleep(for: .seconds(2)) }
        }

        /// The G0 load conditions (D20); each loops until the app quits.
        private static func runLoad(
            _ condition: String, spec: ModelSpec?, installed: [ModelSpec], client: LLMServiceClient
        ) async {
            HaloLog.llm.notice("llm load condition=\(condition, privacy: .public) started")
            // The condition runs until the app quits; the service ends with the app's connection.
            _ = NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification, object: nil, queue: .main
            ) { _ in
                HaloLog.llm.notice("llm load condition=\(condition, privacy: .public) stopped")
            }
            switch condition {
            case "background-prefill":
                guard let spec, await activate(spec, loadNow: true, client: client) else { return }
                while !Task.isCancelled {
                    guard (try? await client.generate(backgroundRequest())) != nil else { return fail("generate") }
                }
            case "switch-loop":
                let pair = installed.filter {
                    [ModelRegistry.qwen35_4B.id, ModelRegistry.qwen35_9B.id].contains($0.id)
                }
                guard pair.count == 2 else { return fail("switch-loop needs the 4B and the 9B") }
                var index = 0
                while !Task.isCancelled {
                    guard await activate(pair[index % 2], loadNow: true, client: client) else { return }
                    index += 1
                }
            case LLMConditionLoad.askTwoStreams:
                guard let spec, await activate(spec, loadNow: true, client: client) else { return }
                await askTwoStreams(client: client)
            case "load-loop":
                guard let largest = installed.max(by: { $0.totalBytes < $1.totalBytes }) else {
                    return fail("no installed model")
                }
                while !Task.isCancelled {
                    guard await activate(largest, loadNow: true, client: client) else { return }
                    guard (try? await client.unload()) != nil else { return fail("unload") }
                }
            default:
                fail("unknown load condition")
            }
        }
    }
#endif
