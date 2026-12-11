"""Private #90 runner. Store evidence before interpreting each launch."""
import json
import os
from pathlib import Path
import re
import subprocess
import sys

out = Path("proof")
lane = sys.argv[1]
target = "HaloCoreTests/CleanupRulesTests/applyIsFast()"
swift = ["swift", "test", "--package-path", "Packages/HaloCore", "--configuration", "debug"]
xcode = ["xcodebuild", "-project", "Halo.xcodeproj", "-scheme", "Halo", "-configuration", "Debug",
         "-destination", "platform=macOS,arch=arm64", "-derivedDataPath", "build/DerivedData",
         "-clonedSourcePackagesDirPath", ".spm", "-onlyUsePackageVersionsFromResolvedFile",
         "COMPILER_INDEX_STORE_ENABLE=NO"]
marker = re.compile(r"PROOF90 " + re.escape(target) + r" ns=(\[\d+(?:, \d+){4}\])")


def capture(command, path, check=True):
    with path.open("w") as stream:
        result = subprocess.run(command, stdout=stream, stderr=subprocess.STDOUT)
    if check:
        result.check_returncode()
    return result.returncode


def walk(node):
    yield node
    for child in node.get("children", []):
        yield from walk(child)


if lane == "swift":
    capture(["swift", "build", "--package-path", "Packages/HaloCore", "-c", "debug", "--build-tests"],
            out / "swift-build.log")
    inventory = out / "swift-inventory.txt"
    capture(swift + ["list", "--skip-build"], inventory)
    expected = {s for s in inventory.read_text().splitlines() if s.startswith("HaloCoreTests.") and "/" in s}
    identifier, = [s for s in expected if s.split(".", 1)[1] == target.split("/", 1)[1]]
    selector = "^" + re.escape(identifier) + r"(?:/CleanupRulesTests\.swift:[0-9]+:[0-9]+)?$"
else:
    os.environ.update(TEST_RUNNER_HALO_SKIP_CAPTURE_TESTS="1", TEST_RUNNER_HALO_TIMING_SLACK="1000")
    capture(xcode + ["build-for-testing"], out / "xcode-build.log")
    inventory = out / "xcode-inventory.txt"
    capture(xcode + ["test-without-building", "-enumerate-tests", "-test-enumeration-style", "flat",
                     "-test-enumeration-format", "text", "-test-enumeration-output-path", str(inventory)],
            out / "xcode-enumerate.log")
    expected = {s.strip() for s in inventory.read_text().splitlines() if re.match(r"^\s*\w+Tests/", s)}
    assert target in expected and len({s.split("/")[0] for s in expected}) == 8, "Incomplete scheme inventory"

failed = False
for pair in range(1, (8 if lane == "swift" else 2) + 1):
    order = ["isolated", "normal"] if pair % 2 else ["normal", "isolated"]
    for mode in order:
        isolated = mode == "isolated"
        folder = out / f"{lane}-{pair}-{mode}"
        folder.mkdir()
        os.environ["HALO_PROOF_LAUNCH"] = folder.name
        os.environ["TEST_RUNNER_HALO_PROOF_LAUNCH"] = folder.name
        log = folder / "run.log"
        if lane == "swift":
            events = folder / "events.jsonl"
            command = swift + ["--skip-build", "--event-stream-output-path", str(events.resolve())]
            if isolated:
                command += ["--filter", selector]
        else:
            bundle = folder / "Test.xcresult"
            command = xcode + ["test-without-building", "-resultBundlePath", str(bundle)]
            if isolated:
                command += ["-only-testing:HaloCoreTests/CleanupRulesTests/applyIsFast()"]
        report = {"command": command, "rc": capture(command, log, check=False)}
        try:
            if lane == "swift":
                records = [json.loads(line) for line in events.read_text().splitlines()]
                functions = {r["payload"]["id"] for r in records
                             if r["kind"] == "test" and r["payload"]["kind"] == "function"}
                actual = {r["payload"]["testID"].rsplit("/", 1)[0] for r in records
                          if r["kind"] == "event" and r["payload"]["kind"] == "testEnded"
                          and r["payload"]["testID"] in functions}
                wanted = {identifier} if isolated else expected
            else:
                details = folder / "tests.json"
                get = ["xcrun", "xcresulttool", "get"]
                capture(get + ["test-results", "tests", "--path", str(bundle)], details)
                capture(get + ["log", "--type", "console", "--path", str(bundle)], folder / "console.log", check=False)
                actual = set()
                for plan in json.loads(details.read_text())["testNodes"]:
                    for group in walk(plan):
                        if group["nodeType"] == "Unit test bundle":
                            for case in walk(group):
                                if case["nodeType"] == "Test Case":
                                    suite = group["name"].removesuffix(".xctest")
                                    actual.add(suite + "/" + case["nodeIdentifier"].removeprefix(suite + "/"))
                wanted = {target} if isolated else expected
            report.update(expected=len(wanted), observed=len(actual),
                          missing=sorted(wanted - actual), extra=sorted(actual - wanted))
            samples = set()
            for path in folder.glob("*.log"):
                samples.update(marker.findall(path.read_text(errors="replace")))
            assert len(samples) == 1, f"Expected one distinct five-sample record, got {samples}"
            ns = json.loads(samples.pop())
            report.update(samples_ns=ns, fastest_ns=min(ns), threshold_pass=min(ns) < 5_000_000)
            assert actual == wanted, "Coverage mismatch"
        except Exception as exc:
            report["evidence_error"] = repr(exc)
        (folder / "report.json").write_text(json.dumps(report, indent=2))
        print(folder, report.get("samples_ns"), report["rc"], report.get("evidence_error", ""), flush=True)
        failed |= bool(report["rc"] or "evidence_error" in report or not report.get("threshold_pass"))
sys.exit(int(failed))
