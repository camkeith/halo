# HaloLLMEngineTests fixtures

Small files the language model engine tests load through `Bundle.module` (`resources: [.copy("Fixtures")]`
in `Packages/HaloML/Package.swift`). Fixtures are authored for Halo or cut down from public files, stay a few
kilobytes each, and never contain model weights. No test downloads anything.
