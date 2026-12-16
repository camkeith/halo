import Testing

@testable import HaloSpeechEngine

/// The vendored llama.cpp is the CPU build D6 describes: dot product, repacked Q4_K and llamafile kernels, and no
/// device other than the CPU (no Metal).
@Suite struct LlamaRuntimeTests {
    @Test func cpuFeaturesAreCompiledIn() {
        LlamaRuntime.start()
        let info = LlamaRuntime.systemInfo
        #expect(info.contains("DOTPROD = 1"))
        #expect(info.contains("REPACK = 1"))
        #expect(info.contains("LLAMAFILE = 1"))
    }

    @Test func theOnlyDeviceIsTheCPU() {
        LlamaRuntime.start()
        let devices = LlamaRuntime.backendDevices()
        #expect(devices.count == 1)
        #expect(devices.first?.isCPU == true)
        #expect(!devices.contains { $0.name.contains("Metal") || $0.name.contains("MTL") })
    }
}
