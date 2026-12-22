"""Runs and compares the language model latency bench (`make llm-latency`).

usage: /usr/bin/python3 -I Evals/llm-gate/latency.py run SERVICE --model ID --lock FILE [--repeats N] [--out FILE] [--no-keep]
       /usr/bin/python3 -I Evals/llm-gate/latency.py compare A B --model ID --lock FILE [--blocks N] [--repeats N] [--out FILE] [--no-keep]
       /usr/bin/python3 -I Evals/llm-gate/latency.py report FILE

SERVICE, A and B are optimized Debug `HaloLLM` executables, each inside its own copy of `HaloLLM.xpc` (copy the
whole bundle: the executable needs the files beside it). `run` prints medians for one binary. `compare` runs A B B A
blocks, pairs each A with the B beside it, repeat by repeat, and prints the median and the range of B's change. The
lock is an flock on FILE, the same lock `lockf -k FILE` takes, held for one run or one block. Do not wrap this script
in `lockf` on the same file: it would wait for itself. `report` prints a saved file again. Standard library only.

`--no-keep` runs SERVICE, or B only in `compare`, with `-HaloGateNoKeep`: its ttft scenarios keep no prompt state.
`compare BRANCH BRANCH --no-keep` measures what keeping costs; a build without the option ignores it.
"""
from __future__ import annotations

import argparse
import contextlib
import fcntl
import json
from pathlib import Path
import statistics
import subprocess
import sys

FIXTURES = Path(__file__).resolve().parent
METRICS = ["ttftMs", "wallMs", "decodeTokPerSec", "loadMs", "longestMapMs", "longestStepMs", "peakBytes"]
WIDTH = max(map(len, METRICS))


@contextlib.contextmanager
def locked(path):
    with open(path, "a") as file:
        fcntl.flock(file, fcntl.LOCK_EX)
        yield


def bench(service, label, run, args, no_keep=False):
    command = [service, "-HaloGateLatency", args.model, "-HaloGateRepeats", str(args.repeats),
               "-HaloGateFixtures", str(FIXTURES)] + (["-HaloGateNoKeep"] if no_keep else [])
    output = subprocess.run(command, stdout=subprocess.PIPE, check=True, text=True).stdout
    return [dict(json.loads(line), build=label, run=run) for line in output.splitlines()]


def save(lines, out):
    if out:
        Path(out).write_text("".join(json.dumps(line, sort_keys=True) + "\n" for line in lines))


def groups(lines):
    """Lines by scenario, in the order the bench ran them."""
    found = {}
    for line in lines:
        found.setdefault(line["scenario"], []).append(line)
    return found


def number(value):
    return f"{value / 1e9:.2f}G" if value >= 1e8 else f"{value:.1f}"


def digests(lines):
    return {(line["scenario"], line["digest"]) for line in lines}


def report(lines):
    builds = sorted({line["build"] for line in lines})
    # Operations per GPU command buffer in effect, which the bench sets from the model's tier before MLX starts.
    buffers = sorted({f"{line['build']}:{line.get('operationsPerBuffer') or 'default'}" for line in lines})
    print(f"model={lines[0]['model']} builds={','.join(builds)} opsPerBuffer={','.join(buffers)}")
    for scenario, rows in groups(lines).items():
        tokens = sorted({(row["promptTokens"], row["generatedTokens"]) for row in rows})
        passed = {row["passed"] for row in rows if "passed" in row}
        reused = sorted({(row["build"], row.get("reusedTokens", 0)) for row in rows})
        print(f"{scenario}  prompt/generated={tokens}" + (f" passed={sorted(passed)}" if passed else "")
              + (f" reused={reused}" if any(count for _, count in reused) else ""))
        for metric in METRICS:
            if not any(metric in row for row in rows):
                continue
            if builds == ["A", "B"]:
                compare_metric(metric, rows)
            else:
                values = [row[metric] for row in rows if metric in row]
                print(f"  {metric:{WIDTH}} median={number(statistics.median(values))} "
                      f"range={number(min(values))}..{number(max(values))} n={len(values)}")
    for build in builds:
        mine = [line for line in lines if line["build"] == build]
        if len(digests(mine)) != len(groups(mine)):
            print(f"output: build {build} is NOT deterministic")
    if builds == ["A", "B"]:
        sides = [digests(line for line in lines if line["build"] == build) for build in builds]
        changed = sorted({scenario for scenario, _ in sides[0] ^ sides[1]})
        print("output: identical tokens" if not changed else f"output: DIFFERENT tokens in {changed}")


def compare_metric(metric, rows):
    """Runs 2k and 2k + 1 are neighbours, one of each build (A B, then B A)."""
    values = {(row["build"], row["run"], row["repeat"]): row[metric] for row in rows if metric in row}
    sides = {build: [value for key, value in values.items() if key[0] == build] for build in "AB"}
    changes = []
    for (build, run, repeat), value in values.items():
        other = values.get(("B", run ^ 1, repeat))
        if build == "A" and other is not None and value:
            changes.append((other / value - 1) * 100)
    if not changes:
        # Only one build reports it, as longestMapMs against a build that maps nothing while it loads.
        for build, mine in sides.items():
            if mine:
                print(f"  {metric:{WIDTH}} {build} only: median={number(statistics.median(mine))} "
                      f"range={number(min(mine))}..{number(max(mine))} n={len(mine)}")
        return
    print(f"  {metric:{WIDTH}} A={number(statistics.median(sides['A']))} B={number(statistics.median(sides['B']))} "
          f"change={statistics.median(changes):+.1f}% range={min(changes):+.1f}..{max(changes):+.1f}% "
          f"pairs={len(changes)} lower={sum(change < 0 for change in changes)}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    for name in ("run", "compare"):
        command = commands.add_parser(name)
        for service in ("service",) if name == "run" else ("a", "b"):
            command.add_argument(service)
        command.add_argument("--model", required=True)
        command.add_argument("--lock", required=True)
        command.add_argument("--repeats", type=int, default=5 if name == "run" else 2)
        command.add_argument("--out")
        command.add_argument("--no-keep", action="store_true")
        if name == "compare":
            command.add_argument("--blocks", type=int, default=3)
    commands.add_parser("report").add_argument("file")
    args = parser.parse_args()

    if args.command == "report":
        lines = [json.loads(line) for line in Path(args.file).read_text().splitlines()]
    elif args.command == "run":
        with locked(args.lock):
            lines = bench(args.service, "A", 0, args, args.no_keep)
        save(lines, args.out)
    else:
        lines = []
        for block in range(args.blocks):
            with locked(args.lock):
                for offset, label in enumerate("ABBA"):
                    lines += bench(args.a if label == "A" else args.b, label, block * 4 + offset, args,
                                   label == "B" and args.no_keep)
            save(lines, args.out)
            print(f"block {block + 1}/{args.blocks} done", file=sys.stderr)
    report(lines)


if __name__ == "__main__":
    main()
