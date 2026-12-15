"""Build and verify same-source, unsigned layout evidence. Never launch an app."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))

from release_package import app_fingerprint, sha256


LANES = {"Debug", "Release", "Distribution"}


def clean_commit(root):
    def git(*args):
        return subprocess.check_output(["/usr/bin/git", "--no-optional-locks", *args], cwd=root, text=True)

    if git("status", "--porcelain", "--untracked-files=all"):
        raise ValueError("lane evidence requires a clean source checkout")
    return git("rev-parse", "HEAD").strip()


def evidence_directory(root, lane, commit):
    if lane not in LANES:
        raise ValueError(f"unknown layout lane: {lane}")
    return root / "build/release-lanes/evidence" / commit / lane


def build_product(root, lane, stage):
    derived = stage / "DerivedData"
    settings = "BUILD_SETTINGS=-jobs 2"
    if lane == "Distribution":
        archive = stage / "Distribution.xcarchive"
        command = ["release-lane-archive", f"LANE_ARCHIVE={archive}", f"LANE_DERIVED={derived}"]
        app = archive / "Products/Applications/Halo.app"
    else:
        command = ["release-lane-build", f"CONFIG={lane}", f"DERIVED={derived}"]
        app = derived / "Build/Products" / lane / "Halo.app"
    # Use the checked-in project graph rather than any previously generated project.
    subprocess.run(["make", "generate"], cwd=root, check=True)
    subprocess.run(["make", *command, settings], cwd=root, check=True)
    return app, derived / f"mlx-{lane}-{command[0]}.json"


def build_lane_evidence(root, lane):
    commit = clean_commit(root)
    result = evidence_directory(root, lane, commit)
    if result.exists():
        raise ValueError(f"{lane} evidence already exists for this commit; move it aside before rebuilding")
    result.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=f"{lane}-", dir=result.parent) as temporary:
        stage = Path(temporary)
        app, compiler = build_product(root, lane, stage)
        fingerprint = app_fingerprint(app)
        if clean_commit(root) != commit:
            raise ValueError("source changed during the layout build")
        retained = stage / "evidence"
        retained.mkdir()
        shutil.move(app, retained / "Halo.app")
        shutil.move(compiler, retained / "mlx.json")
        receipt = {"mlx_sha256": sha256(retained / "mlx.json"), "commit": commit, "configuration": lane, "mode": "unsigned-layout", "app_sha256": fingerprint}
        (retained / "lane-receipt.json").write_text(json.dumps(receipt, sort_keys=True) + "\n")
        retained.rename(result)
    return result


def verify_lane_evidence(root, lane):
    commit = clean_commit(root)
    result = evidence_directory(root, lane, commit)
    path = result / "lane-receipt.json"
    if not path.is_file():
        raise ValueError(f"no {lane} evidence for the current commit; run make release-lane-evidence LANE={lane}")
    receipt = json.loads(path.read_text())
    if receipt.get("commit") != commit or receipt.get("configuration") != lane or receipt.get("mode") != "unsigned-layout":
        raise ValueError("lane receipt does not match the source, configuration or unsigned layout mode")
    app = result / "Halo.app"
    if sha256(result / "mlx.json") != receipt.get("mlx_sha256"):
        raise ValueError(f"{lane} compiler evidence does not match its receipt")
    if app_fingerprint(app) != receipt.get("app_sha256"):
        raise ValueError(f"{lane} app does not match its receipt")
    return app


if __name__ == "__main__":
    try:
        if os.environ.get("XCODE_XCCONFIG_FILE"):
            raise ValueError("unset XCODE_XCCONFIG_FILE before building lane evidence")
        root = Path(__file__).resolve().parents[1]
        result = build_lane_evidence(root, sys.argv[1])
        print(f"ok {sys.argv[1]} unsigned layout evidence: {result.relative_to(root)}")
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"error: {error}")