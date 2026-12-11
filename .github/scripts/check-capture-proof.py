"""Verify full-scheme coverage and emit all skips from xcresulttool output."""

import json
from pathlib import Path

expected_bundles = set("""
    HaloAppTests HaloCoreTests HaloUITests HaloModelsTests HaloPlatformTests
    HaloDataTests HaloSpeechEngineTests HaloLLMEngineTests
""".split())
required = {
    "HaloAppTests/LibraryFocusTests/paletteKeysMoveRunAndClose()",
    "HaloAppTests/LibraryMeetingTests/deleteTrashesTheMeetingAndPopsThePage()",
    "HaloAppTests/TryItSessionTests/eachPressStartsTheCaptureBeforeItRecords()",
    "HaloCoreTests/CleanupRulesTests/applyIsFast()",
    "HaloLLMEngineTests/GeneratorTests/mlxRunnerMatchesTheLibraryIterator()",
    "HaloLLMEngineTests/HaloLoaderTests/matchesLoadWeightsBitForBit()",
    "HaloLLMEngineTests/HaloLoaderTests/neverReadsADroppedTensor()",
    "HaloLLMEngineTests/HaloLoaderTests/heldGateStopsReadsUntilReleased()",
    "HaloLLMEngineTests/CalibrationTests/cacheCreationFailureLeavesNoSeed()",
    "HaloLLMEngineTests/LegacyToolFormatTests/matchesPinnedConfigRules()",
}


def cases(node, bundle=None):
    if node["nodeType"] == "Unit test bundle":
        bundle = node["name"]
    if node["nodeType"] == "Test Case":
        yield bundle, node["nodeIdentifier"], node["result"]
    for child in node.get("children", []):
        yield from cases(child, bundle)


summary = json.loads(Path("proof/summary.json").read_text())
tree = json.loads(Path("proof/tests.json").read_text())
passed = set()
bundles = set()
skipped = 0
for root in tree["testNodes"]:
    for bundle, case, result in cases(root):
        identifier = f"{bundle}/{case}"
        if result == "Passed":
            passed.add(identifier)
            bundles.add(bundle)
        if result == "Skipped":
            skipped += 1
        if result != "Passed" or identifier in required:
            print(result, identifier)

print("Summary", summary["result"], "passed", summary["passedTests"],
      "failed", summary["failedTests"], "skipped", summary["skippedTests"])
assert skipped == summary["skippedTests"], (skipped, summary["skippedTests"])
assert bundles == expected_bundles, bundles
assert not required - passed, required - passed
assert summary["failedTests"] == 0 and summary["result"] == "Passed", summary
