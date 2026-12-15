import CryptoKit
import Darwin
import Foundation
import HaloCore

enum AudioFile {
    static let samplesPerFrame = SpeechAudioFormat.sampleRate
    private static let magic = Data("HALOAF01".utf8)
    static let headerLength = 40
    /// Frame header (index, plain count, cipher count) plus the GCM tag.
    static let frameOverhead = 12 + 16

    static func validateRelativePath(_ relative: String) throws {
        if relative.isEmpty || relative.hasPrefix("/") || relative.contains("\\") {
            throw StoreError.invalidPath
        }
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
        if parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) {
            throw StoreError.invalidPath
        }
    }

    static func header(recordingID: UUID, noncePrefix: Data) -> Data {
        precondition(noncePrefix.count == 4)
        var data = Data()
        data.append(magic)
        append(UInt16(1), to: &data)
        append(UInt16(headerLength), to: &data)
        data.append(uuidBytes(recordingID))
        append(UInt32(SpeechAudioFormat.sampleRate), to: &data)
        append(UInt16(1), to: &data)
        append(UInt16(1), to: &data)
        data.append(noncePrefix)
        return data
    }

    static func frame(
        index: UInt32, samples: [Float], recordingID: UUID, noncePrefix: Data, fileKey: SymmetricKey
    ) throws -> Data {
        if samples.isEmpty || samples.count > samplesPerFrame { throw StoreError.invalidAudio }
        let plain = SpeechAudioFormat.data(from: samples)
        let nonceData = nonce(prefix: noncePrefix, index: index)
        let box = try AES.GCM.seal(
            plain,
            using: fileKey,
            nonce: try AES.GCM.Nonce(data: nonceData),
            authenticating: aad(recordingID: recordingID, index: index)
        )
        let payload = box.ciphertext + box.tag
        var data = Data()
        append(index, to: &data)
        append(UInt32(plain.count), to: &data)
        append(UInt32(payload.count), to: &data)
        data.append(payload)
        return data
    }

    /// The whole recording as an array (recovery and retry). Pre-sized from the frame headers so growth never frees
    /// plaintext unzeroed; each frame's plaintext is zeroed after it is decoded (add-transcript-player D9). The array
    /// it returns is outside that guarantee.
    static func readSamples(from url: URL, fileKey: SymmetricKey) throws -> [Float] {
        let buffer = try readSampleBuffer(from: url, fileKey: fileKey)
        defer { buffer.zero() }
        return buffer.withSamples(in: 0..<buffer.count) { Array($0) } ?? []
    }

    /// Called with each frame's plaintext after it was zeroed (tests only).
    @TaskLocal static var scratchObserver: (@Sendable (Data) -> Void)?

    /// The whole recording in one zeroable buffer (add-transcript-player D9): the frame headers are read first to size
    /// it, then each frame is decrypted straight into its slice and its plaintext zeroed before the next.
    static func readSampleBuffer(from url: URL, fileKey: SymmetricKey) throws -> DecryptedSamples {
        let file = try Data(contentsOf: url)
        let (uuid, noncePrefix) = try parseHeader(file)
        // Pass 1: validate the frame headers and sum the samples.
        var frames: [(index: UInt32, start: Int, end: Int, samples: Int)] = []
        var offset = headerLength
        var expected: UInt32 = 0
        var total = 0
        while offset < file.count {
            guard offset + 12 <= file.count else { throw StoreError.invalidAudio }
            let index = readUInt32(file, at: offset)
            let plainCount = Int(readUInt32(file, at: offset + 4))
            let cipherCount = Int(readUInt32(file, at: offset + 8))
            guard index == expected, plainCount > 0, plainCount.isMultiple(of: 4), cipherCount == plainCount + 16 else {
                throw StoreError.invalidAudio
            }
            let start = offset + 12
            let end = start + cipherCount
            guard end <= file.count else { throw StoreError.invalidAudio }
            frames.append((index, start, end, plainCount / 4))
            total += plainCount / 4
            offset = end
            expected += 1
        }
        // Pass 2: decrypt each frame into its slice.
        let buffer = DecryptedSamples(count: total)
        var position = 0
        do {
            for frame in frames {
                let payload = file.subdata(in: frame.start..<frame.end)
                let box = try AES.GCM.SealedBox(
                    nonce: try AES.GCM.Nonce(data: nonce(prefix: noncePrefix, index: frame.index)),
                    ciphertext: payload.prefix(payload.count - 16),
                    tag: payload.suffix(16)
                )
                var plain = try AES.GCM.open(
                    box, using: fileKey, authenticating: aad(recordingID: uuid, index: frame.index))
                defer {
                    plain.resetBytes(in: 0..<plain.count)
                    scratchObserver?(plain)
                }
                guard plain.count == frame.samples * 4 else { throw StoreError.invalidAudio }
                try buffer.write(frame: plain, at: position)
                position += frame.samples
            }
        } catch {
            buffer.zero()
            throw error
        }
        return buffer
    }

    /// Bytes on disk for one frame of `samples` samples.
    static func frameLength(samples: Int) -> Int {
        frameOverhead + samples * MemoryLayout<Float>.size
    }

    /// Reads every complete frame of a file that may end mid-write. Reading stops at the first frame whose header,
    /// length or tag fails. That is corruption (`corrupt`) if it is the first frame or if a later frame
    /// authenticates where the journal would have written it. Otherwise it is a torn tail (`tornTail`).
    /// The journal forces only every 10th frame to the disk, so after a power loss the tail can be several
    /// zero-filled or stale frames long. Every frame before the last holds a full second, so frame `k` after
    /// the failed one starts `k` full frames later. `validLength` is the header plus the frames returned.
    static func readCompleteFrames(from url: URL, fileKey: SymmetricKey) throws -> (
        samples: [Float], validLength: Int, tornTail: Bool, corrupt: Bool
    ) {
        let file = try Data(contentsOf: url)
        let (uuid, noncePrefix) = try parseHeader(file)
        var offset = headerLength
        var samples: [Float] = []
        var expected: UInt32 = 0
        func open(at offset: Int, index: UInt32) -> (plain: Data, end: Int)? {
            openFrame(file, at: offset, index: index, recordingID: uuid, noncePrefix: noncePrefix, fileKey: fileKey)
        }
        while offset < file.count {
            // Each frame's plaintext and decoded copy are zeroed once appended (add-transcript-player D9).
            guard var frame = open(at: offset, index: expected),
                var decoded = try? SpeechAudioFormat.samples(from: frame.plain)
            else {
                if expected == 0 { return (samples, offset, false, true) }
                let full = frameLength(samples: samplesPerFrame)
                var later = offset + full
                var index = expected + 1
                while later + 12 <= file.count {
                    if open(at: later, index: index) != nil { return (samples, offset, false, true) }
                    later += full
                    index += 1
                }
                return (samples, offset, true, false)
            }
            samples.append(contentsOf: decoded)
            frame.plain.resetBytes(in: 0..<frame.plain.count)
            decoded.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
            offset = frame.end
            expected += 1
        }
        return (samples, offset, false, false)
    }

    /// Checks the recording binding and one complete encrypted frame without replay or repair.
    static func authenticatesFirstFrame(_ handle: FileHandle, id: UUID, fileKey: SymmetricKey, interrupted: Bool) throws
        -> Bool
    {
        let limit = headerLength + frameLength(samples: samplesPerFrame)
        var bytes = Data()
        while bytes.count < limit {
            guard let chunk = try handle.read(upToCount: limit - bytes.count), !chunk.isEmpty else { break }
            bytes.append(chunk)
        }
        let header = try parseHeader(bytes)
        guard header.recordingID == id else { throw StoreError.invalidAudio }
        if bytes.count == headerLength { return false }
        if interrupted && isIncompleteFirstFrame(bytes) { return false }
        guard
            openFrame(
                bytes, at: headerLength, index: 0, recordingID: id, noncePrefix: header.noncePrefix, fileKey: fileKey)
                != nil
        else { throw StoreError.invalidAudio }
        return true
    }

    /// A plausible short write has no tag to verify. It must never count as evidence for the audio key.
    private static func isIncompleteFirstFrame(_ file: Data) -> Bool {
        let count = file.count - headerLength
        var fields = file.subdata(in: headerLength..<min(file.count, headerLength + 12))
        fields.append(Data(count: 12 - fields.count))
        let plain = readUInt32(fields, at: 4)
        guard readUInt32(fields, at: 0) == 0, plain.isMultiple(of: 4), plain <= samplesPerFrame * 4,
            count < 8 || plain > 0
        else { return false }
        var cipherLength = Data()
        append(plain + 16, to: &cipherLength)
        let available = min(4, max(0, count - 8))
        return fields[8..<(8 + available)].elementsEqual(cipherLength.prefix(available))
            && count < 12 + Int(plain) + 16
    }

    /// Frame `index` at `offset`, decrypted, and the offset after it; nil when its header, length or tag fails.
    private static func openFrame(
        _ file: Data, at offset: Int, index: UInt32, recordingID: UUID, noncePrefix: Data, fileKey: SymmetricKey
    ) -> (plain: Data, end: Int)? {
        guard file.count - offset >= 12 else { return nil }
        let plainCount = Int(readUInt32(file, at: offset + 4))
        let cipherCount = Int(readUInt32(file, at: offset + 8))
        guard readUInt32(file, at: offset) == index, plainCount > 0, plainCount.isMultiple(of: 4),
            plainCount <= samplesPerFrame * 4, cipherCount == plainCount + 16
        else { return nil }
        let end = offset + 12 + cipherCount
        guard end <= file.count else { return nil }
        let payload = file.subdata(in: (offset + 12)..<end)
        guard
            let box = try? AES.GCM.SealedBox(
                nonce: try AES.GCM.Nonce(data: nonce(prefix: noncePrefix, index: index)),
                ciphertext: payload.prefix(payload.count - 16),
                tag: payload.suffix(16)
            ),
            let plain = try? AES.GCM.open(
                box, using: fileKey, authenticating: aad(recordingID: recordingID, index: index)),
            plain.count == plainCount
        else { return nil }
        return (plain, end)
    }

    static func synchronize(_ handle: FileHandle, frameNumber: Int) throws {
        try handle.synchronize()
        if frameNumber.isMultiple(of: 10) {
            _ = fcntl(handle.fileDescriptor, F_FULLFSYNC)
        }
    }

    private static func parseHeader(_ file: Data) throws -> (recordingID: UUID, noncePrefix: Data) {
        guard file.count >= headerLength, file.prefix(8) == magic else { throw StoreError.invalidAudio }
        let version = readUInt16(file, at: 8)
        let length = readUInt16(file, at: 10)
        guard version == 1, length == headerLength else { throw StoreError.invalidAudio }
        let recordingID = file.subdata(in: 12..<28)
        guard readUInt32(file, at: 28) == UInt32(SpeechAudioFormat.sampleRate) else { throw StoreError.invalidAudio }
        guard readUInt16(file, at: 32) == 1, readUInt16(file, at: 34) == 1 else { throw StoreError.invalidAudio }
        return (uuidFromBytes(recordingID), file.subdata(in: 36..<40))
    }

    private static func aad(recordingID: UUID, index: UInt32) -> Data {
        var data = Data()
        data.append(magic)
        data.append(uuidBytes(recordingID))
        append(index, to: &data)
        return data
    }

    private static func nonce(prefix: Data, index: UInt32) -> Data {
        var data = Data(prefix)
        var wide = UInt64(index).bigEndian
        withUnsafeBytes(of: &wide) { data.append(contentsOf: $0) }
        return data
    }

    private static func uuidBytes(_ uuid: UUID) -> Data {
        var value = uuid.uuid
        return Data(bytes: &value, count: MemoryLayout.size(ofValue: value))
    }

    private static func uuidFromBytes(_ data: Data) -> UUID {
        var bytes = uuid_t(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        withUnsafeMutableBytes(of: &bytes) { raw in
            raw.copyBytes(from: data.prefix(16))
        }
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
        data.withUnsafeBytes { raw in
            UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
        }
    }

    private static func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
        data.withUnsafeBytes { raw in
            UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
        }
    }
}
