import CryptoKit
import Darwin
import Foundation
import HaloCore
import HaloData
import Synchronization
import Testing

@testable import Halo

/// Run with make vault-acceptance. Set HALO_VAULT_KEEP_OBSIDIAN_FIXTURE=1 to keep the synthetic Markdown export.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HALO_VAULT_ACCEPTANCE"] == "1"))
struct VaultScaleAcceptanceTests {
    @Test func portableRoundTrip() async throws {
        try await fixture { base, store, library in
            let source = base.appending(path: "Input")
            let png = try #require(
                Data(
                    base64Encoded:
                        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a0l8AAAAASUVORK5CYII="))
            let bytes = try seed(source, count: 1000, picture: png)
            let start = ContinuousClock.now
            try await load(source, store: store, protecting: library, count: 1000, assets: 1)
            let originals = try await verify(store, count: 1000, picture: png)
            let types = try await properties(store)
            let output = try await export(base, store, library, history: false)
            try #require(!FileManager.default.fileExists(atPath: output.appending(path: "History.git").path))
            let second = base.appending(path: "Second")
            let reader = LocalStore(root: second, keys: MemoryKeyStore())
            try await reader.open()
            await reader.setNoteIndexer(NoteIndexAdapter())
            do {
                try await load(output, store: reader, protecting: second, count: 1000, assets: 1)
                let copies = try await verify(reader, count: 1000, picture: png)
                try #require(try await properties(reader) == types)
                try #require(Set(originals.map(\.id)).isDisjoint(with: copies.map(\.id)))
                await reader.close()
            } catch {
                await reader.close()
                throw error
            }
            receipt("roundTrip notes=1000 links=1000 attachments=1 skipped=0 bytes=\(bytes)", since: start)
            if ProcessInfo.processInfo.environment["HALO_VAULT_KEEP_OBSIDIAN_FIXTURE"] == "1" {
                let retained = base.deletingLastPathComponent().appending(path: "halo-obsidian-\(UUID().uuidString)")
                try FileManager.default.moveItem(at: output, to: retained)
                print("vault-acceptance offlineObsidianFixture=\(retained.path)")
            }
        }
    }

    @Test func searchableThenRetainedHistory() async throws {
        try await fixture { base, store, library in
            let source = base.appending(path: "Input")
            let count = 10_000
            let bytes = try seed(source, count: count, picture: nil)
            let start = ContinuousClock.now
            try await load(source, store: store, protecting: library, count: count, assets: 0)
            let hits = try await store.search(.note, query: "vaultsearch")
            try #require(Set(hits).count == count)
            let searchable = start.duration(to: .now)
            let rows = try await verify(store, count: count, picture: nil)
            receipt(
                "import notes=10000 bytes=\(bytes) skipped=0 links=10000 targetSeconds=60 searchable=\(searchable)",
                since: start)
            let seedStart = ContinuousClock.now
            let seedURL = base.appending(path: "seed.tsv")
            try await retainVersions(rows, store: store, seedURL: seedURL)
            receipt("seed notes=10000 retained=50000", since: seedStart)
            let packStart = ContinuousClock.now
            let output = try await export(base, store, library, history: true)
            receipt("exchange notes=10000 retained=50000", since: packStart)
            let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appending(path: "Scripts/vault-acceptance.py")
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/python3")
            process.arguments = ["-I", "-B", script.path, output.path, seedURL.path]
            process.environment = ["PATH": "/usr/bin:/bin", "HOME": base.path, "TMPDIR": base.path]
            try process.run()
            process.waitUntilExit()
            try #require(process.terminationReason == .exit && process.terminationStatus == 0)
            #expect(
                searchable <= .seconds(60), "Review a missed searchable timing target after collecting the Git receipt")
        }
    }

