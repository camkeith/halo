import HaloModels
import HaloUI

extension ModelStoreFailure {
    /// One sentence for the ledger and Diagnostics (design.md D8); no raw error text reaches the UI.
    var sentence: String {
        switch self {
        case .insufficientSpace(let required, let available):
            "Needs \(Self.gigabytes(required)) free. \(Self.gigabytes(available)) is free."
        case .offline: ModelDownloadCopy.offlineLine
        case .download: "Couldn't reach huggingface.co."
        case .integrity: "The download didn't match its checksum, so Halo discarded it."
        case .fileSystem: "Couldn't save the model."
        }
    }

    /// "1.2 GB" (decimal gigabytes, one decimal).
    private static func gigabytes(_ bytes: Int64) -> String {
        String(format: "%.1f GB", Double(bytes) / 1_000_000_000)
    }
}
