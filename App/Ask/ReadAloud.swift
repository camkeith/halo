import AVFAudio
import Foundation
import HaloUI
import NaturalLanguage
import Observation

/// Main Ask and Quick Ask share one reader, including when they show the same reply.
@MainActor @Observable final class ReadAloud {
    struct Reply {
        let versionID: String
        let text: String
        let voiceID: String
    }

    typealias Completion = @MainActor @Sendable () -> Void
    typealias Start = @MainActor (String, String, @escaping Completion) -> (() -> Void)?

    private(set) var readingVersionID: String?
    @ObservationIgnored private var playbackID: UUID?
    @ObservationIgnored private var stopSpeech: (() -> Void)?
    /// The thread rebuilds its rows on every stream event, so the readable text and its language are kept per version
    /// and recomputed only when that version's blocks change. The voice is looked up each time, so a voice that is
    /// removed takes Read Aloud away.
    @ObservationIgnored private var readable: [String: (blocks: [AskBlockInput], text: String, language: String?)] =
        [:]
    private let voiceForLanguage: @MainActor (String) -> String?
    private let dominantLanguage: @MainActor (String) -> String?
    private let start: Start
    private static let readableLimit = 256

    init(
        voiceForLanguage: @escaping @MainActor (String) -> String? = ReadAloud.installedVoice,
        dominantLanguage: @escaping @MainActor (String) -> String? = {
            NLLanguageRecognizer.dominantLanguage(for: $0)?.rawValue
        },
        start: @escaping Start = SystemSpeech.start
    ) {
        self.voiceForLanguage = voiceForLanguage
        self.dominantLanguage = dominantLanguage
        self.start = start
    }

    private static func installedVoice(for language: String) -> String? {
        VoiceInventory.shared.voice(for: language)
    }

    func reply(versionID: String, blocks: [AskBlockInput]) -> Reply? {
        let entry: (text: String, language: String?)
        if let cached = readable[versionID], cached.blocks == blocks {
            entry = (cached.text, cached.language)
        } else {
            let text = Self.text(of: blocks)
            entry = (text, text.isEmpty ? nil : dominantLanguage(text))
            if readable.count >= Self.readableLimit { readable.removeAll(keepingCapacity: true) }
            readable[versionID] = (blocks, entry.text, entry.language)
        }
        guard let language = entry.language, let voiceID = voiceForLanguage(language) else { return nil }
        return Reply(versionID: versionID, text: entry.text, voiceID: voiceID)
    }

    private static func text(of blocks: [AskBlockInput]) -> String {
        func prose(_ runs: [AskRunInput]) -> String {
            let text = runs.compactMap { run -> String? in
                guard case .text(let value) = run else { return nil }
                return value
            }.joined()
            let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
            return (try? AttributedString(markdown: text, options: options)).map { String($0.characters) } ?? text
        }
        return blocks.map { block in
            switch block {
            case .paragraph(let runs), .bullet(let runs): prose(runs)
            case .numbered(let number, let runs): "\(number). " + prose(runs)
            case .code(let text): text
            }
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func read(_ reply: Reply) {
        if let readingVersionID { stop(versionID: readingVersionID) }
        let id = UUID()
        playbackID = id
        readingVersionID = reply.versionID
        let stop = start(reply.text, reply.voiceID) { [weak self] in self?.finished(id) }
        guard playbackID == id else { return }
        stopSpeech = stop
        if stop == nil { finished(id) }
    }

    func stop(versionID: String) {
        guard readingVersionID == versionID, let playbackID else { return }
        let stop = stopSpeech
        finished(playbackID)
        stop?()
    }

    private func finished(_ id: UUID) {
        guard playbackID == id else { return }
        playbackID = nil
        stopSpeech = nil
        readingVersionID = nil
    }
}

/// The installed voices, one per language. `AVSpeechSynthesisVoice.speechVoices()` takes about 0.1 s the first time,
/// so it is read off the main thread; until it arrives no voice is offered, and the rows that asked redraw when it does.
@MainActor @Observable final class VoiceInventory {
    static let shared = VoiceInventory()

    private(set) var voices: [String: String]?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var requested: Int?
    @ObservationIgnored private var loaded: Int?
    @ObservationIgnored private let load: @Sendable () -> [String: String]
    @ObservationIgnored private var changes: (any NSObjectProtocol)?

    init(load: @escaping @Sendable () -> [String: String] = VoiceInventory.systemVoices) {
        self.load = load
        changes = NotificationCenter.default.addObserver(
            forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.voicesChanged() }
        }
    }

    /// The voice for a language, or nil while the inventory is loading or when none is installed.
    func voice(for language: String) -> String? {
        guard let voices else {
            prepare()
            return nil
        }
        guard let code = Locale.Language(identifier: language).languageCode?.identifier else { return nil }
        return voices[code]
    }

    func prepare() {
        guard loaded != generation, requested != generation else { return }
        requested = generation
        let generation = generation
        let load = load
        Task {
            let voices = await Task.detached(priority: .utility) { load() }.value
            guard generation == self.generation else { return }
            self.voices = voices
            loaded = generation
        }
    }

    /// Keeps the current voices until the new inventory arrives.
    func voicesChanged() {
        generation += 1
        prepare()
    }

    nonisolated static func systemVoices() -> [String: String] {
        let installed = AVSpeechSynthesisVoice.speechVoices()
        let identifiers = Set(installed.map(\.identifier))
        var voices: [String: String] = [:]
        for voice in installed {
            guard let code = Locale.Language(identifier: voice.language).languageCode?.identifier,
                voices[code] == nil
            else { continue }
            voices[code] = voice.identifier
        }
        for code in voices.keys {
            if let preferred = AVSpeechSynthesisVoice(language: code), identifiers.contains(preferred.identifier),
                Locale.Language(identifier: preferred.language).languageCode?.identifier == code
            {
                voices[code] = preferred.identifier
            }
        }
        return voices
    }
}

@MainActor private final class SystemSpeech: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private nonisolated let completion: ReadAloud.Completion

    init(completion: @escaping ReadAloud.Completion) {
        self.completion = completion
        super.init()
        synthesizer.delegate = self
    }

    static func start(text: String, voiceID: String, completion: @escaping ReadAloud.Completion) -> (() -> Void)? {
        guard let voice = AVSpeechSynthesisVoice(identifier: voiceID) else { return nil }
        let playback = SystemSpeech(completion: completion)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        playback.synthesizer.speak(utterance)
        return { playback.synthesizer.stopSpeaking(at: .immediate) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in completion() }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in completion() }
    }
}
