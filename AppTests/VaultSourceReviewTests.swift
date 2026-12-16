import CryptoKit
import Darwin
import Foundation
import Testing

@testable import Halo

@Suite struct VaultSourceReviewTests {
    @Test func reviewBindsOnlyAcceptedPayloads() throws {
        try fixture { base in
            let note = Data("See ![[Shot.png]].\n".utf8)
            let png = Data([0x89, 0x50, 0x4E, 0x47])
            let opaque = Data([0x00, 0xFF])
            try note.write(to: base.appending(path: "Note.md"))
            try png.write(to: base.appending(path: "Shot.png"))
            try png.write(to: base.appending(path: "Unused.png"))
            try opaque.write(to: base.appending(path: "Board.canvas"))

            let root = try VaultRoot(picked: base, protecting: [])
            let review = try VaultSourceReview.prepare(in: root, taken: [], byteBudget: note.count + 6)
            #expect(review.preparation.notes.map(\.path) == ["Note.md"])
            #expect(review.preparation.attachments.map(\.path) == ["Shot.png"])
            #expect(review.preparation.opaque == ["Board.canvas"])
            #expect(review.preparation.skipped == ["Unused.png"])
            #expect(
                review.digests == [
                    "Note.md": Data(SHA256.hash(data: note)),
                    "Shot.png": Data(SHA256.hash(data: png)),
                    "Board.canvas": Data(SHA256.hash(data: opaque)),
                ])
            #expect(try Data(contentsOf: base.appending(path: "Unused.png")) == png)
        }
    }

    @Test func reviewReportsAFileThatExceedsTheReadBudget() throws {
        try fixture { base in
            try Data("too large".utf8).write(to: base.appending(path: "Large.md"))
            try Data("ok".utf8).write(to: base.appending(path: "Small.md"))
            let root = try VaultRoot(picked: base, protecting: [])
            let review = try VaultSourceReview.prepare(in: root, taken: [], byteBudget: 4)
            #expect(review.preparation.notes.map(\.path) == ["Small.md"])
            #expect(review.preparation.oversized == ["Large.md"])
            #expect(review.preparation.unreadable.isEmpty)
            #expect(Set(review.digests.keys) == ["Small.md"])
        }
    }

    private func fixture(_ run: (URL) throws -> Void) throws {
        let resolved = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(resolved) }
        let base = URL(filePath: String(cString: resolved), directoryHint: .isDirectory)
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: base) }
        try run(base)
    }
}
