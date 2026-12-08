import Foundation
import HaloCore
import HaloSpeechEngine

#if HALO_DISTRIBUTION
    guard let policy = PeerSigningPolicy.distribution() else { fatalError("peer configuration invalid") }
    let peerSigning: PeerSigningPolicy? = policy
#else
    let peerSigning: PeerSigningPolicy? = nil
#endif

// Before anything touches FluidAudio (add-speech-service D9).
SpeechLibraryLogging.apply()
// Silences llama.cpp and ggml before the cleanup model loads (add-dictation-cleanup D7).
LlamaRuntime.start()
// The live engine loads nothing yet: the first speech request starts the loads (D3).
let engine = SpeechEngine()
ServiceHost.run(
    kind: .speech,
    peerSigning: peerSigning,
    interface: { NSXPCInterface(with: HaloSpeechServiceXPC.self) },
    makeResponder: { SpeechServiceResponder(ping: $0, engine: engine) }
)
