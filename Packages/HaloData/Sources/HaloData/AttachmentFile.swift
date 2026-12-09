import CryptoKit
import Darwin
import Foundation

/// One Ask attachment on disk (add-ask D3, synthesis D15): `Attachments/<file_id>.haloatt`, sealed with AES-256-GCM
/// under a random per-file key that the library stores wrapped. The content is cut into frames, so a 50 MB file is
/// never held whole twice while it is written. The last frame is marked final inside its authenticated data, so a
/// truncated file fails to open.
///
/// Header (36 bytes): magic `HALOAT01`, version (UInt16), header length (UInt16), file id (16 bytes), nonce prefix
/// (4 bytes), frame size (UInt32). Frame: index (UInt32), plain count (UInt32), final flag (UInt8), then the
/// ciphertext and the 16-byte tag. Integers are little endian.
enum AttachmentFile {
    enum Source: Sendable {
        case data(Data)
        case file(URL)
    }

    static let defaultFrameBytes = 1 << 20
    static let headerLength = 36
    private static let magic = Data("HALOAT01".utf8)
    private static let frameHeaderLength = 9
    private static let tagLength = 16

    /// Writes `source` to `url` (created or replaced) and forces it to the disk. Returns the plain byte count and the
    /// SHA-256 of what was written, lowercase hex, so a file that changed since it was hashed is caught.
    @discardableResult
    static func write(
        from source: Source, to url: URL, fileID: UUID, fileKey: SymmetricKey, frameBytes: Int = defaultFrameBytes
    ) throws -> (count: Int, hash: String) {
        precondition(frameBytes > 0)
        let prefix = try randomBytes(4)
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        else { throw StoreError.fileSystem }
        do {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.write(contentsOf: header(fileID: fileID, noncePrefix: prefix, frameBytes: frameBytes))
            var index: UInt32 = 0
            var total = 0
            var hasher = SHA256()
            try chunks(of: source, size: frameBytes) { chunk, isFinal in
                try handle.write(
                    contentsOf: try frame(
                        index: index, plain: chunk, final: isFinal, fileID: fileID, noncePrefix: prefix,
                        fileKey: fileKey))
                total += chunk.count
                hasher.update(data: chunk)
                index += 1
            }
            try handle.synchronize()
            _ = fcntl(handle.fileDescriptor, F_FULLFSYNC)
            return (total, hasher.finalize().map { String(format: "%02x", $0) }.joined())
        } catch let error as StoreError {
            throw error
        } catch {
            throw StoreError.fileSystem
        }
    }

