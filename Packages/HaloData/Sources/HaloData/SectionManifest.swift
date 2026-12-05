import Compression
import CryptoKit
import Foundation
import GRDB

/// Heading sections and content-defined pieces, addressed by SHA-256 and stored as LZFSE.
enum SectionManifest {
    private static let singlePieceLimit = 4_096
    private static let cutSearchStart = 2_048
    private static let cutLimit = 8_192
    private static let cutModulus: UInt16 = 4_096

    /// One version at `note.created_at` for every note that has none. Does not change `note.body`.
    static func backfill(_ db: Database) throws {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT id, created_at, body FROM note
                WHERE NOT EXISTS (
                  SELECT 1 FROM note_version WHERE note_version.note_id = note.id
                )
                ORDER BY id
                """
        )
        for row in rows {
            let noteID: String = row["id"]
            let createdAt: String = row["created_at"]
            let body: String = row["body"]
            _ = try insertVersion(db, noteID: noteID, body: body, createdAt: createdAt)
        }
    }

    /// Inserts a version, its section rows, and any new blobs. The caller's transaction owns the result.
    /// `versionID` lets a caller order two versions that share a timestamp.
    /// `taintRuns` is the stored JSON. `[]` means the whole body is first-party.
    static func insertVersion(
        _ db: Database, noteID: String, body: String, createdAt: String, versionID explicitID: String? = nil,
        taintRuns: String = "[]"
    ) throws -> String {
        try TaintRuns.checkStored(taintRuns, utf16Count: body.utf16.count)
        let stored = try encodedPieces(of: body)
        let versionID = explicitID ?? UUID().uuidString.lowercased()
        try db.inSavepoint {
            try writeVersion(
                db, versionID: versionID, noteID: noteID, createdAt: createdAt, pieces: stored, taintRuns: taintRuns)
            return .commit
        }
        return versionID
    }

    /// Concatenates the version's pieces. Each piece must be valid UTF-8.
    static func body(_ db: Database, versionID: String) throws -> String {
        let versionCount =
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM note_version WHERE id = ?", arguments: [versionID]) ?? 0
        guard versionCount == 1 else { throw StoreError.invalidJournal }
        let hashes = try String.fetchAll(
            db,
            sql: """
                SELECT section_hash FROM note_version_section
                WHERE version_id = ?
                ORDER BY ordinal
                """,
            arguments: [versionID]
        )
        var bytes = Data()
        for hash in hashes {
            guard
                let compressed = try Data.fetchOne(
                    db, sql: "SELECT compressed FROM section_blob WHERE hash = ?", arguments: [hash])
            else { throw StoreError.invalidJournal }
            let piece = try decompress(compressed, hash: hash)
            guard String(bytes: piece, encoding: .utf8) != nil else { throw StoreError.invalidJournal }
            bytes.append(piece)
        }
        guard let text = String(bytes: bytes, encoding: .utf8) else { throw StoreError.invalidJournal }
        return text
    }

    private struct Piece {
        var hash: String
        var compressed: Data
    }

    private static func encodedPieces(of body: String) throws -> [Piece] {
        let pieces = split(body)
        var joined = Data()
        var stored: [Piece] = []
        stored.reserveCapacity(pieces.count)
        for bytes in pieces {
            guard String(bytes: bytes, encoding: .utf8) != nil else { throw StoreError.invalidJournal }
            let hash = address(of: bytes)
            let compressed = try compress(bytes)
            let decoded = try decompress(compressed, hash: hash)
            guard decoded == bytes else { throw StoreError.invalidJournal }
            stored.append(Piece(hash: hash, compressed: compressed))
            joined.append(bytes)
        }
        guard joined == Data(body.utf8) else { throw StoreError.invalidJournal }
        return stored
    }

    private static func writeVersion(
        _ db: Database, versionID: String, noteID: String, createdAt: String, pieces: [Piece], taintRuns: String
    ) throws {
        var counts: [String: Int] = [:]
        var payload: [String: Data] = [:]
        var order: [String] = []
        for piece in pieces {
            if let previous = payload[piece.hash] {
                guard previous == piece.compressed else { throw StoreError.invalidJournal }
            } else {
                order.append(piece.hash)
                payload[piece.hash] = piece.compressed
            }
            counts[piece.hash, default: 0] += 1
        }
        try db.execute(
            sql: "INSERT INTO note_version (id, note_id, created_at, taint_runs) VALUES (?, ?, ?, ?)",
            arguments: [versionID, noteID, createdAt, taintRuns]
        )
        for hash in order {
            guard let compressed = payload[hash], let count = counts[hash] else { throw StoreError.invalidJournal }
            if let existing = try Data.fetchOne(
                db, sql: "SELECT compressed FROM section_blob WHERE hash = ?", arguments: [hash])
            {
                guard existing == compressed else { throw StoreError.invalidJournal }
                try db.execute(
                    sql: "UPDATE section_blob SET ref_count = ref_count + ? WHERE hash = ?",
                    arguments: [count, hash]
                )
            } else {
                try db.execute(
                    sql: """
                        INSERT INTO section_blob (hash, compressed, stored_bytes, ref_count)
                        VALUES (?, ?, ?, ?)
                        """,
                    arguments: [hash, compressed, compressed.count, count]
                )
            }
        }
        for (ordinal, piece) in pieces.enumerated() {
            try db.execute(
                sql: """
                    INSERT INTO note_version_section (version_id, note_id, ordinal, section_hash)
                    VALUES (?, ?, ?, ?)
                    """,
                arguments: [versionID, noteID, ordinal, piece.hash]
            )
            try db.execute(
                sql: """
                    INSERT INTO section_seen (note_id, section_hash, first_written_at)
                    VALUES (?, ?, ?)
                    ON CONFLICT (note_id, section_hash) DO NOTHING
                    """,
                arguments: [noteID, piece.hash, createdAt]
            )
        }
        try db.execute(
            sql: "UPDATE note SET current_version_id = ? WHERE id = ?",
            arguments: [versionID, noteID]
        )
    }

    private static func address(of bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private static func compress(_ source: Data) throws -> Data {
        if source.isEmpty { return Data() }
        let algorithm = COMPRESSION_LZFSE
        var capacity = source.count + 1_024
        for _ in 0..<12 {
            var destination = Data(count: capacity)
            let written = destination.withUnsafeMutableBytes { dst -> Int in
                source.withUnsafeBytes { src -> Int in
                    guard let dstBase = dst.baseAddress, let srcBase = src.baseAddress else { return 0 }
                    return compression_encode_buffer(
                        dstBase.assumingMemoryBound(to: UInt8.self),
                        capacity,
                        srcBase.assumingMemoryBound(to: UInt8.self),
                        source.count,
                        nil,
                        algorithm
                    )
                }
            }
            if written > 0 {
                return Data(destination.prefix(written))
            }
            capacity *= 2
        }
        throw StoreError.invalidJournal
    }

    /// A short buffer makes `compression_decode_buffer` return the buffer size, so the hash decides when to grow.
    private static func decompress(_ source: Data, hash: String) throws -> Data {
        if source.isEmpty {
            guard address(of: Data()) == hash else { throw StoreError.invalidJournal }
            return Data()
        }
        let algorithm = COMPRESSION_LZFSE
        var capacity = cutLimit
        let limit = 1_048_576
        while capacity <= limit {
            var destination = Data(count: capacity)
            let written = destination.withUnsafeMutableBytes { dst -> Int in
                source.withUnsafeBytes { src -> Int in
                    guard let dstBase = dst.baseAddress, let srcBase = src.baseAddress else { return 0 }
                    return compression_decode_buffer(
                        dstBase.assumingMemoryBound(to: UInt8.self),
                        capacity,
                        srcBase.assumingMemoryBound(to: UInt8.self),
                        source.count,
                        nil,
                        algorithm
                    )
                }
            }
            if written > 0 {
                let data = Data(destination.prefix(written))
                if address(of: data) == hash { return data }
                if written < capacity { throw StoreError.invalidJournal }
            } else {
                throw StoreError.invalidJournal
            }
            capacity *= 2
        }
        throw StoreError.invalidJournal
    }

    private static func split(_ body: String) -> [Data] {
        if body.isEmpty { return [] }
        var pieces: [Data] = []
        for section in sections(of: body) {
            pieces.append(contentsOf: cut(Data(section.utf8)))
        }
        return pieces
    }

    /// A heading line matches `^#{1,6}[ \t]+\S` and stays in the section that follows it.
    private static func sections(of body: String) -> [String] {
        var sections: [String] = []
        var current = ""
        var lineStart = body.startIndex
        var index = body.startIndex
        while index < body.endIndex {
            if body[index] == "\n" {
                let line = body[lineStart..<index]
                if isHeading(line), !current.isEmpty {
                    sections.append(current)
                    current = ""
                }
                current.append(contentsOf: body[lineStart...index])
                index = body.index(after: index)
                lineStart = index
            } else {
                index = body.index(after: index)
            }
        }
        if lineStart < body.endIndex {
            let line = body[lineStart..<body.endIndex]
            if isHeading(line), !current.isEmpty {
                sections.append(current)
                current = ""
            }
            current.append(contentsOf: line)
        }
        if !current.isEmpty {
            sections.append(current)
        }
        return sections
    }

    private static func isHeading(_ line: Substring) -> Bool {
        var index = line.startIndex
        var hashes = 0
        while index < line.endIndex, line[index] == "#" {
            hashes += 1
            if hashes > 6 { return false }
            index = line.index(after: index)
        }
        guard hashes >= 1, index < line.endIndex else { return false }
        let mark = line[index]
        guard mark == " " || mark == "\t" else { return false }
        index = line.index(after: index)
        guard index < line.endIndex else { return false }
        return !line[index].isWhitespace
    }

    private static func cut(_ bytes: Data) -> [Data] {
        if bytes.isEmpty { return [] }
        var pieces: [Data] = []
        var start = 0
        while start < bytes.count {
            let end = nextCut(bytes, start: start) ?? bytes.count
            if end <= start {
                pieces.append(bytes.subdata(in: start..<bytes.count))
                break
            }
            pieces.append(bytes.subdata(in: start..<end))
            if end >= bytes.count { break }
            start = end
        }
        return pieces
    }

    /// Absolute index of the next cut in `bytes`, or nil when the remainder is one piece.
    private static func nextCut(_ bytes: Data, start: Int) -> Int? {
        let length = bytes.count - start
        if length <= singlePieceLimit { return nil }
        let scanEnd = min(length, cutLimit)
        var match: Int?
        if scanEnd > cutSearchStart {
            var index = cutSearchStart
            while index < scanEnd {
                let word =
                    (UInt16(bytes[start + index - 1]) << 8) | UInt16(bytes[start + index])
                if word % cutModulus == 0 {
                    match = index
                    break
                }
                index += 1
            }
        }
        let relative: Int
        if let match {
            relative = snappedBoundary(bytes, base: start, index: match, length: length)
        } else if length > cutLimit {
            relative = greatestBoundary(bytes, base: start, limit: cutLimit, length: length)
        } else {
            return nil
        }
        if relative <= 0 || relative >= length {
            if length > cutLimit {
                let hard = greatestBoundary(bytes, base: start, limit: cutLimit, length: length)
                if hard > 0, hard < length { return start + hard }
            }
            return nil
        }
        return start + relative
    }

    private static func snappedBoundary(_ bytes: Data, base: Int, index: Int, length: Int) -> Int {
        if isCutBoundary(relative: index, bytes: bytes, base: base, length: length) { return index }
        let ceiling = min(length, cutLimit)
        var forward = index + 1
        while forward <= ceiling {
            if isCutBoundary(relative: forward, bytes: bytes, base: base, length: length) { return forward }
            forward += 1
        }
        var back = index - 1
        while back > 0 {
            if isCutBoundary(relative: back, bytes: bytes, base: base, length: length) { return back }
            back -= 1
        }
        return 0
    }

    private static func greatestBoundary(_ bytes: Data, base: Int, limit: Int, length: Int) -> Int {
        var index = min(limit, length)
        while index > 0 {
            if isCutBoundary(relative: index, bytes: bytes, base: base, length: length) { return index }
            index -= 1
        }
        return 0
    }

    /// Relative index 0 and the end of the piece are boundaries. A continuation byte is `0b10xxxxxx`.
    private static func isCutBoundary(relative: Int, bytes: Data, base: Int, length: Int) -> Bool {
        if relative <= 0 || relative >= length { return true }
        return bytes[base + relative] & 0b1100_0000 != 0b1000_0000
    }
}
