#if DEBUG
    import Foundation

    /// What one `make g0` run does (add-dictation-cleanup design.md D13), read from the absolute path after `-HaloG0`.
    /// `fixtures` are absolute paths of 16 kHz mono WAV files, used in turn by pair; `load` names the load condition
    /// (`spin`, `meeting` for a meeting recording with live captions (add-meeting-capture D20), `notes` for the notes
    /// index (add-notes-editor D22), `brain-saturated` for the graph's and the retrieval index's background work at
    /// once (add-knowledge-graph 5.4), or `idle` for an idle-against-idle control run); `output` is the absolute JSON
    /// lines path.
    nonisolated struct G0Plan: Codable, Equatable, Sendable {
        var fixtures: [String]
        var pairs: Int
        var load: String
        var gapMilliseconds: Int
        var output: String
        var version: Int? = nil
        var mode: String? = nil
        var runID: String? = nil
        var manifest: String? = nil
        var manifestSHA256: String? = nil
        var fixtureIDs: [String]? = nil
        var fixtureSHA256: [String]? = nil

        var vaultMode: G0VaultMode? {
            guard version == 1, let mode else { return nil }
            return G0VaultMode(rawValue: mode)
        }

        /// The load parks at the work gate, so the run's dictations have to close it as the app's do.
        var yieldsToGate: Bool { load == BrainLoad.condition }

        @MainActor static func read(_ data: Data) throws -> G0Plan {
            let plan = try JSONDecoder().decode(G0Plan.self, from: data)
            guard !plan.fixtures.isEmpty, plan.pairs > 0, plan.gapMilliseconds >= 0 else {
                throw G0PlanError.invalid
            }
            if let version = plan.version {
                guard version == 1, let mode = plan.vaultMode, mode.load == plan.load,
                    let runID = plan.runID, UUID(uuidString: runID) != nil, plan.fixtures.count == 2,
                    plan.fixtureIDs == ["3s", "6.5s"], plan.fixtureSHA256?.count == 2,
                    plan.manifest?.hasPrefix("/") == true, plan.manifestSHA256?.count == 64
                else { throw G0PlanError.invalid }
            } else if !loads.contains(plan.load) {
                throw G0PlanError.invalid
            }
            return plan
        }

        @MainActor static let loads: Set<String> = [
            "spin", "notes", "idle", "meeting", LLMConditionLoad.askTwoStreams, BrainLoad.condition,
        ]

        /// The load for a plan's `load` name; nil for an unknown name, or `meeting` without a service. `meeting`
        /// records over `speech` with `fixture` on both tracks. `brain-saturated` yields to `gate`, which the run's
        /// dictations must drive.
        @MainActor static func makeLoad(
            _ name: String, speech: (any MeetingSpeech)? = nil, fixture: [Float] = [], gate: NotesWorkGate? = nil
        ) -> (any G0Load)? {
            switch name {
            case "spin": SpinLoad()
            case "notes": NotesIndexLoad()
            case "idle": IdleLoad(name: "control")
            case "meeting": speech.map { MeetingLoad(speech: $0, fixture: fixture) }
            case LLMConditionLoad.askTwoStreams: LLMConditionLoad(condition: LLMConditionLoad.askTwoStreams)
            case BrainLoad.condition: gate.map { BrainLoad(gate: $0) }
            default: nil
            }
        }
    }

    nonisolated enum G0VaultMode: String, Sendable {
        case `import`, fresh, managed, history, jsonl

        var load: String {
            switch self {
            case .import: "vault-import"
            case .fresh, .managed, .history: "vault-pack"
            case .jsonl: "vault-jsonl"
            }
        }
    }

    enum G0PlanError: Error {
        case invalid
    }

    /// One trial of the run: its pair, whether it runs under the load, and its fixture's index.
    nonisolated struct G0Trial: Equatable, Sendable {
        var pair: Int
        var underLoad: Bool
        var fixture: Int
    }

    extension G0Plan {
        /// Pairs in ABBA order (D13): idle then load for an even pair, load then idle for an odd one, so drift over
        /// the run falls evenly on both conditions. A pair's two trials play the same fixture.
        var trials: [G0Trial] {
            (0..<pairs).flatMap { pair in
                let order = pair.isMultiple(of: 2) ? [false, true] : [true, false]
                return order.map { G0Trial(pair: pair, underLoad: $0, fixture: pair % fixtures.count) }
            }
        }
    }

    /// The JSON lines `g0.py report` reads: one per trial and one per background load step.
    nonisolated enum G0Line {
        struct Trial: Codable, Equatable {
            var pair: Int
            var condition: String
            var fixture: String
            var endToInsertMs: Int?
            var outcome: String
            var cleanup: String?
            /// Samples of the fixture this trial played, so both legs of a pair can be checked to be the same audio.
            var samples: Int? = nil
        }

        /// How far each producer of `brain-saturated` came in one trial, in finished steps.
        struct Progress: Codable, Equatable {
            struct Marker: Codable, Equatable {
                /// Before the key went down.
                var before: Int
                /// Between the key going down and the dictation settling. Only a step already running may finish here.
                var held: Int
                /// After the gate opened again.
                var after: Int
            }

            var condition: String
            var pair: Int
            var graph: Marker
            var retrieval: Marker
            var chip: String
            var memoryBytes: Int
        }

        struct Step: Codable, Equatable {
            var condition: String
            var stepMs: Double
        }

        struct VaultStep: Encodable, Sendable {
            var startMs: Double
            var endMs: Double
            var cpuMs: Double
        }

        struct VaultTrial: Encodable, Sendable {
            let version = 1
            var runID: String
            var pair: Int
            var condition: String
            var mode: String
            var fixture: String
            var fixtureSHA256: String
            var outcome: String
            var endToInsertMs: Int?
            var cleanupMs: Int?
            var writerChecks: Int
            var writerWaits: Int
            var keyDownMs: Double
            var settledMs: Double
            var steps: [VaultStep]
            var work: [String: Int]
            var exchangeMs: [Double]
        }

        static func encode(_ value: some Encodable) -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            // Plain value types never fail to encode.
            let data = (try? encoder.encode(value)) ?? Data()
            return String(decoding: data, as: UTF8.self) + "\n"
        }
    }
#endif
