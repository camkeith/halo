"""Runs the built test products in lanes, each its own process, and checks every lane's result (make test-lanes).

One xcodebuild runs every bundle one test at a time. Lanes keep that inside a process, because many tests measure time,
and run processes side by side. Threads in one process do not help HaloDataTests: they wait on SQLite's global lock.
A bundle in test-shards.json is split; its last shard is every suite the others do not name, so a new or renamed suite
always runs. The windows of HaloAppTests and HaloUITests share one screen, so they stay in one lane. That lane runs
alone, after the others: its tests wait for focus and look for files in the temporary folder that every lane shares.
"""

import glob
import json
import os
import re
import subprocess
import sys
import time

PACKAGES = [
    "HaloCoreTests", "HaloModelsTests", "HaloPlatformTests", "HaloNotesTests", "HaloSpeechEngineTests",
    "HaloLLMEngineTests",
]
RESULTS = "build/test-results"
ALONE = "windows"


def shard(shards, bundle, number):
    """xcodebuild's arguments for shard `number` (from 1) of `bundle`."""
    named = shards[bundle]
    if number <= len(named):
        return [f"-only-testing:{bundle}/{suite}" for suite in named[number - 1]]
    rest = [f"-skip-testing:{bundle}/{suite}" for suites in named for suite in suites]
    return [f"-only-testing:{bundle}", *rest]


def lanes(part, shards):
    whole = lambda *bundles: [f"-only-testing:{bundle}" for bundle in bundles]
    data = {f"data-{n}": shard(shards, "HaloDataTests", n) for n in range(1, len(shards["HaloDataTests"]) + 2)}
    parts = {
        # One Mac with many cores: the self-hosted runner.
        "all": {"windows": whole("HaloAppTests", "HaloUITests"), "packages": whole(*PACKAGES), **data},
        # A hosted Mac has few cores, so each of these runs alone on its own.
        "app-1": {"app-1": shard(shards, "HaloAppTests", 1)},
        "app-2": {"app-2": shard(shards, "HaloAppTests", 2)},
        "packages": {"packages": whole("HaloUITests", "HaloDataTests", *PACKAGES)},
    }
    return parts[part]


def waves(plan):
    """The lanes that run together, in order: every other lane first, then the one that runs alone."""
    together = [name for name in plan if name != ALONE]
    return [wave for wave in (together, [name for name in plan if name == ALONE]) if wave]


def problem(status, summary):
    """Why a lane did not pass, or None."""
    if status != 0:
        return f"xcodebuild exited with {status}"
    if summary.get("result") != "Passed" or summary.get("failedTests") != 0:
        return f"result {summary.get('result')}, {summary.get('failedTests')} failed"
    if not summary.get("passedTests"):
        return "no test ran"
    return None


def read_summary(result):
    out = subprocess.run(
        ["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", result], capture_output=True, text=True)
    return json.loads(out.stdout) if out.returncode == 0 else {}


def main(part):
    with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "test-shards.json")) as file:
        plan = lanes(part, json.load(file))
    # A kept build folder can hold the products of an older SDK too.
    products = max(glob.glob("build/DerivedData/Build/Products/Halo_*.xctestrun"), key=os.path.getmtime)
    subprocess.run(["rm", "-rf", RESULTS], check=True)
    os.makedirs(RESULTS)
    started = time.monotonic()
    running, failed, waiting = {}, [], waves(plan)
    try:
        while running or waiting:
            for name in waiting.pop(0) if not running else []:
                with open(f"{RESULTS}/{name}.log", "w") as log:
                    running[name] = subprocess.Popen(
                        ["xcodebuild", "test-without-building", "-xctestrun", products, "-destination",
                         "platform=macOS,arch=arm64", "-resultBundlePath", f"{RESULTS}/{name}.xcresult",
                         *plan[name]],
                        stdout=log, stderr=subprocess.STDOUT)
            time.sleep(1)
            for name in [name for name, process in running.items() if process.poll() is not None]:
                status = running.pop(name).returncode
                summary = read_summary(f"{RESULTS}/{name}.xcresult")
                reason = problem(status, summary)
                counts = " ".join(f"{key}={summary.get(key)}" for key in ("passedTests", "failedTests", "skippedTests"))
                print(f"{'FAIL' if reason else 'ok'} {name} {time.monotonic() - started:.0f}s {counts}", flush=True)
                if reason:
                    failed.append(name)
                    print(f"  {reason}")
                    with open(f"{RESULTS}/{name}.log", errors="replace") as log:
                        lines = [line.rstrip() for line in log if re.search(r"✘|error: |Restarting after", line)]
                    print("\n".join(f"  {line}" for line in lines[-60:]), flush=True)
    finally:
        for process in running.values():
            process.terminate()
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1] if len(sys.argv) > 1 else "all"))
