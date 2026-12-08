import CryptoKit
import Foundation
import Testing
import os

@testable import HaloCore

@Suite struct VerifierPauseTests {
    @Test func heldPauseStopsReadsUntilReleased() async throws {
        let mebibyte = 1024 * 1024
        let data = Data((0..<(12 * mebibyte)).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let hex = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let file = ModelFile(path: "big.bin", size: Int64(data.count), sha256: hex)
        let url = FileManager.default.temporaryDirectory.appending(path: "halo-pause-\(UUID().uuidString).bin")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let paused = OSAllocatedUnfairLock(initialState: true)
        let bytesRead = OSAllocatedUnfairLock(initialState: 0)
        let finished = OSAllocatedUnfairLock(initialState: false)
        let task = Task.detached {
            defer { finished.withLock { $0 = true } }
            try ModelVerifier.verifyFile(
                file, at: url, shouldPause: { paused.withLock { $0 } },
                onRead: { count in bytesRead.withLock { $0 += count } })
        }

        try await Task.sleep(for: .milliseconds(200))
        #expect(!finished.withLock { $0 })
        #expect(bytesRead.withLock { $0 } <= 4 * mebibyte)

        paused.withLock { $0 = false }
        try await task.value
        #expect(finished.withLock { $0 })
        #expect(bytesRead.withLock { $0 } == 12 * mebibyte)
    }

    @Test func publicCallsNeverPause() throws {
        let data = Data("halo".utf8)
        let hex = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let url = FileManager.default.temporaryDirectory.appending(path: "halo-nopause-\(UUID().uuidString).bin")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = ModelFile(path: "small.bin", size: Int64(data.count), sha256: hex)
        #expect(throws: Never.self) { try ModelVerifier.verifyFile(file, at: url) }
        #expect(throws: Never.self) { try ModelVerifier.verifyFile(file, at: url, shouldPause: { false }) }
    }
}
