import CryptoKit
import Darwin
import Foundation
import HaloCore

enum AudioFile {
    /// The header's sample format (offset 34). Dictation and other recordings write Float32 (add-local-store D8);
    /// meeting tracks write 16-bit PCM, half the bytes (add-meeting-capture D6). Readers accept both.
    enum SampleFormat: UInt16, Sendable {
        case float32 = 1
        case int16 = 2

        // V1 Float32 files use the shipped AAD. Only v2 binds the sample representation.
        var fileVersion: UInt16 { self == .float32 ? 1 : 2 }

        var bytesPerSample: Int { self == .float32 ? 4 : 2 }
    }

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

    static func header(recordingID: UUID, noncePrefix: Data, format: SampleFormat = .float32) -> Data {
        precondition(noncePrefix.count == 4)
        var data = Data()
        data.append(magic)
        append(format.fileVersion, to: &data)
        append(UInt16(headerLength), to: &data)
        data.append(uuidBytes(recordingID))
        append(UInt32(SpeechAudioFormat.sampleRate), to: &data)
        append(UInt16(1), to: &data)
        append(format.rawValue, to: &data)
        data.append(noncePrefix)
        return data
    }

    static func frame(
        index: UInt32, samples: [Float], recordingID: UUID, noncePrefix: Data, fileKey: SymmetricKey,
        format: SampleFormat = .float32
    ) throws -> Data {
        if samples.isEmpty || samples.count > samplesPerFrame { throw StoreError.invalidAudio }
        return try sealFrame(
            index: index, plain: encode(samples, format: format), recordingID: recordingID, noncePrefix: noncePrefix,
            fileKey: fileKey, format: format)
    }

    private static func sealFrame(
        index: UInt32, plain: Data, recordingID: UUID, noncePrefix: Data, fileKey: SymmetricKey, format: SampleFormat
    ) throws -> Data {
        let nonceData = nonce(prefix: noncePrefix, index: index)
        let box = try AES.GCM.seal(
            plain,
            using: fileKey,
            nonce: try AES.GCM.Nonce(data: nonceData),
            authenticating: aad(recordingID: recordingID, index: index, format: format, version: format.fileVersion)
        )
        let payload = box.ciphertext + box.tag
        var data = Data()
        append(index, to: &data)
        append(UInt32(plain.count), to: &data)
        append(UInt32(payload.count), to: &data)
        data.append(payload)
        return data
    }

    enum ReadContext {
        case recording, dictation, meeting
    }

    /// The whole recording as an array (recovery and retry). Pre-sized from the frame headers so growth never frees
    /// plaintext unzeroed; each frame's plaintext is zeroed after it is decoded (add-transcript-player D9). The array
    /// it returns is outside that guarantee.
    static func readSamples(from url: URL, fileKey: SymmetricKey, context: ReadContext = .recording) throws -> [Float] {
        let buffer = try readSampleBuffer(from: url, fileKey: fileKey, context: context)
        defer { buffer.zero() }
        return buffer.withSamples(in: 0..<buffer.count) { Array($0) } ?? []
    }

    /// Called with each frame's plaintext after it was zeroed (tests only).
    @TaskLocal static var scratchObserver: (@Sendable (Data) -> Void)?

