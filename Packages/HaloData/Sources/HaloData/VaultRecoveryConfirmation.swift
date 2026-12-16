import CryptoKit
import Foundation
import GRDB

public enum VaultRecoveryStatus: Equatable, Sendable {
    case locked
    case unconfirmedWithPendingKey
    case unconfirmedWithoutPendingKey
    case confirmed
}

/// Encrypted library record that binds the active recovery envelope to the audio key.
enum VaultRecoveryConfirmation {
    static func record(in db: Database, envelope: Data, audioKey: Data) throws {
        let digest = Data(SHA256.hash(data: envelope))
        let proof = Data(HMAC<SHA256>.authenticationCode(for: message(digest), using: SymmetricKey(data: audioKey)))
        try db.execute(
            sql: """
                INSERT INTO vault_recovery_confirmation (singleton, envelope_digest, proof) VALUES (1, ?, ?)
                ON CONFLICT(singleton) DO UPDATE
                SET envelope_digest = excluded.envelope_digest, proof = excluded.proof
                """, arguments: [digest, proof])
    }

    static func verifies(in db: Database, envelope: Data, audioKey: Data) throws -> Bool {
        try audioKeyMatches(in: db, envelope: envelope, audioKey: audioKey) == true
    }

    static func audioKeyMatches(in db: Database, envelope: Data?, audioKey: Data) throws -> Bool? {
        guard try db.tableExists("vault_recovery_confirmation"),
            let row = try Row.fetchOne(
                db, sql: "SELECT envelope_digest, proof FROM vault_recovery_confirmation WHERE singleton = 1")
        else { return nil }
        let storedDigest: Data = row["envelope_digest"]
        let proof: Data = row["proof"]
        if let envelope, Data(SHA256.hash(data: envelope)) != storedDigest { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(
            proof, authenticating: message(storedDigest), using: SymmetricKey(data: audioKey))
    }

    private static func message(_ digest: Data) -> Data {
        Data("Halo vault recovery confirmation v1".utf8) + digest
    }
}
