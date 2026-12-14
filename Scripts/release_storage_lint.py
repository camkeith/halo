"""Check source-level XPC storage confinement without signing or provisioning."""

import json
from pathlib import Path
import plistlib
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[1]
ENTITLEMENTS_SETTING = "CODE_SIGN_ENTITLEMENTS"
KEYCHAIN_GROUPS = "keychain-access-groups"


def entitlements_files(settings):
    scopes = [settings, settings.get("base", {}), *settings.get("configs", {}).values()]
    for scope in scopes:
        for key, value in scope.items():
            if (key == ENTITLEMENTS_SETTING or key.startswith(f"{ENTITLEMENTS_SETTING}[")) and value:
                yield value


def problems(project, root):
    for name, target in sorted(project["targets"].items()):
        if target["type"] != "xpc-service":
            continue
        if any("HaloData" in (dep.get("package"), dep.get("product"), dep.get("target"))
               for dep in target.get("dependencies", [])):
            yield f"{name}: HaloData dependency"

        generated = target.get("entitlements") or {}
        if KEYCHAIN_GROUPS in generated.get("properties", {}):
            yield f"{name}: {KEYCHAIN_GROUPS} in generated entitlements"

        # Inspect both target and project declarations, including configuration overrides.
        paths = set(entitlements_files(target.get("settings", {})))
        paths.update(entitlements_files(project.get("settings", {})))
        for path in sorted(paths - {generated.get("path")}):
            try:
                with (root / path).open("rb") as source:
                    entitlements = plistlib.load(source)
                if not isinstance(entitlements, dict):
                    raise ValueError("expected a plist dictionary")
            except (OSError, ValueError, plistlib.InvalidFileException):
                yield f"{name}: cannot inspect entitlements"
                continue
            if KEYCHAIN_GROUPS in entitlements:
                yield f"{name}: {KEYCHAIN_GROUPS} in entitlements file"


def load_project(spec):
    if spec.suffix == ".json":
        return json.loads(spec.read_bytes())

    def dump(kind):
        return json.loads(subprocess.check_output([
            ROOT / ".tools/xcodegen/bin/xcodegen", "dump", "--spec", spec,
            "--type", kind, "--no-env",
        ], cwd=spec.parent))

    # Parsed output resolves templates, but XcodeGen omits explicit package product names from it.
    project = dump("parsed-json")
    raw = dump("json")
    for name, target in project["targets"].items():
        if target["type"] != "xpc-service":
            continue
        declaration = raw["targets"].get(name, {})
        templates = raw.get("targetTemplates", {})
        pending = [declaration]
        while pending:
            source = pending.pop()
            target.setdefault("dependencies", []).extend(source.get("dependencies", []))
            pending.extend(templates[key] for key in source.get("templates", []))
    return project


def main(spec):
    failures = list(problems(load_project(spec), spec.parent))
    for failure in failures:
        print(f"FAIL releaseStorageConfinement: {failure}", file=sys.stderr)
    if failures:
        return 1
    print("ok releaseStorageConfinement")
    return 0


if __name__ == "__main__":
    sys.exit(main(Path(sys.argv[1]).resolve() if len(sys.argv) == 2 else ROOT / "project.yml"))
