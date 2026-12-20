#!/usr/bin/python3
"""Run a local Apple Development-signed sandbox comparison. No permissions are requested."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path


PREFIX = "io.github.camkeith.halo.probe."


def command(*args, **kwargs):
    return subprocess.run(args, check=True, capture_output=True, **kwargs)


def signing_identity():
    result = command("security", "find-identity", "-v", "-p", "codesigning", text=True).stdout
    candidates = re.findall(r'^\s*\d+\) ([0-9A-F]{40}) "Apple Development:', result, re.MULTILINE)
    if len(candidates) != 1:
        raise RuntimeError("This probe requires exactly one available Apple Development identity.")
    return candidates[0]


def build_app(root, binary, identity, role, sandbox):
    app = root / f"{role}.app"
    contents = app / "Contents"
    executable = contents / "MacOS" / "SandboxProbe"
    executable.parent.mkdir(parents=True)
    shutil.copy2(binary, executable)
    (contents / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": PREFIX + role,
        "CFBundleExecutable": executable.name,
        "CFBundlePackageType": "APPL",
        "CFBundleName": "Halo Sandbox Probe",
        "CFBundleVersion": "1",
        "LSMinimumSystemVersion": "26.0",
        "NSMicrophoneUsageDescription": "Measure microphone permission in a local Halo test build.",
    }))
    entitlements = {"com.apple.security.device.audio-input": True}
    if sandbox:
        entitlements.update({
            "com.apple.security.app-sandbox": True,
            "com.apple.security.network.client": True,
        })
    entitlements_path = root / f"{role}.plist"
    entitlements_path.write_bytes(plistlib.dumps(entitlements))
    command("codesign", "--force", "--sign", identity, "--options", "runtime", "--timestamp=none",
            "--entitlements", str(entitlements_path), str(app))
    command("codesign", "--verify", "--strict", str(app))
    signed = plistlib.loads(command("codesign", "-d", "--entitlements", ":-", str(app)).stdout)
    if signed != entitlements:
        raise RuntimeError(f"Signed entitlements differ from expected values for {role}.")
    return app, signed


def launch(app, output, *args, wait=False):
    output.touch()
    error = output.with_suffix(".stderr")
    error.touch()
    flags = ("-W", "-g") if wait else ()
    command("open", "-n", *flags, "-a", str(app), "--stdout", str(output), "--stderr", str(error),
            "--args", *args, timeout=25)


def events(path):
    for line in path.read_text().splitlines():
        try:
            yield json.loads(line)
        except json.JSONDecodeError:
            continue


def wait_for_event(path, event, deadline, earliest_uptime=None):
    while time.monotonic() < deadline:
        for record in events(path):
            if record.get("event") != event:
                continue
            if earliest_uptime is None or record.get("uptime", -1) >= earliest_uptime:
                return record
        time.sleep(0.05)
    return None


def compare(root, app, peer, entitlements, role, physical=False):
    peer_log = root / f"{role}-peer.jsonl"
    launch(peer, peer_log, "peer")
    ready = wait_for_event(peer_log, "ready", time.monotonic() + 8)
    if ready is None:
        raise RuntimeError("The local synthetic text fixture did not launch.")
    output = root / f"{role}.jsonl"
    probe_args = ("probe", str(ready["pid"]), str(root / f"{role}-outside-test"))
    if physical:
        output.touch()
        with ThreadPoolExecutor(max_workers=1) as executor:
            running = executor.submit(launch, app, output, *probe_args, "physical", wait=True)
            while not running.done():
                shortcut = wait_for_event(output, "physical_hotkey_ready", time.monotonic() + 0.1)
                if shortcut is not None:
                    print(
                        f'For the {role} probe, keep Halo Sandbox Test frontmost and press '
                        f'{shortcut["chord"]} within {shortcut["timeout_seconds"]:g} seconds '
                        f'(US keyboard position).',
                        file=sys.stderr, flush=True,
                    )
                    break
            running.result()
    else:
        launch(app, output, *probe_args, wait=True)
    receipts = [record for record in events(output) if "event" not in record]
    if len(receipts) != 1:
        raise RuntimeError(f"The {role} probe did not return exactly one result.")
    receipt = receipts[0]
    elapsed = receipt.pop("uptime") - ready["uptime"]
    callback_uptime = receipt.get("physical_hotkey_callback_uptime")
    received = (not physical or callback_uptime is not None) and wait_for_event(
        peer_log, "sample_received", time.monotonic() + 1, earliest_uptime=callback_uptime,
    ) is not None
    return {"signed_entitlements": entitlements, "fixture_received_sample": received,
            "fixture_elapsed_at_lookup_seconds": round(elapsed, 3), **receipt}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--require-fixture-insertion", action="store_true",
        help="Fail unless the separate synthetic text fixture receives the sample in both variants.",
    )
    parser.add_argument(
        "--require-physical-hotkey-insertion", action="store_true",
        help="Wait for a physical shortcut press and require callback delivery and fixture insertion in both variants.",
    )
    args = parser.parse_args()
    identity = signing_identity()
    with tempfile.TemporaryDirectory(prefix="halo-testflight-probe-") as temporary:
        root = Path(temporary).resolve()
        binary = root / "SandboxProbe"
        source = Path(__file__).with_name("TestFlightSandboxProbe.swift")
        command("xcrun", "swiftc", "-parse-as-library", "-module-cache-path", str(root / "ModuleCache"),
                str(source), "-o", str(binary), timeout=120)
        peer, _ = build_app(root, binary, identity, "peer", False)
        results = {}
        for role, sandbox in (("control", False), ("sandbox", True)):
            app, signed = build_app(root, binary, identity, role, sandbox)
            results[role] = compare(root, app, peer, signed, role, physical=args.require_physical_hotkey_insertion)
        print(json.dumps(results, indent=2, sort_keys=True))
        if not results["control"]["outside_scratch_write"] or results["sandbox"]["outside_scratch_write"]:
            raise RuntimeError("The scratch write did not distinguish the control and sandbox.")
        for role, receipt in results.items():
            if args.require_physical_hotkey_insertion and receipt.get("physical_hotkey_delivered") is not True:
                raise RuntimeError(f"The Carbon handler did not receive the physical shortcut in the {role} probe.")
            if args.require_fixture_insertion or args.require_physical_hotkey_insertion:
                if receipt.get("fixture_received_sample") is not True:
                    raise RuntimeError(f"The text fixture did not receive the sample from the {role} probe.")


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, subprocess.SubprocessError) as error:
        if isinstance(error, subprocess.CalledProcessError):
            # Signing inputs stay local. Render compiler diagnostics without echoing signing commands.
            sys.stderr.write(error.stderr.decode(errors="replace") if error.stderr else "Probe command failed.\n")
        else:
            sys.stderr.write(f"{error}\n")
        sys.exit(1)
