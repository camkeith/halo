import Darwin
import Foundation
import Testing

@testable import Halo

@Suite struct VaultPathPolicyTests {
    @Test func scansFromFreshOffsetsWithoutChangingSource() async throws {
        try await fixture { base in
            let assets = try directory("Z", in: base)
            let note = base.appending(path: "Z.md")
            try write("original", to: note)
            try write("image", to: assets.appending(path: "Image.png"))
            try write("other", to: base.appending(path: "A.md"))
            try write("first", to: base.appending(path: "1.md"))
            try write("second", to: base.appending(path: "①.md"))
            let root = try VaultRoot(picked: base, protecting: [])
            let result = try await root.scan()
            #expect(result.files == ["A.md", "Z.md", "Z/Image.png"])
            #expect(result.directories == ["Z"])
            #expect(result.skipped == ["1.md", "①.md"])
            await #expect(throws: VaultRoot.ScanError.self) { try await root.scan(maxDepth: 0) }
            await #expect(throws: VaultRoot.ScanError.self) { try await root.scan(maxEntries: 5) }
            #expect(try await root.scan(maxDepth: 1, maxEntries: 6) == result)
            #expect(try String(contentsOf: note, encoding: .utf8) == "original")
        }
    }

    @Test func scanChecksTheGuardWithinAFlatDirectoryAndRestartsAfterCancellation() async throws {
        try await fixture { base in
            let names = (0..<1_200).map { "Note-\(($0 * 521) % 1_200).md" }
            for name in names { try write("original", to: base.appending(path: name)) }
            let root = try VaultRoot(picked: base, protecting: [])
            let gate = ScanGate()
            await #expect(throws: CancellationError.self) {
                try await root.scan(waitForWork: { try await gate.check() })
            }
            #expect(try await root.scan().files == names.sorted())
        }
    }

    @Test func readsNestedFileEvenAfterPickedPathIsReplaced() async throws {
        try await fixture { base in
            let pick = try directory("Pick", in: base)
            let nested = try directory("Notes", in: pick)
            try write("inside", to: nested.appending(path: "Note.md"))
            let root = try VaultRoot(picked: pick, protecting: [])
            try FileManager.default.moveItem(at: pick, to: base.appending(path: "Moved"))
            let replacement = try directory("Pick", in: base)
            let replacementNested = try directory("Notes", in: replacement)
            let outside = replacementNested.appending(path: "Note.md")
            try write("outside", to: outside)

            let policyType = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
            let scope = IOPOL_SCOPE_THREAD
            let previousPolicy = getiopolicy_np(policyType, scope)
            let contents = try root.withReadableFile("Notes/Note.md") { fd in
                #expect(getiopolicy_np(policyType, scope) == IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
                return try read(fd)
            }
            #expect(contents == Data("inside".utf8))
            #expect(getiopolicy_np(policyType, scope) == previousPolicy)
            #expect(try String(contentsOf: outside, encoding: .utf8) == "outside")
        }
    }

    @Test func refusesUnsafePathsAndObjectsWithoutDeliveringDescriptors() async throws {
        try await fixture { base in
            let pick = try directory("Pick", in: base)
            let outside = base.appending(path: "Outside.md")
            try write("sentinel", to: outside)
            try FileManager.default.createSymbolicLink(at: pick.appending(path: "Link"), withDestinationURL: base)
            try FileManager.default.createSymbolicLink(at: pick.appending(path: "Link.md"), withDestinationURL: outside)
            try FileManager.default.linkItem(at: outside, to: pick.appending(path: "Hard.md"))
            try #require(mkfifo(pick.appending(path: "Pipe").path, 0o600) == 0)
            for name in [".git", ".obsidian", "Example.app"] {
                let control = try directory(name, in: pick)
                try write("hidden", to: control.appending(path: "Note.md"))
                #expect(throws: VaultPathError.self) { try VaultRoot(picked: control, protecting: []) }
            }
            let root = try VaultRoot(picked: pick, protecting: [])
            let scan = try await root.scan()
            #expect(scan.files.isEmpty && scan.directories.isEmpty)
            #expect(scan.skipped == [".git", ".obsidian", "Example.app", "Hard.md", "Link", "Link.md", "Pipe"])
            for path in [
                "", "/Outside.md", "../Outside.md", "A//B", "A/./B", "A/../B", "A/", "C:Drive.md",
                "\\\\server\\file", "NUL\0.md", ".git/Note.md", ".obsidian/Note.md", "Example.app/Note.md",
                "Link/Outside.md", "Link.md", "Hard.md", "Pipe", ".\u{200D}git/Note.md",
                String(repeating: "x", count: 256),
            ] {
                #expect(throws: VaultPathError.self, "\(path)") {
                    try root.withReadableFile(path) { _ in Issue.record("unsafe descriptor was delivered") }
                }
            }
            #expect(try String(contentsOf: outside, encoding: .utf8) == "sentinel")
        }
    }

    @Test func protectsDirectoryIdentityAndRefusesDatalessMetadata() async throws {
        try await fixture { base in
            let protected = try directory("Library", in: base)
            let inside = try directory("Notes", in: protected)
            try write("private", to: inside.appending(path: "Secret.md"))
            let root = try VaultRoot(picked: base, protecting: [protected])
            #expect(throws: VaultPathError.self) { try VaultRoot(picked: inside, protecting: [protected]) }
            try FileManager.default.moveItem(at: protected, to: base.appending(path: "Renamed"))
            #expect(throws: VaultPathError.self) {
                try root.withReadableFile("Renamed/Notes/Secret.md") { _ in Issue.record("protected read") }
            }
            #expect(throws: VaultPathError.self) { try root.makeStaging(in: "Renamed/Notes") }
            #expect(
                try FileManager.default.contentsOfDirectory(atPath: base.appending(path: "Renamed/Notes").path) == [
                    "Secret.md"
                ])

            let placeholder = base.appending(path: "Placeholder.md")
            try write("not for reading", to: placeholder)
            var placeholderInfo = stat()
            try #require(lstat(placeholder.path, &placeholderInfo) == 0)
            let inode = placeholderInfo.st_ino
            let inspecting = try VaultRoot(picked: base, protecting: []) { info in
                info.st_ino == inode ? UInt32(SF_DATALESS) : info.st_flags
            }
            #expect(try await root.scan().skipped == ["Renamed"])
            #expect(try await inspecting.scan().skipped == ["Placeholder.md"])
            #expect(throws: VaultPathError.unavailable) { try inspecting.inspect("Placeholder.md") }
            #expect(throws: VaultPathError.unavailable) {
                try inspecting.withReadableFile("Placeholder.md") { _ in Issue.record("placeholder read") }
            }
        }
    }

    @Test func stagingIsExclusivePrivateAndNotAnInputPath() async throws {
        try await fixture { base in
            let root = try VaultRoot(picked: base, protecting: [])
            let first = try root.makeStaging()
            let second = try root.makeStaging()
            #expect(first.name != second.name)
            for name in [first.name, second.name] {
                var info = stat()
                try #require(lstat(base.appending(path: name).path, &info) == 0)
                #expect(info.st_mode & 0o777 == 0o700)
                #expect(throws: VaultPathError.self) { try root.inspect(name) }
            }
            try first.root.withNewFile("Note.md") { fd in
                let bytes = Array("staged".utf8)
                #expect(bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) } == bytes.count)
            }
            #expect(throws: VaultPathError.self) {
                try first.root.withNewFile("Note.md") { _ in Issue.record("clobbered staged file") }
            }
            #expect(try first.root.withReadableFile("Note.md", read) == Data("staged".utf8))
            #expect(throws: VaultPathError.self) {
                try root.withNewFile("not-staged.md") { _ in Issue.record("wrote outside staging") }
            }
        }
    }

    @Test func createsNestedOutputOnlyInPrivateStaging() async throws {
        try await fixture { base in
            let protected = try directory("Library", in: base)
            let sentinel = protected.appending(path: "Sentinel.md")
            try write("private", to: sentinel)
            let root = try VaultRoot(picked: base, protecting: [protected])
            let stage = try root.makeStaging()
            try stage.root.makeDirectory("Projects")
            try stage.root.makeDirectory("Projects/2026")
            try stage.root.withNewFile("Projects/2026/Plan.md") { _ in }
            #expect(try stage.root.inspect("Projects/2026").st_mode & 0o777 == 0o700)
            #expect(try stage.root.inspect("Projects/2026/Plan.md").st_size == 0)
            #expect(throws: VaultPathError.self) { try stage.root.makeDirectory("Projects/2026") }
            #expect(throws: VaultPathError.invalidPath) { try stage.root.makeDirectory("Projects/.git") }
            #expect(throws: VaultPathError.invalidPath) { try root.makeDirectory("Library/Output") }
            #expect(throws: VaultPathError.protectedStorage) { try root.makeStaging(in: "Library") }
            #expect(try FileManager.default.contentsOfDirectory(atPath: protected.path) == ["Sentinel.md"])
            #expect(try String(contentsOf: sentinel, encoding: .utf8) == "private")
        }
    }

    @Test func portableNamesShareCollisionSpaceAndMapReservedTitles() {
        var allocator = VaultNameAllocator()
        let firstID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let secondID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let thirdID = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!
        #expect(allocator.allocate("Café.md", id: firstID) == "Café.md")
        let collision = allocator.allocate("CAFE\u{301}.MD", id: secondID)
        #expect(collision.contains(secondID.uuidString.lowercased()))
        #expect(allocator.allocate("Plan.md", id: thirdID) == "Plan.md")
        #expect(allocator.allocate("plan.md", id: secondID) != "plan.md")
        for title in [
            ".git", ".\u{200D}git", "Cafe\u{FE0F}.md", "Git~1", ".obsidian", "NUL.md", "../Plan.md", "Bad\\Name.md",
            "Name. ", String(repeating: "🌒", count: 100),
        ] {
            let mapped = allocator.allocate(title, id: secondID)
            #expect(VaultNameAllocator.isPortable(mapped))
            #expect(mapped.contains(secondID.uuidString.lowercased()))
        }
        var replay = VaultNameAllocator()
        _ = replay.allocate("Café.md", id: firstID)
        #expect(replay.allocate("CAFE\u{301}.MD", id: secondID) == collision)
    }

    private func read(_ fd: Int32) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: 64)
        let count = bytes.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        try #require(count >= 0)
        return Data(bytes.prefix(count))
    }

    private actor ScanGate {
        private var checks = 0

        func check() throws {
            checks += 1
            if checks == 3 { throw CancellationError() }
        }
    }

    private func fixture(_ run: (URL) async throws -> Void) async throws {
        let path = try #require(ProcessInfo.processInfo.environment["TMPDIR"])
        // Foundation can preserve the macOS /var alias, which O_NOFOLLOW_ANY rejects.
        let resolved = try #require(realpath(path, nil))
        defer { free(resolved) }
        let temporary = URL(filePath: String(cString: resolved), directoryHint: .isDirectory)
        let base = try directory(UUID().uuidString, in: temporary)
        defer { try? FileManager.default.removeItem(at: base) }
        try await run(base)
    }

    private func directory(_ name: String, in parent: URL) throws -> URL {
        let url = parent.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    private func write(_ value: String, to url: URL) throws {
        try Data(value.utf8).write(to: url)
    }
}
