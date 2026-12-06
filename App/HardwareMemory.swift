import Darwin

/// `sysctl hw.memsize`, read once for the model recommendation. A failed call leaves the recommendation
/// unavailable and does not change which speech and cleanup models onboarding already downloads.
enum HardwareMemory {
    static let bytes: UInt64? = read()

    private static func read() -> UInt64? {
        var value: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        guard sysctlbyname("hw.memsize", &value, &size, nil, 0) == 0 else { return nil }
        guard size == MemoryLayout<UInt64>.size, value > 0 else { return nil }
        return value
    }
}