    /// The whole recording in one zeroable buffer (add-transcript-player D9): the frame headers are read first to size
    /// it, then each frame is decrypted and decoded straight into its slice and its plaintext zeroed before the next.
    /// Throws `invalidAudio` for a torn or corrupt file, as `readSamples` always has. Both sample formats are read
    /// (add-meeting-capture D6).
    static func readSampleBuffer(from url: URL, fileKey: SymmetricKey, context: ReadContext = .recording) throws
        -> DecryptedSamples
    {
        let file = try Data(contentsOf: url)
        let (uuid, noncePrefix, format, version) = try parseHeader(file, context: context)
        let width = format.bytesPerSample
        // Pass 1: validate the frame headers and sum the samples.
        var frames: [(index: UInt32, start: Int, samples: Int)] = []
        var offset = headerLength
        var expected: UInt32 = 0
        var total = 0
        while offset < file.count {
            guard offset + 12 <= file.count else { throw StoreError.invalidAudio }
            let plainCount = Int(readUInt32(file, at: offset + 4))
            let cipherCount = Int(readUInt32(file, at: offset + 8))
            guard readUInt32(file, at: offset) == expected, plainCount > 0, plainCount.isMultiple(of: width),
                plainCount <= samplesPerFrame * width, cipherCount == plainCount + 16,
                offset + 12 + cipherCount <= file.count
            else { throw StoreError.invalidAudio }
            frames.append((expected, offset, plainCount / width))
            total += plainCount / width
            offset += 12 + cipherCount
            expected += 1
        }
        let legacyMeeting = context == .meeting && version == 1
        if legacyMeeting && frames.isEmpty { throw StoreError.invalidAudio }
        func open(at offset: Int, index: UInt32) -> (plain: Data, end: Int)? {
            openFrame(
                file, at: offset, index: index, recordingID: uuid, noncePrefix: noncePrefix, fileKey: fileKey,
                format: format, version: version)
        }
        // Pass 2: decrypt each frame into its slice.
        let buffer = DecryptedSamples(count: total)
        var position = 0
        do {
            for frame in frames {
                guard var opened = open(at: frame.start, index: frame.index) else { throw StoreError.invalidAudio }
                defer {
                    opened.plain.resetBytes(in: 0..<opened.plain.count)
                    scratchObserver?(opened.plain)
                }
                if frame.index == 0, legacyMeeting {
                    try checkLegacyFormat(firstFrameBytes: opened.plain.count, format: format) {
                        open(at: opened.end, index: 1) != nil
                    }
                }
                try buffer.write(frame: opened.plain, format: format, at: position)
                position += frame.samples
            }
        } catch {
            buffer.zero()
            throw error
        }
        return buffer
    }

    /// Bytes on disk for one frame of `samples` samples.
    static func frameLength(samples: Int, format: SampleFormat = .float32) -> Int {
        frameOverhead + samples * format.bytesPerSample
    }

    /// Float32 as `SpeechAudioFormat` carries it, or 16-bit PCM: each sample clamped to -1...1, scaled by 32,767
    /// and rounded, little-endian.
    static func encode(_ samples: [Float], format: SampleFormat) -> Data {
        switch format {
        case .float32:
            return SpeechAudioFormat.data(from: samples)
        case .int16:
            var data = Data(count: samples.count * 2)
            data.withUnsafeMutableBytes { raw in
                for (index, sample) in samples.enumerated() {
                    let clamped = sample.isNaN ? 0 : min(max(sample, -1), 1)
                    let value = Int16((clamped * 32_767).rounded())
                    raw.storeBytes(of: value.littleEndian, toByteOffset: index * 2, as: Int16.self)
                }
            }
            return data
        }
    }

