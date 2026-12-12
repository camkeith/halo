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
    private let voiceForLanguage: @MainActor (String) -> String?
    private let start: Start

    init(
        voiceForLanguage: @escaping @MainActor (String) -> String? = ReadAloud.installedVoice,
        start: @escaping Start = SystemSpeech.start
    ) {
        self.voiceForLanguage = voiceForLanguage
        self.start = start
    }

    private static var installedVoices: [AVSpeechSynthesisVoice]?
    private static let voiceChanges = NotificationCenter.default.addObserver(
        forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil, queue: .main
    ) { _ in
        Task { @MainActor in installedVoices = nil }
    }

    private static func installedVoice(for language: String) -> String? {
        _ = voiceChanges
        let inventory = installedVoices ?? AVSpeechSynthesisVoice.speechVoices()
        installedVoices = inventory
        let primary = Locale.Language(identifier: language).languageCode
        let voices = inventory.filter {
            Locale.Language(identifier: $0.language).languageCode == primary
        }
        guard !voices.isEmpty else { return nil }
        if let preferred = AVSpeechSynthesisVoice(language: language),
            voices.contains(where: { $0.identifier == preferred.identifier })
        {
            return preferred.identifier
        }
        return voices.first?.identifier
    }

    func reply(versionID: String, blocks: [AskBlockInput]) -> Reply? {
        func prose(_ runs: [AskRunInput]) -> String {
            let text = runs.compactMap { run -> String? in
                guard case .text(let value) = run else { return nil }
                return value
            }.joined()
            let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
            return (try? AttributedString(markdown: text, options: options)).map { String($0.characters) } ?? text
        }
        let text = blocks.map { block in
            switch block {
            case .paragraph(let runs), .bullet(let runs): prose(runs)
            case .numbered(let number, let runs): "\(number). " + prose(runs)
            case .code(let text): text
            }
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let language = NLLanguageRecognizer.dominantLanguage(for: text),
            let voiceID = voiceForLanguage(language.rawValue)
        else { return nil }
        return Reply(versionID: versionID, text: text, voiceID: voiceID)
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
