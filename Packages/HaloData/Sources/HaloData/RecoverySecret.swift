import CryptoKit
import Foundation
import Security

/// The 128-bit recovery secret and the `recovery.bin` envelope. Nothing here is shown in the UI.
public enum RecoverySecret {
    public static let zeroVector = "aaaa-aaaa-aaaa-aaaa-aaaa-aaaa-aa"

    public static func random() throws -> Data {
        try randomBytes(16)
    }

    /// RFC 4648 Base32, unpadded, lowercase, hyphenated every four characters.
    public static func text(from secret: Data) -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz234567")
        var symbols: [Character] = []
        var buffer = 0
        var bits = 0
        for byte in secret {
            buffer = (buffer << 8) | Int(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                symbols.append(alphabet[(buffer >> bits) & 0x1F])
            }
        }
        if bits > 0 {
            symbols.append(alphabet[(buffer << (5 - bits)) & 0x1F])
        }
        var text = ""
        for (index, symbol) in symbols.enumerated() {
            if index > 0, index.isMultiple(of: 4) { text.append("-") }
            text.append(symbol)
        }
        return text
    }

    /// Decodes exactly the canonical text emitted for a 128-bit key.
    public static func decode(_ text: String) throws -> Data {
        guard text.utf8.count == zeroVector.utf8.count else { throw StoreError.wrongRecoverySecret }
        var secret = Data()
        var buffer: UInt32 = 0
        var bits = 0
        for symbol in text.utf8 where symbol != UInt8(ascii: "-") {
            let value: UInt8
            switch symbol {
            case UInt8(ascii: "a")...UInt8(ascii: "z"): value = symbol - UInt8(ascii: "a")
            case UInt8(ascii: "2")...UInt8(ascii: "7"): value = symbol - UInt8(ascii: "2") + 26
            default: throw StoreError.wrongRecoverySecret
            }
            buffer = (buffer << 5) | UInt32(value)
            bits += 5
            if bits >= 8 {
                bits -= 8
                secret.append(UInt8(truncatingIfNeeded: buffer >> bits))
            }
        }
        guard secret.count == 16, Self.text(from: secret) == text else { throw StoreError.wrongRecoverySecret }
        return secret
    }

    public static func seal(databaseKey: Data, audioKey: Data, secret: Data) throws -> Data {
        guard databaseKey.count == 32, audioKey.count == 32, secret.count == 16 else {
            throw StoreError.fileSystem
        }
        var payload = Data()
        payload.append(databaseKey)
        payload.append(audioKey)
        let sealed = try AES.GCM.seal(payload, using: wrappingKey(secret))
        guard let combined = sealed.combined else { throw StoreError.fileSystem }
        var envelope = Data("HALORK01".utf8)
        var version = UInt16(1).littleEndian
        withUnsafeBytes(of: &version) { envelope.append(contentsOf: $0) }
        envelope.append(combined)
        return envelope
    }

    public static func open(envelope: Data, secret: Data) throws -> (database: Data, audio: Data) {
        guard secret.count == 16, envelope.count > 10 else { throw StoreError.wrongRecoverySecret }
        guard envelope.prefix(8) == Data("HALORK01".utf8) else { throw StoreError.wrongRecoverySecret }
        let version = envelope.withUnsafeBytes { raw in
            UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: 8, as: UInt16.self))
        }
        guard version == 1 else { throw StoreError.wrongRecoverySecret }
        let combined = envelope.suffix(from: 10)
        do {
            let box = try AES.GCM.SealedBox(combined: combined)
            let payload = try AES.GCM.open(box, using: wrappingKey(secret))
            guard payload.count == 64 else { throw StoreError.wrongRecoverySecret }
            return (database: Data(payload.prefix(32)), audio: Data(payload.suffix(32)))
        } catch let error as StoreError {
            throw error
        } catch {
            throw StoreError.wrongRecoverySecret
        }
    }

    private static func wrappingKey(_ secret: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: secret),
            salt: Data("Halo recovery v1".utf8),
            info: Data("wrap".utf8),
            outputByteCount: 32
        )
    }
}

func randomBytes(_ count: Int) throws -> Data {
    var data = Data(count: count)
    let status = data.withUnsafeMutableBytes { raw -> Int32 in
        guard let base = raw.baseAddress else { return errSecAllocate }
        return SecRandomCopyBytes(kSecRandomDefault, raw.count, base)
    }
    guard status == errSecSuccess else { throw StoreError.fileSystem }
    return data
}
