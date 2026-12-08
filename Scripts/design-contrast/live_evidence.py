"""Verify the packet boundary and reproduce pre-acceptance checker evidence."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import runpy
import subprocess
import sys


CHECKER = Path(__file__).resolve().with_name("check.py")
ROOT = CHECKER.parents[2]
INPUTS = ("DESIGN.md", "Design/System/tokens.json")
STREAMS = ("stdout.txt", "stderr.txt")
MEASUREMENT_COUNTS = ("expected", "measured", "passed", "failed", "incomplete", "pending", "advisory")
PACKET_PREFIXES = (b"Scripts/design-contrast/", b"openspec/changes/add-design-contrast-check/")


def git_output(*args):
    result = subprocess.run(["git", "--no-optional-locks", *args], cwd=ROOT, capture_output=True, timeout=15)
    if result.returncode:
        detail = os.fsdecode(result.stderr or result.stdout).strip()
        raise ValueError(f"git {' '.join(args)} exited {result.returncode}: {detail}")
    return result.stdout


def require_commit(revision):
    if not re.fullmatch(r"[0-9a-f]{40}", revision):
        raise ValueError("input revision must be a full lowercase commit SHA")
    if git_output("cat-file", "-t", revision) != b"commit\n":
        raise ValueError(f"input revision {revision} is not a commit")


def verify_boundary(revision):
    require_commit(revision)
    status = git_output("status", "--porcelain=v1", "-z", "--untracked-files=all",
                        "--no-renames", "--ignore-submodules=none")
    diff = git_output("diff", "--name-status", "-z", "--no-renames", "--ignore-submodules=none",
                      revision, "--")
    # Without rename detection, each status record has one path and each diff pair has one path.
    status_paths = (row[3:] for row in status.split(b"\0")[:-1])
    diff_paths = diff.split(b"\0")[1::2]
    outside = [f"{label} path outside allowlist: {os.fsdecode(path)!r}"
               for label, paths in (("status", status_paths), ("diff", diff_paths))
               for path in paths if not path.startswith(PACKET_PREFIXES)]
    if outside:
        raise ValueError("\n".join(outside))
    print("Packet paths confined to the allowlist")


def pinned_inputs(revision):
    require_commit(revision)
    identities = {}
    for name in INPUTS:
        pinned = git_output("show", f"{revision}:{name}")
        if (ROOT / name).read_bytes() != pinned:
            raise ValueError(f"{name} differs from input revision {revision}")
        identities[name] = {"sha256": hashlib.sha256(pinned).hexdigest(), "bytes": len(pinned)}
    return identities


def observe(revision):
    identities = pinned_inputs(revision)
    result = subprocess.run(["/usr/bin/python3", "-I", "-S", str(CHECKER)], cwd=ROOT,
                            capture_output=True, timeout=30)
    if pinned_inputs(revision) != identities:
        raise ValueError("input identities changed during capture")
    return ({"revision": revision, "inputs": identities, "checker_status": result.returncode},
            result.stdout, result.stderr)


def counts(lines, label, fields):
    prefix = label + ": "
    rows = [line[len(prefix):] for line in lines if line.startswith(prefix)]
    pattern = " ".join(rf"{field}=([0-9]+)" for field in fields)
    match = re.fullmatch(pattern, rows[0]) if len(rows) == 1 else None
    if not match:
        raise ValueError(f"missing, duplicate or malformed {label} inventory")
    return tuple(map(int, match.groups()))


def reconcile(stdout):
    # Derive expectations from the input declarations and checker obligations, not report totals.
    checker = runpy.run_path(str(CHECKER))
    design = checker["parse_design"]((ROOT / INPUTS[0]).read_text(encoding="utf-8"))
    tokens = checker["parse_tokens"]((ROOT / INPUTS[1]).read_text(encoding="utf-8"))
    audit = checker["audit_coverage"](design, tokens)
    missing = sum(audit.declared.get(key[:-1], 0) < key.floor for key in audit.required)
    required = len(audit.required)
    lines = stdout.decode("utf-8").splitlines()
    if counts(lines, "Coverage", ("required", "declared", "missing", "findings")) != (
            required, required - missing, missing, len(audit.findings)):
        raise ValueError("Coverage inventory does not match required checks")

    findings, matched, incomplete, _ = checker["compare_slots"](design, tokens, *INPUTS)
    if counts(lines, "Slot parity", ("checked", "matched", "failed", "incomplete")) != (
            len(findings) + matched, matched, len(findings), incomplete):
        raise ValueError("Slot parity inventory does not match required checks")

    slots = len(checker["SLOTS"])
    pairs = sum(len(group.foregrounds) * len(group.backgrounds) for group in tokens.groups.values())
    inventories = {"Opaque hull slots": slots, "Declared pair measurements": pairs * slots,
                   "Dial step": slots, "Ribbon checks": 2 * len(checker["RIBBON_ENDPOINTS"]),
                   "Color limits": (len(checker["NEUTRALS"]) + 1) * slots + len(checker["BASE_SLOTS"])}
    for label, total in inventories.items():
        expected, measured, passed, failed, incomplete, pending, advisory = counts(lines, label, MEASUREMENT_COUNTS)
        if (expected != total or expected != measured + incomplete + pending or measured != passed + failed
                or pending or advisory != (len(checker["HC_BASE"]) if label == "Color limits" else 0)):
            raise ValueError(f"{label} inventory does not reconcile")


def classify(record, stdout, stderr):
    if b"Traceback (most recent call last):" in stderr or b"Traceback (most recent call last):" in stdout:
        raise ValueError("checker traceback")
    status = record["checker_status"]
    if status not in (0, 1):
        raise ValueError(f"checker exit {status}")
    reconcile(stdout)
    if status == 0:
        raise ValueError("clean acceptance is unavailable pending owner decisions")
    if not stderr.strip():
        raise ValueError("checker exit 1 without diagnostics")


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--capture-live", action="store_true")
    mode.add_argument("--verify-live", action="store_true")
    mode.add_argument("--verify-boundary", action="store_true")
    parser.add_argument("--revision", required=True)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--packet", type=Path)
    args = parser.parse_args(argv)
    if args.verify_boundary:
        if args.output is not None or args.packet is not None:
            parser.error("--verify-boundary does not take --output or --packet")
        try:
            verify_boundary(args.revision)
            return 0
        except (ValueError, OSError, subprocess.TimeoutExpired) as error:
            print(f"Packet boundary rejected: {error}", file=sys.stderr)
            return 2
    path = args.output if args.capture_live else args.packet
    if path is None or (args.packet if args.capture_live else args.output) is not None:
        parser.error("use --output for capture or --packet for readback")
    try:
        path = path.resolve()
        if path == ROOT or ROOT in path.parents:
            raise ValueError("packet must be outside the input tree")
        if args.capture_live and path.exists():
            raise ValueError("capture requires a new output directory")
        current = observe(args.revision)
        if args.capture_live:
            path.mkdir()
            for name, data in zip(STREAMS, current[1:]):
                (path / name).write_bytes(data)
            (path / "record.json").write_text(json.dumps(current[0], indent=2, sort_keys=True) + "\n",
                                              encoding="utf-8")
            classify(*current)
            print("Captured checker exit 1; not accepted pending owner decisions")
        else:
            saved = (json.loads((path / "record.json").read_text(encoding="utf-8")),
                     *((path / name).read_bytes() for name in STREAMS))
            if saved[0] != current[0]:
                raise ValueError("record.json differs from the pinned checker result")
            classify(*saved)
            for name, recorded, observed in zip(STREAMS, saved[1:], current[1:]):
                if recorded != observed:
                    raise ValueError(f"{name} differs from the pinned checker result")
            print("Readback matched; not accepted pending owner decisions")
        return 1
    except (OSError, ValueError, subprocess.TimeoutExpired) as error:
        print(f"Live evidence rejected: {error}", file=sys.stderr)
        return 2