    private func retainVersions(_ rows: [VaultNoteExportRow], store: LocalStore, seedURL: URL) async throws {
        let purge = try await store.createNote(title: "Removed", body: "VaultPurgedSentinel", at: Date())
        try await store.deleteNoteNow(id: purge)
        var seed = ""
        let parser = Date.ISO8601FormatStyle()
        for row in rows {
            let title = try #require(row.title)
            let index = try #require(Int(title.dropFirst()))
            var stamp = Int(try parser.parse(row.createdAt).timeIntervalSince1970)
            if index == 0 {
                stamp = 1_800_020_000
                try await store.commitNote(
                    id: row.id, title: title, body: "VaultRedactedSentinel", author: .owner,
                    at: Date(timeIntervalSince1970: TimeInterval(stamp - 1)))
                try await store.commitNote(
                    id: row.id, title: title, body: row.body, author: .owner,
                    at: Date(timeIntervalSince1970: TimeInterval(stamp)))
                try await store.removeNoteHistory(id: row.id)
            }
            seed += "\(index)\t\(row.id)\t\(stamp)\n"
        }
        try Data(seed.utf8).write(to: seedURL, options: .withoutOverwriting)
        for revision in 1...4 {
            for row in rows {
                let title = try #require(row.title)
                let index = try #require(Int(title.dropFirst()))
                let stamp = 1_800_030_000 + (revision - 1) * rows.count + index
                try await store.commitNote(
                    id: row.id, title: title, body: body(index, revision), author: .owner,
                    at: Date(timeIntervalSince1970: TimeInterval(stamp)))
            }
            print("vault-acceptance seededRevision=\(revision)")
        }
        var cursor: String?
        var count = 0
        while true {
            let page = try await store.vaultRetainedVersionPage(after: cursor)
            guard let last = page.last else { break }
            cursor = last.id
            count += page.count
        }
        try #require(count == 50_000)
    }

    private func body(_ i: Int, _ revision: Int) -> String {
        "vaultsearch \(i) revision \(revision) [[N\(i / 100 * 100 + (i + 1) % 100)]]\n"
    }

    private let front = "---\nactive: true\nrank: 42\nlabels: [oak, pine]\n"