    /// The whole plain content, read frame by frame into one buffer.
    static func read(from url: URL, fileKey: SymmetricKey) throws -> Data {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw StoreError.invalidAttachment
        }
        defer { try? handle.close() }
        guard let head = readHeader(from: handle) else { throw StoreError.invalidAttachment }
        let fileID = uuid(from: head.subdata(in: 12..<28))
        let prefix = head.subdata(in: 28..<32)
        let frameBytes = Int(readUInt32(head, at: 32))
        var plain = Data()
        var index: UInt32 = 0
        while true {
            guard let frameHead = try? handle.read(upToCount: frameHeaderLength), frameHead.count == frameHeaderLength,
                readUInt32(frameHead, at: 0) == index
            else { throw StoreError.invalidAttachment }
            let count = Int(readUInt32(frameHead, at: 4))
            let flag = frameHead[frameHead.startIndex + 8]
            guard count <= frameBytes, flag <= 1, let payload = try? handle.read(upToCount: count + tagLength),
                payload.count == count + tagLength
            else { throw StoreError.invalidAttachment }
            let isFinal = flag == 1
            do {
                let box = try AES.GCM.SealedBox(
                    nonce: try AES.GCM.Nonce(data: nonce(prefix: prefix, index: index)),
                    ciphertext: payload.prefix(count), tag: payload.suffix(tagLength))
                plain.append(
                    try AES.GCM.open(
                        box, using: fileKey, authenticating: aad(fileID: fileID, index: index, final: isFinal)))
            } catch {
                throw StoreError.invalidAttachment
            }
            index += 1
            if isFinal { break }
        }
        let rest = try? handle.read(upToCount: 1)
        guard rest?.isEmpty ?? true else { throw StoreError.invalidAttachment }
        return plain
    }

    /// The wrapped key may already be gone. Match the Ask format and the UUID embedded by the writer.
    static func hasHeader(in handle: FileHandle, fileID: UUID) -> Bool {
        guard let head = readHeader(from: handle) else { return false }
        return uuid(from: head.subdata(in: 12..<28)) == fileID
    }

    private static func readHeader(from handle: FileHandle) -> Data? {
        guard let head = try? handle.read(upToCount: headerLength), head.count == headerLength,
            head.prefix(8) == magic, readUInt16(head, at: 8) == 1, readUInt16(head, at: 10) == UInt16(headerLength)
        else { return nil }
        return head
    }

    /// Calls `body` with each frame's plain bytes and whether it is the last. Empty content is one empty final frame.
    private static func chunks(of source: Source, size: Int, _ body: (Data, Bool) throws -> Void) throws {
        switch source {
        case .data(let data):
            var start = data.startIndex
            repeat {
                let end = min(start + size, data.endIndex)
                try body(data[start..<end], end == data.endIndex)
                start = end
            } while start < data.endIndex
        case .file(let url):
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var current = try handle.read(upToCount: size) ?? Data()
            while true {
                let next = current.count == size ? try handle.read(upToCount: size) ?? Data() : Data()
                try body(current, next.isEmpty)
                if next.isEmpty { return }
                current = next
            }
        }
    }

    private static func header(fileID: UUID, noncePrefix: Data, frameBytes: Int) -> Data {
        var data = Data()
        data.append(magic)
        append(UInt16(1), to: &data)
        append(UInt16(headerLength), to: &data)
        data.append(bytes(of: fileID))
        data.append(noncePrefix)
        append(UInt32(frameBytes), to: &data)
        return data
    }

    private static func frame(
        index: UInt32, plain: Data, final: Bool, fileID: UUID, noncePrefix: Data, fileKey: SymmetricKey
    ) throws -> Data {
        let box = try AES.GCM.seal(
            plain, using: fileKey, nonce: try AES.GCM.Nonce(data: nonce(prefix: noncePrefix, index: index)),
            authenticating: aad(fileID: fileID, index: index, final: final))
        var data = Data()
        append(index, to: &data)
        append(UInt32(plain.count), to: &data)
        data.append(final ? 1 : 0)
        data.append(box.ciphertext)
        data.append(box.tag)
        return data
    }

    private static func aad(fileID: UUID, index: UInt32, final: Bool) -> Data {
        var data = Data()
        data.append(magic)
        data.append(bytes(of: fileID))
        append(index, to: &data)
        data.append(final ? 1 : 0)
        return data
    }

    private static func nonce(prefix: Data, index: UInt32) -> Data {
        var data = Data(prefix)
        var wide = UInt64(index).bigEndian
        withUnsafeBytes(of: &wide) { data.append(contentsOf: $0) }
        return data
    }

    private static func bytes(of uuid: UUID) -> Data {
        var value = uuid.uuid
        return Data(bytes: &value, count: MemoryLayout.size(ofValue: value))
    }

    private static func uuid(from data: Data) -> UUID {
        var bytes = uuid_t(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        withUnsafeMutableBytes(of: &bytes) { $0.copyBytes(from: data.prefix(16)) }
        return UUID(uuid: bytes)
    }

    private static func append(_ value: UInt16, to data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }

    private static func append(_ value: UInt32, to data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }

    private static func readUInt16(_ data: Data, at offset: Int) -> UInt16 {
        data.withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self)) }
    }

    private static func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
        data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }
}
