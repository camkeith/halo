import Foundation
import HaloCore
import HaloLLMEngine

// The language model service (add-llm-service D3, D10): MLX's cache limit for this Mac, the memory-pressure ladder,
// the dictation gate and the model manager behind the typed interface.
MemoryPolicy.apply(memoryBytes: ProcessInfo.processInfo.physicalMemory)
let gate = GPUGate()
let manager = ModelManager.production(gate: gate)
let monitor = MemoryPressureMonitor { level in Task { await manager.handlePressure(level) } }

withExtendedLifetime(monitor) {
    ServiceHost.run(
        kind: .llm, interface: { NSXPCInterface(with: HaloLLMServiceXPC.self) },
        makeResponder: { LLMServiceResponder(ping: $0, manager: manager, gate: gate) })
}