    private func seed(_ root: URL, count: Int, picture: Data?) throws -> Int {
        var size = 0
        for i in 0..<count {
            let directory = root.appending(path: "Group\(i/1000)/Folder\(i/100)")
            if i.isMultiple(of: 100) {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            var text = (picture == nil ? "" : front + "---\n") + body(i, 0)
            if i == 0, let picture {
                let adjacent = directory.appending(path: "N0")
                try FileManager.default.createDirectory(at: adjacent, withIntermediateDirectories: false)
                try picture.write(to: adjacent.appending(path: "Map.png"))
                text += "![Map](N0/Map.png)\n"
                size += picture.count
            }
            try Data(text.utf8).write(to: directory.appending(path: "N\(i).md"))
            size += text.utf8.count
        }
        return size
    }

    @MainActor private func load(_ root: URL, store: LocalStore, protecting: URL, count: Int, assets: Int) async throws
    {
        var stamp: TimeInterval = 1_800_000_000
        let coordinator = VaultImportCoordinator(store: store, gate: NotesWorkGate()) {
            stamp += 1
            return Date(timeIntervalSince1970: stamp)
        }
        #if DEBUG
            let began = ContinuousClock.now
        #endif
        let review = try #require(coordinator.prepare(picked: root, protecting: [protecting]))
        await review.value
        let preview = try #require(coordinator.preview)
        try #require(preview.notes == count && preview.skipped == 0 && preview.attachments == assets)
        func applyImport() async throws {
            let accepted = coordinator.start(trustingText: false, verifyRecovery: { true })
            let run = try #require(accepted)
            await run.value
            try #require(coordinator.phase == .completed && coordinator.progress.notes == count)
        }
        #if DEBUG
            let reviewed = ContinuousClock.now
            let commits = Mutex<(first: ContinuousClock.Instant?, last: ContinuousClock.Instant?)>((nil, nil))
            let observe: @Sendable (VaultWorkEvent) -> Void = { event in
                guard case .count(.committed, _, let time) = event else { return }
                commits.withLock {
                    $0.first = $0.first ?? time
                    $0.last = time
                }
            }
            try await VaultWorkTrace.$observer.withValue(observe) { try await applyImport() }
            let finished = ContinuousClock.now
            let timing = commits.withLock { $0 }
            let first = try #require(timing.first)
            let last = try #require(timing.last)
            print(
                "vault-acceptance phases notes=\(count) review=\(began.duration(to: reviewed))"
                    + " throughFirstCommit=\(reviewed.duration(to: first)) remainingCommits=\(first.duration(to: last))"
                    + " finish=\(last.duration(to: finished))"
            )
        #else
            try await applyImport()
        #endif
    }

    private func properties(_ store: LocalStore) async throws -> [String: String] {
        let keys = Set(["active", "rank", "labels"])
        let rows = try await store.vaultPropertyTypeExportPage().filter { keys.contains($0.name) }
        try #require(rows.count == keys.count)
        return Dictionary(uniqueKeysWithValues: rows.map { ($0.name, $0.type) })
    }

    private func verify(_ store: LocalStore, count: Int, picture: Data?) async throws -> [VaultNoteExportRow] {
        let rows = try await VaultObsidianExport.collect(
            id: { $0.id }, waitForWork: {},
            page: { cursor in
                try await store.vaultNoteExportPage(after: cursor, limit: 128)
            })
        try #require(rows.count == count)
        let titles = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.title ?? "") })
        let links = try await VaultObsidianExport.collect(
            id: { $0.cursor }, waitForWork: {},
            page: { cursor in
                try await store.vaultNoteLinkExportPage(after: cursor, currentOnly: true, limit: 128)
            })
        let bySource = Dictionary(grouping: links, by: \.noteID)
        for row in rows {
            let title = try #require(row.title)
            let i = try #require(Int(title.dropFirst()))
            let expected = "N\(i / 100 * 100 + (i + 1) % 100)"
            let targets = (bySource[row.id] ?? []).compactMap { $0.targetNoteID.flatMap { titles[$0] } }
            try #require(targets == [expected])
            let text = row.body.split(separator: "\n", omittingEmptySubsequences: false)
                .filter { !$0.hasPrefix("halo-id: ") }.joined(separator: "\n")
            let wanted = (picture == nil ? "" : front + "---\n") + body(i, 0)
            if picture != nil && i == 0 {
                let file = try #require(try await store.vaultNativeAttachmentExportPage(currentOnly: true).first)
                try #require(text == wanted + "![Map](\(file.name))\n")
            } else {
                try #require(text.utf8.elementsEqual(wanted.utf8))
            }
        }
        let assets = try await store.vaultNativeAttachmentExportPage(currentOnly: true)
        if let picture {
            try #require(assets.count == 1)
            let asset = try #require(assets.first)
            let references = links.filter { $0.targetAttachmentID == asset.id }
            try #require(references.count == 1 && titles[references.first?.noteID ?? ""] == "N0")
            let bytes = try #require(try await store.vaultNativeAttachmentBytes(id: asset.id))
            try #require(SHA256.hash(data: picture) == SHA256.hash(data: bytes))
        } else {
            try #require(assets.isEmpty)
        }
        return rows
    }

    private func export(_ base: URL, _ store: LocalStore, _ library: URL, history: Bool) async throws -> URL {
        let selected = base.appending(path: "Destination")
        try FileManager.default.createDirectory(at: selected, withIntermediateDirectories: false)
        return try await Task.detached(priority: history ? .background : .utility) {
            try await VaultExchange.export(
                .obsidian(includeHistory: history), from: store, into: selected,
                protecting: [library], at: Date(), waitForWork: { try Task.checkCancellation() },
                waitForHistory: {
                    while !VaultExchange.historyPowerAndIdleReady() {
                        try await Task.sleep(for: .seconds(1))
                    }
                })
        }.value
    }

    private func fixture(_ body: (URL, LocalStore, URL) async throws -> Void) async throws {
        let canonical = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(canonical) }
        let base = URL(filePath: String(cString: canonical), directoryHint: .isDirectory)
            .appending(path: "acceptance-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: base) }
        let library = base.appending(path: "Library")
        let store = LocalStore(root: library, keys: MemoryKeyStore())
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
        var model = [CChar](repeating: 0, count: 256)
        var size = model.count
        var volume = statfs()
        try #require(sysctlbyname("hw.model", &model, &size, nil, 0) == 0)
        try #require(statfs(base.path, &volume) == 0)
        let device = String(decoding: model.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        let format = withUnsafeBytes(of: volume.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        print(
            "vault-acceptance model=\(device) filesystem=\(format) memoryBytes=\(ProcessInfo.processInfo.physicalMemory)"
        )
        try await store.open()
        await store.setNoteIndexer(NoteIndexAdapter())
        do {
            try await body(base, store, library)
        } catch {
            await store.close()
            throw error
        }
        await store.close()
    }

    private func receipt(_ details: String, since start: ContinuousClock.Instant) {
        var usage = rusage()
        _ = getrusage(RUSAGE_SELF, &usage)
        print("vault-acceptance \(details) elapsed=\(start.duration(to: .now)) hostPeakBytes=\(usage.ru_maxrss)")
    }
}