    /// The samples of one decrypted frame; nil when its length is not whole samples.
    static func decode(_ plain: Data, format: SampleFormat) -> [Float]? {
        switch format {
        case .float32:
            return try? SpeechAudioFormat.samples(from: plain)
        case .int16:
            guard plain.count.isMultiple(of: 2) else { return nil }
            return plain.withUnsafeBytes { raw in
                (0..<(plain.count / 2)).map { index in
                    Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self)))
                        / 32_767
                }
            }
        }
    }

    /// Reads every complete frame of a file that may end mid-write. Reading stops at the first frame whose header,
    /// length or tag fails. That is corruption (`corrupt`) if it is the first frame or if a later frame
    /// authenticates where the journal would have written it. Otherwise it is a torn tail (`tornTail`).
    /// The journal forces only every 10th frame to the disk, so after a power loss the tail can be several
    /// zero-filled or stale frames long. Every frame before the last holds a full second, so frame `k` after
    /// the failed one starts `k` full frames later. `validLength` is the header plus the frames returned.
    static func readCompleteFrames(
        from url: URL, fileKey: SymmetricKey, context: ReadContext = .recording
    ) throws -> (
        samples: [Float], validLength: Int, tornTail: Bool, corrupt: Bool
    ) {
        var samples: [Float] = []
        let scan = try scanCompleteFrames(Data(contentsOf: url), fileKey: fileKey, context: context) {
            samples.append(contentsOf: $0)
        }
        return (samples, scan.validLength, scan.tornTail, scan.corrupt)
    }

    /// `readCompleteFrames` without keeping the samples, so salvaging a long meeting track holds one frame at a time:
    /// the file is mapped, and only the count of samples in its complete frames is returned.
    static func countCompleteFrames(
        from url: URL, fileKey: SymmetricKey, context: ReadContext = .recording
    ) throws -> (samples: Int, validLength: Int, tornTail: Bool, corrupt: Bool) {
        try scanCompleteFrames(Data(contentsOf: url, options: .alwaysMapped), fileKey: fileKey, context: context) {
            _ in
        }
    }

    private static func scanCompleteFrames(
        _ file: Data, fileKey: SymmetricKey, context: ReadContext, frame body: ([Float]) -> Void
    ) throws -> (samples: Int, validLength: Int, tornTail: Bool, corrupt: Bool) {
        let (uuid, noncePrefix, format, version) = try parseHeader(file, context: context)
        let legacyMeeting = context == .meeting && version == 1
        var offset = headerLength
        var samples = 0
        var expected: UInt32 = 0
        func open(at offset: Int, index: UInt32) -> (plain: Data, end: Int)? {
            openFrame(
                file, at: offset, index: index, recordingID: uuid, noncePrefix: noncePrefix, fileKey: fileKey,
                format: format, version: version)
        }
        while offset < file.count {
            // Each frame's plaintext and decoded copy are zeroed once handed on (add-transcript-player D9).
            guard var frame = open(at: offset, index: expected), var decoded = decode(frame.plain, format: format)
            else {
                // A header-only journal is empty. Any data after it with no verified first frame is evidence
                // to retain, including a complete frame whose tag failed.
                if expected == 0 { return (samples, offset, false, true) }
                let full = frameLength(samples: samplesPerFrame, format: format)
                var later = offset + full
                var index = expected + 1
                while later + 12 <= file.count {
                    if open(at: later, index: index) != nil { return (samples, offset, false, true) }
                    later += full
                    index += 1
                }
                return (samples, offset, true, false)
            }
            if expected == 0, legacyMeeting {
                try checkLegacyFormat(firstFrameBytes: frame.plain.count, format: format) {
                    open(at: frame.end, index: 1) != nil
                }
            }
            body(decoded)
            samples += decoded.count
            frame.plain.resetBytes(in: 0..<frame.plain.count)
            decoded.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
            offset = frame.end
            expected += 1
        }
        if legacyMeeting && samples == 0 { throw StoreError.invalidAudio }
        return (samples, offset, false, false)
    }

    /// In a v1 meeting file both representations used the same AAD. A second authenticated frame proves that the
    /// first held a full second. Otherwise only a length impossible in the other format is decisive.
    private static func checkLegacyFormat(
        firstFrameBytes bytes: Int, format: SampleFormat, secondFrameOpens: () -> Bool
    ) throws {
        let fullPCM = samplesPerFrame * SampleFormat.int16.bytesPerSample
        let inferred: SampleFormat
        if bytes > fullPCM {
            inferred = .float32
        } else if !bytes.isMultiple(of: SampleFormat.float32.bytesPerSample) || (bytes == fullPCM && secondFrameOpens())
        {
            inferred = .int16
        } else {
            throw StoreError.invalidAudio
        }
        guard inferred == format else { throw StoreError.invalidAudio }
    }

    /// Frames `first..<first + count` of a finished file of `total` frames, decrypted, reading only those frames, so
    /// a long recording can be streamed a few seconds at a time. Every frame before the last holds a full second, so
    /// frame `k` starts `k` full frames after the header. Throws `invalidAudio`, as `readSamples` does, when a frame
    /// fails, a frame before the last is short, or the last frame does not end the file.
    static func readFrameBuffer(
        from url: URL, fileKey: SymmetricKey, context: ReadContext, first: Int, count: Int, total: Int
    ) throws -> DecryptedSamples {
        guard first >= 0, first < total, count > 0, UInt32(exactly: total) != nil else { throw StoreError.invalidAudio }
        let frames = min(count, total - first)
        let end = first + frames
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let (uuid, noncePrefix, format, version) = try parseHeader(
            try handle.read(upToCount: headerLength) ?? Data(), context: context)
        let full = frameLength(samples: samplesPerFrame, format: format)
        func bytes(from frame: Int, frames: Int) throws -> Data {
            try handle.seek(toOffset: UInt64(headerLength + frame * full))
            return try handle.read(upToCount: frames * full) ?? Data()
        }
        func open(_ data: Data, at offset: Int, index: Int) -> (plain: Data, end: Int)? {
            openFrame(
                data, at: offset, index: UInt32(index), recordingID: uuid, noncePrefix: noncePrefix,
                fileKey: fileKey, format: format, version: version)
        }
        if context == .meeting, version == 1 {
            let start = try bytes(from: 0, frames: 2)
            guard var frame = open(start, at: 0, index: 0) else { throw StoreError.invalidAudio }
            let firstFrameBytes = frame.plain.count
            frame.plain.resetBytes(in: 0..<firstFrameBytes)
            try checkLegacyFormat(firstFrameBytes: firstFrameBytes, format: format) {
                guard var second = open(start, at: frame.end, index: 1) else { return false }
                second.plain.resetBytes(in: 0..<second.plain.count)
                return true
            }
        }
        let data = try bytes(from: first, frames: frames)
        let tailBytes = data.count - (frames - 1) * full - frameOverhead
        let width = format.bytesPerSample
        guard tailBytes > 0, tailBytes.isMultiple(of: width), end == total || data.count == frames * full else {
            throw StoreError.invalidAudio
        }
        let samples = DecryptedSamples(count: (frames - 1) * samplesPerFrame + tailBytes / width)
        var offset = 0
        for index in first..<end {
            guard var frame = open(data, at: offset, index: index) else { throw StoreError.invalidAudio }
            defer {
                frame.plain.resetBytes(in: 0..<frame.plain.count)
                scratchObserver?(frame.plain)
            }
            guard frame.plain.count == (index == total - 1 ? tailBytes : samplesPerFrame * width)
            else { throw StoreError.invalidAudio }
            try samples.write(frame: frame.plain, format: format, at: (index - first) * samplesPerFrame)
            offset = frame.end
        }
        if end == total, try handle.seekToEnd() != UInt64(headerLength + first * full + offset) {
            throw StoreError.invalidAudio
        }
        return samples
    }

    /// Write a new sealed recording to an empty, unpublished file. Silence replaces only the selected samples.
    /// The caller owns the staged file and must discard it on failure. The source is read-only.
    static func writeRedactedMeetingAudio(
        from input: FileHandle, sourceID: UUID, sourceKey: SymmetricKey, frameCount: Int,
        to output: FileHandle, replacementID: UUID, replacementKey: SymmetricKey, replacementPrefix: Data,
        silencing samples: Range<Int>
    ) throws -> Int {
        guard frameCount > 0, let count = UInt32(exactly: frameCount), sourceID != replacementID,
            replacementPrefix.count == 4, samples.lowerBound >= 0, !samples.isEmpty
        else { throw StoreError.invalidAudio }
        let source = try parseHeader(try input.read(upToCount: headerLength) ?? Data(), context: .meeting)
        guard source.recordingID == sourceID else { throw StoreError.invalidAudio }
        let width = source.format.bytesPerSample
        let maxFrameBytes = frameLength(samples: samplesPerFrame, format: source.format)
        func open(_ data: Data, at offset: Int = 0, index: UInt32) -> (plain: Data, end: Int)? {
            openFrame(
                data, at: offset, index: index, recordingID: sourceID, noncePrefix: source.noncePrefix,
                fileKey: sourceKey, format: source.format, version: source.version)
        }
        if source.version == 1 {
            let firstFrames = try input.read(upToCount: 2 * maxFrameBytes) ?? Data()
            guard var first = open(firstFrames, index: 0) else { throw StoreError.invalidAudio }
            let firstFrameBytes = first.plain.count
            first.plain.resetBytes(in: 0..<firstFrameBytes)
            try checkLegacyFormat(firstFrameBytes: firstFrameBytes, format: source.format) {
                guard var second = open(firstFrames, at: first.end, index: 1) else { return false }
                second.plain.resetBytes(in: 0..<second.plain.count)
                return true
            }
            try input.seek(toOffset: UInt64(headerLength))
        }
        try output.write(
            contentsOf: header(
                recordingID: replacementID, noncePrefix: replacementPrefix, format: source.format))
        var silenced = 0
        for index in 0..<count {
            try Task.checkCancellation()
            let frame = try input.read(upToCount: maxFrameBytes) ?? Data()
            guard var opened = open(frame, index: index) else { throw StoreError.invalidAudio }
            defer {
                opened.plain.resetBytes(in: 0..<opened.plain.count)
                scratchObserver?(opened.plain)
            }
            guard opened.end == frame.count, index == count - 1 || frame.count == maxFrameBytes else {
                throw StoreError.invalidAudio
            }
            let start = Int(index) * samplesPerFrame
            let covered = (start..<(start + opened.plain.count / width)).clamped(to: samples)
            if !covered.isEmpty {
                let bytes = ((covered.lowerBound - start) * width)..<((covered.upperBound - start) * width)
                opened.plain.resetBytes(in: bytes)
                silenced += covered.count
            }
            try output.write(
                contentsOf: sealFrame(
                    index: index, plain: opened.plain, recordingID: replacementID, noncePrefix: replacementPrefix,
                    fileKey: replacementKey, format: source.format))
        }
        let trailing = try input.read(upToCount: 1) ?? Data()
        guard trailing.isEmpty else { throw StoreError.invalidAudio }
        return silenced
    }

    /// Checks the recording binding and one complete encrypted frame without replay or repair. Accepts every header
    /// a reader accepts, a meeting track's 16-bit frames included (add-meeting-capture D6).
    static func authenticatesFirstFrame(_ handle: FileHandle, id: UUID, fileKey: SymmetricKey, interrupted: Bool) throws
        -> Bool
    {
        let limit = headerLength + frameLength(samples: samplesPerFrame, format: .float32)
        var bytes = Data()
        while bytes.count < limit {
            guard let chunk = try handle.read(upToCount: limit - bytes.count), !chunk.isEmpty else { break }
            bytes.append(chunk)
        }
        let header = try parseHeader(bytes, context: .meeting)
        guard header.recordingID == id else { throw StoreError.invalidAudio }
        if bytes.count == headerLength { return false }
        if interrupted && isIncompleteFirstFrame(bytes, format: header.format) { return false }
        guard
            openFrame(
                bytes, at: headerLength, index: 0, recordingID: id, noncePrefix: header.noncePrefix, fileKey: fileKey,
                format: header.format, version: header.version)
                != nil
        else { throw StoreError.invalidAudio }
        return true
    }

    /// A plausible short write has no tag to verify. It must never count as evidence for the audio key.
    private static func isIncompleteFirstFrame(_ file: Data, format: SampleFormat) -> Bool {
        let count = file.count - headerLength
        let width = UInt32(format.bytesPerSample)
        var fields = file.subdata(in: headerLength..<min(file.count, headerLength + 12))
        fields.append(Data(count: 12 - fields.count))
        let plain = readUInt32(fields, at: 4)
        guard readUInt32(fields, at: 0) == 0, plain.isMultiple(of: width), plain <= UInt32(samplesPerFrame) * width,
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
        _ file: Data, at offset: Int, index: UInt32, recordingID: UUID, noncePrefix: Data, fileKey: SymmetricKey,
        format: SampleFormat, version: UInt16
    ) -> (plain: Data, end: Int)? {
        guard file.count - offset >= 12 else { return nil }
        let plainCount = Int(readUInt32(file, at: offset + 4))
        let cipherCount = Int(readUInt32(file, at: offset + 8))
        let width = format.bytesPerSample
        guard readUInt32(file, at: offset) == index, plainCount > 0, plainCount.isMultiple(of: width),
            plainCount <= samplesPerFrame * width, cipherCount == plainCount + 16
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
                box, using: fileKey,
                authenticating: aad(recordingID: recordingID, index: index, format: format, version: version)),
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

    private static func parseHeader(_ file: Data, context: ReadContext) throws -> (
        recordingID: UUID, noncePrefix: Data, format: SampleFormat, version: UInt16
    ) {
        guard file.count >= headerLength, file.prefix(8) == magic else { throw StoreError.invalidAudio }
        let version = readUInt16(file, at: 8)
        let length = readUInt16(file, at: 10)
        guard length == headerLength else { throw StoreError.invalidAudio }
        let recordingID = file.subdata(in: 12..<28)
        guard readUInt32(file, at: 28) == UInt32(SpeechAudioFormat.sampleRate) else { throw StoreError.invalidAudio }
        guard readUInt16(file, at: 32) == 1, let format = SampleFormat(rawValue: readUInt16(file, at: 34)),
            version == format.fileVersion || (context == .meeting && version == 1),
            context != .dictation || format == .float32
        else {
            throw StoreError.invalidAudio
        }
        return (uuidFromBytes(recordingID), file.subdata(in: 36..<40), format, version)
    }

    private static func aad(recordingID: UUID, index: UInt32, format: SampleFormat, version: UInt16) -> Data {
        var data = Data()
        data.append(magic)
        data.append(uuidBytes(recordingID))
        append(index, to: &data)
        if version == 2 {
            append(version, to: &data)
            append(format.rawValue, to: &data)
        }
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
