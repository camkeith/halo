import Foundation
import HaloCore
import HaloSpeechEngine

// Before anything touches FluidAudio (add-speech-service D9).
SpeechLibraryLogging.apply()
// The live engine loads nothing yet: the first speech request starts the loads (D3).
let engine = SpeechEngine()
ServiceHost.run(
    kind: .speech,
    interface: { NSXPCInterface(with: HaloSpeechServiceXPC.self) },
    makeResponder: { SpeechServiceResponder(ping: $0, engine: engine) }
)
