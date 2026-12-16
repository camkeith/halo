import Foundation
import HaloCore

/// The stored self-test results (add-model-self-test D1, D6): one JSON string of `[String: ModelSelfTestRecord]`
/// with sorted keys under UserDefaults key `models.selfTest`, so `defaults read` shows it. Codes, numbers and the
/// stamp only; never a transcript, cleanup output, audio or voice name (D12). The probe's store lives in memory.
@MainActor final class ModelSelfTestStore {
    static let key = "models.selfTest"
    /// The Apple Speech fallback's record id; it is not a downloaded model (D9).
    static let appleSpeechID = "apple-speech-en"

    private let defaults: UserDefaults?
    private var memory: [String: ModelSelfTestRecord] = [:]
    private let osBuild: String
    private let appBuild: String

    /// `osBuild` and `appBuild` default to this process's values, read once (D6).
    init(defaults: UserDefaults, osBuild: String = SystemBuild.os, appBuild: String = SystemBuild.app) {
        self.defaults = defaults
        self.osBuild = osBuild
        self.appBuild = appBuild
    }

    private init(osBuild: String, appBuild: String) {
        defaults = nil
        self.osBuild = osBuild
        self.appBuild = appBuild
    }

    /// A store that keeps its records in memory and writes nothing (the Debug probe, D13).
    static func inMemory(osBuild: String = SystemBuild.os, appBuild: String = SystemBuild.app) -> ModelSelfTestStore {
        ModelSelfTestStore(osBuild: osBuild, appBuild: appBuild)
    }

    var records: [String: ModelSelfTestRecord] { readRecords() ?? [:] }

    /// An absent preference is empty; an unreadable one must not be overwritten.
    private func readRecords() -> [String: ModelSelfTestRecord]? {
        guard let defaults else { return memory }
        guard let raw = defaults.object(forKey: Self.key) else { return [:] }
        guard let json = raw as? String else { return nil }
        return try? JSONDecoder().decode([String: ModelSelfTestRecord].self, from: Data(json.utf8))
    }

    func save(_ record: ModelSelfTestRecord) {
        guard var all = readRecords() else { return }
        all[record.modelID] = record
        write(all)
    }

    func remove(_ id: String) {
        guard var all = readRecords(), all.removeValue(forKey: id) != nil else { return }
        write(all)
    }

    /// The stamp a result for `id` is measured against now. Apple Speech is stamped with the OS build only.
    func currentStamp(for id: String) -> ModelSelfTestStamp {
        if id == Self.appleSpeechID { return ModelSelfTestStamp(osBuild: osBuild, appBuild: "", revision: "") }
        let revision = ModelRegistry.all.first { $0.id == id }?.revision ?? ""
        return ModelSelfTestStamp(osBuild: osBuild, appBuild: appBuild, revision: revision)
    }

    private func write(_ records: [String: ModelSelfTestRecord]) {
        guard let defaults else {
            memory = records
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(records), let json = String(data: data, encoding: .utf8) else { return }
        defaults.set(json, forKey: Self.key)
    }
}

/// The builds a self-test stamp names (add-model-self-test D6), read once per process.
enum SystemBuild {
    /// `kern.osversion`, for example `25B78`; `ProcessInfo.operatingSystemVersion` has no build string.
    static let os: String = {
        var size = 0
        guard sysctlbyname("kern.osversion", nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.osversion", &bytes, &size, nil, 0) == 0 else { return "" }
        return String(decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }()

    /// The app's `CFBundleVersion`.
    static let app = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
}
