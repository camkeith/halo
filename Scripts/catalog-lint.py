"""Lints Halo's bundled language model catalog (add-llm-service D15).

Usage: /usr/bin/python3 -I Scripts/catalog-lint.py <ModelCatalog.json> [<gate fixtures directory>]

Every lab result must come from Halo's Swift gate (harness swiftGate) on the linked engine (EngineVersion.current
in HaloCore and the pins in Package.resolved), with the compiled prompt and gate versions; every spec needs a
40-hex revision and a 64-hex SHA-256 per file; no reference task id may appear in a device fixture; and a result
that carries a speed must come from a build with SWIFT_OPTIMIZATION_LEVEL=-O. Prints one line per problem, naming
the entry, and exits 1 when there is any.
"""

import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
ENGINE_SWIFT = ROOT / "Packages/HaloCore/Sources/HaloCore/LLM/EngineVersion.swift"
CATALOG_SWIFT = ROOT / "Packages/HaloCore/Sources/HaloCore/LLM/ModelCatalog.swift"
RESOLVED = ROOT / "Halo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
DEFAULT_FIXTURES = ROOT / "Evals/llm-gate"
# EngineVersion field to Package.resolved identity.
PINS = {
    "mlxSwift": "mlx-swift",
    "mlxSwiftLM": "mlx-swift-lm",
    "swiftTransformers": "swift-transformers",
    "swiftJinja": "swift-jinja",
}
HEX40 = re.compile(r"^[0-9a-f]{40}$")
HEX64 = re.compile(r"^[0-9a-f]{64}$")
OPTIMIZED = re.compile(r"(^|\s)SWIFT_OPTIMIZATION_LEVEL=-O(\s|$)")


def compiled_engine():
    text = ENGINE_SWIFT.read_text()
    match = re.search(r"static let current = EngineVersion\((.*?)\)", text, re.S)
    if not match:
        sys.exit("catalog-lint: EngineVersion.current not found in " + str(ENGINE_SWIFT))
    return dict(re.findall(r'(\w+): "([^"]+)"', match.group(1)))


def compiled_versions():
    text = CATALOG_SWIFT.read_text()
    versions = {}
    for name in ("currentPromptVersion", "currentGateVersion"):
        match = re.search(r"static let " + name + r" = (\d+)", text)
        if not match:
            sys.exit("catalog-lint: " + name + " not found in " + str(CATALOG_SWIFT))
        versions[name] = int(match.group(1))
    return versions["currentPromptVersion"], versions["currentGateVersion"]


def resolved_engine():
    pins = json.loads(RESOLVED.read_text())["pins"]
    # A revision pin has no version.
    versions = {pin["identity"]: pin["state"].get("version", pin["state"]["revision"]) for pin in pins}
    return {field: versions.get(identity) for field, identity in PINS.items()}


def task_ids(path, key):
    data = json.loads(path.read_text())
    return {item["id"] for item in data.get(key, [])}


def main():
    if len(sys.argv) not in (2, 3):
        sys.exit(__doc__.strip().splitlines()[2])
    catalog_path = pathlib.Path(sys.argv[1])
    fixtures = pathlib.Path(sys.argv[2]) if len(sys.argv) == 3 else DEFAULT_FIXTURES
    problems = []

    engine = compiled_engine()
    resolved = resolved_engine()
    if engine != resolved:
        problems.append(f"EngineVersion.current {engine} differs from Package.resolved {resolved}")
    prompt_version, gate_version = compiled_versions()

    catalog = json.loads(catalog_path.read_text())
    if catalog.get("schema") != 1:
        problems.append(f"header: schema {catalog.get('schema')} is not 1")
    if catalog.get("engine") != engine:
        problems.append(f"header: engine {catalog.get('engine')} is not the linked engine {engine}")
    if catalog.get("promptVersion") != prompt_version:
        problems.append(f"header: promptVersion {catalog.get('promptVersion')} is not {prompt_version}")
    if catalog.get("gateVersion") != gate_version:
        problems.append(f"header: gateVersion {catalog.get('gateVersion')} is not {gate_version}")

    for entry in catalog.get("entries", []):
        spec = entry.get("spec", {})
        name = entry.get("displayName") or spec.get("id", "?")
        if not HEX40.match(spec.get("revision", "")):
            problems.append(f"{name}: spec revision is not 40 lowercase hex")
        files = spec.get("files") or []
        if not files:
            problems.append(f"{name}: spec lists no files")
        for file in files:
            if not HEX64.match(file.get("sha256", "")):
                problems.append(f"{name}: {file.get('path', '?')} has no 64-hex sha256")
            if not isinstance(file.get("size"), int) or file["size"] <= 0:
                problems.append(f"{name}: {file.get('path', '?')} has no size")
        for result in entry.get("results", []):
            label = f"{name} {result.get('job', '?')} result"
            if result.get("harness") != "swiftGate":
                problems.append(f"{label}: harness {result.get('harness')} is not swiftGate")
            if result.get("engine") != engine:
                problems.append(f"{label}: engine {result.get('engine')} is not the linked engine {engine}")
            if result.get("promptVersion") != catalog.get("promptVersion") or result.get("promptVersion") != prompt_version:
                problems.append(f"{label}: promptVersion {result.get('promptVersion')} is not {prompt_version}")
            if result.get("gateVersion") != catalog.get("gateVersion") or result.get("gateVersion") != gate_version:
                problems.append(f"{label}: gateVersion {result.get('gateVersion')} is not {gate_version}")
            if result.get("speed") is not None and not OPTIMIZED.search(result.get("build", "")):
                problems.append(f"{label}: has a speed from build '{result.get('build', '')}' without SWIFT_OPTIMIZATION_LEVEL=-O")

    try:
        for kind in ("ask", "notes"):
            device_file = fixtures / f"{kind}-device.json"
            reference_file = fixtures / f"{kind}-reference.json"
            key = "tasks" if kind == "ask" else "actionItems"
            shared = task_ids(device_file, key) & task_ids(reference_file, key)
            for task in sorted(shared):
                problems.append(f"{device_file.name}: reference task id {task} appears in the device fixture")
    except (OSError, ValueError, KeyError) as error:
        problems.append(f"fixtures in {fixtures}: {error}")

    for problem in problems:
        print("catalog-lint: " + problem)
    if problems:
        return 1
    print(f"ok catalog-lint {catalog_path} ({len(catalog.get('entries', []))} entries)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
