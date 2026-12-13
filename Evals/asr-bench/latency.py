"""Summarize Halo's end-to-end latency log lines (add-asr-benchmarks design.md D11, task 6.1).

usage:
  log show ... | latency.py summarize --fixture NAME [--expect-trials N] [--target BUNDLE] [--out FILE]
                                      [--load-start "{ 1 5 15 }"]
  latency.py clean-scratch DIRECTORY DIRECTORY_ID FILE_ID REFUSAL REFUSAL_ID
  latency.py selftest      (also run by bench.py selftest, so make bench-check covers it)

`make bench-latency` pipes one launch's `log show` output into `summarize` per fixture. Only the `dictation done`
lines are read (codes and milliseconds, never text). The entry for the fixture is added to (or replaces the same
fixture in) the `{"fixtures": [...]}` file that `bench.py publish --latency` reads; the shape is documented at the
top of bench.py. Percentiles are nearest-rank over the inserted trials only.
"""
from __future__ import annotations

import argparse
import errno
import json
import math
import os
import re
import stat
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Dict, Iterable, List, Optional

# `python3 -I` leaves the script's directory off sys.path.
if str(Path(__file__).resolve().parent) not in sys.path:
    sys.path.insert(0, str(Path(__file__).resolve().parent))
from bench import LATENCY_NOTE, LATENCY_P50_MAX_MS, LATENCY_P95_MAX_MS, LATENCY_TARGET, ROOT, percentile  # noqa: E402

OUT = ROOT / "build" / "bench" / "latency.json"
TARGET = LATENCY_TARGET
FIELD = re.compile(r"(?:^|\s)(outcome|route|verify|endToInsertMs)=(\S+)")


def parse_load(text: Optional[str]) -> Optional[List[float]]:
    """`sysctl -n vm.loadavg` ("{ 1.20 3.40 5.60 }") as three floats."""
    numbers = re.findall(r"\d+(?:\.\d+)?", text or "")
    return [float(n) for n in numbers[:3]] if len(numbers) >= 3 else None


def summarize(lines: Iterable[str], fixture: str, target: str, load_start: Optional[List[float]],
              load_end: Optional[List[float]], power: str, expect_trials: Optional[int] = None) -> dict:
    outcomes: Dict[str, int] = {}
    routes: Dict[str, int] = {}
    inserted: List[float] = []
    verified_ax = 0
    count = 0
    for line in lines:
        if "dictation done" not in line:
            continue
        fields = dict(FIELD.findall(line[line.index("dictation done"):]))
        outcome = fields.get("outcome", "unknown")
        count += 1
        outcomes[outcome] = outcomes.get(outcome, 0) + 1
        route = fields.get("route", "none")
        routes[route] = routes.get(route, 0) + 1
        milliseconds = fields.get("endToInsertMs", "none")
        if outcome == "inserted" and milliseconds.isdigit():
            inserted.append(float(milliseconds))
            if route == "axWrite" and fields.get("verify") == "verified":
                verified_ax += 1
    p50, p95 = percentile(inserted, 50), percentile(inserted, 95)
    maximum = max(inserted, default=None)
    if expect_trials is not None and not (
        target == TARGET and expect_trials > 0 and count == verified_ax == expect_trials
        and maximum is not None and math.isfinite(maximum) and p50 <= LATENCY_P50_MAX_MS and p95 <= LATENCY_P95_MAX_MS
    ):
        raise ValueError(f"{fixture}: expected {expect_trials} timed, verified axWrite trials into {TARGET}, "
                         f"p50 <= {LATENCY_P50_MAX_MS} ms, p95 <= {LATENCY_P95_MAX_MS} ms and a finite maximum. "
                         f"Got target={target} count={count} "
                         f"inserted={len(inserted)} verifiedAxWrite={verified_ax} p50={p50} p95={p95} max={maximum} "
                         f"outcomes={outcomes} routes={routes}")
    return {"fixture": fixture, "count": count, "inserted": len(inserted), "p50": p50,
            "p95": p95, "max": maximum, "outcomes": outcomes,
            "routes": routes, "target": target, "loadAverage": {"start": load_start, "end": load_end},
            "power": power, "note": LATENCY_NOTE}


def merge(path: Path, entry: dict) -> None:
    """Adds the entry to the summary file, replacing an earlier entry for the same fixture."""
    fixtures = json.loads(path.read_text())["fixtures"] if path.exists() else []
    fixtures = [f for f in fixtures if f.get("fixture") != entry["fixture"]] + [entry]
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps({"fixtures": fixtures}, indent=2) + "\n")


def command(args: List[str]) -> str:
    try:
        return subprocess.run(args, capture_output=True, text=True, check=False).stdout
    except OSError:
        return ""


def power_source() -> str:
    """The power source `pmset -g batt` names first, for example "AC Power" (as AsrBenchTests records it)."""
    line = (command(["/usr/bin/pmset", "-g", "batt"]).splitlines() or [""])[0].strip()
    parts = line.split("'")
    return parts[1] if len(parts) >= 3 else (line or "unknown")


def cmd_summarize(args: argparse.Namespace) -> int:
    entry = summarize(sys.stdin, args.fixture, args.target, parse_load(args.load_start),
                      parse_load(command(["/usr/sbin/sysctl", "-n", "vm.loadavg"])), power_source(), args.expect_trials)
    merge(Path(args.out), entry)
    print(f"{entry['fixture']}: count={entry['count']} inserted={entry['inserted']} p50={entry['p50']} "
          f"p95={entry['p95']} max={entry['max']} outcomes={entry['outcomes']} routes={entry['routes']}")
    return 0


def identity(info: os.stat_result) -> str:
    return f"{info.st_dev}:{info.st_ino}"


def clean_scratch(directory: Path, directory_id: str, file_id: str, refusal: str, refusal_id: str) -> None:
    # Pin the directory while checking and unlinking its entry so a replacement directory is never traversed.
    try:
        fd = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    except OSError as error:
        if error.errno in (errno.ENOENT, errno.ENOTDIR, errno.ELOOP):
            return
        raise
    try:
        info = os.fstat(fd)
        if identity(info) != directory_id or info.st_uid != os.getuid() or info.st_mode & 0o077:
            return
        entries = [("scratch.txt", file_id)]
        if refusal.startswith("refusal.") and Path(refusal).name == refusal:
            entries.append((refusal, refusal_id))
        for name, recorded_id in entries:
            try:
                item = os.stat(name, dir_fd=fd, follow_symlinks=False)
                if stat.S_ISREG(item.st_mode) and item.st_uid == os.getuid() and identity(item) == recorded_id:
                    os.unlink(name, dir_fd=fd)
            except FileNotFoundError:
                pass
        try:
            if identity(directory.lstat()) == directory_id:
                directory.rmdir()
        except OSError as error:
            if error.errno not in (errno.ENOENT, errno.ENOTDIR, errno.ENOTEMPTY, errno.EEXIST):
                raise
    finally:
        os.close(fd)


# Selftest --------------------------------------------------------------------------------------------------------------

def done_line(outcome: str, route: str, milliseconds: str) -> str:
    return ("2026-12-06 10:00:00.000000-0800 0x1 Default 0x0 1 0 Halo: [io.github.camkeith.halo:app] dictation done "
            f"mode=pushToTalk outcome={outcome} reason=none route={route} class=native "
            f"verify={'verified' if outcome == 'inserted' else 'none'} restore=none "
            f"receipt=no engine=ultra audioMs=3000 endToInsertMs={milliseconds} pauses=0 cleanup=model "
            "cleanupReason=none cleanupTrip=none cleanupMs=120")


def selftest_checks(check) -> None:
    # 30 inserted trials of 10 to 300 ms in scrambled order, one failed trial, and lines that are not trials.
    values = [(n * 7) % 30 + 1 for n in range(30)]
    lines = ["transcribe file cleanup=model cleanupReason=none cleanupTrip=none cleanupMs=90"]
    lines += [done_line("inserted", "axWrite", str(v * 10)) for v in values]
    lines.append(done_line("failed", "none", "none").replace("reason=none", "reason=noSpeechEngine", 1))
    entry = summarize(lines, "latency-3s", TARGET, [1.0, 2.0, 3.0], [4.0, 5.0, 6.0], "AC Power")
    check("latency distinct values", sorted(values) == list(range(1, 31)))
    check("latency count", entry["count"] == 31 and entry["inserted"] == 30, str(entry))
    check("latency p50 nearest-rank", entry["p50"] == 150.0, str(entry["p50"]))
    check("latency p95 nearest-rank", entry["p95"] == 290.0, str(entry["p95"]))
    check("latency max", entry["max"] == 300.0, str(entry["max"]))
    check("latency failed excluded", entry["outcomes"] == {"inserted": 30, "failed": 1}, str(entry["outcomes"]))
    check("latency routes", entry["routes"] == {"axWrite": 30, "none": 1}, str(entry["routes"]))
    check("latency fields", entry["target"] == TARGET and entry["power"] == "AC Power"
          and entry["loadAverage"] == {"start": [1.0, 2.0, 3.0], "end": [4.0, 5.0, 6.0]}
          and "capture hub" in entry["note"], str(entry))

    empty = summarize([], "latency-6s", TARGET, None, None, "unknown")
    check("latency empty input", empty["count"] == 0 and empty["inserted"] == 0 and empty["p50"] is None
          and empty["p95"] is None and empty["max"] is None and empty["outcomes"] == {}, str(empty))
    check("latency load parse", parse_load("{ 48.43 60.34 73.63 }") == [48.43, 60.34, 73.63]
          and parse_load("") is None)

    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "latency.json"
        merge(path, entry)
        merge(path, empty)
        merge(path, dict(entry, count=1))
        fixtures = json.loads(path.read_text())["fixtures"]
        check("latency merge", [f["fixture"] for f in fixtures] == ["latency-6s", "latency-3s"]
              and fixtures[1]["count"] == 1, str(fixtures))

        def collect(trials: List[str], *options: str) -> subprocess.CompletedProcess:
            return subprocess.run([sys.executable, "-I", __file__, "summarize", "--fixture", "latency-3s",
                                   "--out", str(path), *options], input="\n".join(trials), text=True,
                                  capture_output=True, check=False)

        first = done_line("inserted", "axWrite", "300")
        last = done_line("inserted", "axWrite", "500")
        wrong = done_line("failed", "none", "none").replace("reason=none", "reason=wrongTarget", 1)
        strict = ["--expect-trials", "2"]
        passed = collect([last, first], *strict)
        saved = path.read_bytes()
        measured = json.loads(saved)["fixtures"][-1]
        check("latency custom count and inclusive budgets", passed.returncode == 0 and measured["count"] == 2
              and measured["p50"] == 300 and measured["p95"] == 500, passed.stderr)
        for name, trials, options, diagnostic in [
            ("wrong target", [wrong, wrong], strict, "verifiedAxWrite=0"),
            ("incomplete", [first], strict, "count=1"),
            ("extra", [first, first, first], strict, "count=3"),
            ("wrong route", [first, done_line("inserted", "paste", "20")], strict, "verifiedAxWrite=1"),
            ("unverified", [first, last.replace("verify=verified", "verify=unverified")], strict, "verifiedAxWrite=1"),
            ("missing timing", [first, done_line("inserted", "axWrite", "none")], strict, "inserted=1"),
            ("p50", [done_line("inserted", "axWrite", "301"), last], strict, "p50=301"),
            ("p95", [first, done_line("inserted", "axWrite", "501")], strict, "p95=501"),
            ("target bundle", [first, last], strict + ["--target", "other.bundle"], "other.bundle"),
            ("zero trials", [], ["--expect-trials", "0"], "count=0"),
            ("nonfinite maximum", [first] * 30 + [done_line("inserted", "axWrite", "9" * 400)],
             ["--expect-trials", "31"], "max=inf"),
        ]:
            rejected = collect(trials, *options)
            check(f"latency refuses {name} and preserves receipt", rejected.returncode != 0
                  and diagnostic in rejected.stderr and path.read_bytes() == saved, rejected.stderr)

        passed = collect([first] * 30 + [done_line("inserted", "axWrite", "10000")], "--expect-trials", "31")
        measured = json.loads(path.read_bytes())["fixtures"][-1]
        check("latency keeps finite slowest trial", passed.returncode == 0 and measured["max"] == 10000
              and measured["p50"] == measured["p95"] == 300, passed.stderr)

        diagnostic = collect([wrong])
        entry = json.loads(path.read_bytes())["fixtures"][-1]
        check("latency diagnostic accepts no insertion", diagnostic.returncode == 0 and entry["count"] == 1
              and entry["inserted"] == 0 and entry["p95"] is None, diagnostic.stderr)


    selftest_scratch_cleanup(check)
    if sys.platform == "darwin":
        selftest_scratch_wait(check)


def selftest_scratch_cleanup(check) -> None:
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        for case in ("owned", "replacement file", "replacement directory", "symlink", "foreign sibling", "replacement marker"):
            directory = root / case
            directory.mkdir(mode=0o700)
            document = directory / "scratch.txt"
            document.write_text("benchmark")
            marker = directory / "refusal.owned"
            marker.touch()
            arguments = (str(directory), identity(directory.lstat()), identity(document.lstat()),
                         marker.name, identity(marker.lstat()))
            foreign = root / "foreign"
            foreign.write_text("foreign")
            if case == "replacement file":
                foreign.replace(document)
            elif case == "replacement directory":
                moved = root / "moved directory"
                directory.rename(moved)
                directory.mkdir(mode=0o700)
                document.write_text("foreign")
            elif case == "symlink":
                document.unlink()
                document.symlink_to(foreign)
            elif case == "foreign sibling":
                foreign = directory / "keep.txt"
                foreign.write_text("foreign")
            elif case == "replacement marker":
                foreign.replace(marker)

            result = subprocess.run([sys.executable, "-I", __file__, "clean-scratch", *arguments],
                                    capture_output=True, text=True, check=False)
            check(f"latency scratch cleanup {case} status", result.returncode == 0, result.stderr)
            if case == "owned":
                check("latency scratch cleanup removes owned entries", not directory.exists())
            elif case == "replacement file":
                check("latency scratch cleanup preserves replaced file", document.read_text() == "foreign")
            elif case == "replacement directory":
                check("latency scratch cleanup preserves replaced directory",
                      document.read_text() == "foreign" and (moved / document.name).read_text() == "benchmark")
            elif case == "symlink":
                check("latency scratch cleanup preserves replacement symlink",
                      document.is_symlink() and foreign.read_text() == "foreign")
            elif case == "foreign sibling":
                check("latency scratch cleanup preserves foreign sibling",
                      not document.exists() and not marker.exists() and foreign.read_text() == "foreign")
            elif case == "replacement marker":
                check("latency scratch cleanup preserves replaced marker",
                      not document.exists() and marker.read_text() == "foreign")


def selftest_scratch_wait(check) -> None:
    # Run the generated wait and EXIT trap with stubbed launches and process operations. Stop before log collection.
    stubs = """
alive=yes
open() {
    [ "$1" = -a ] && return 0
    case "$1:$test_case" in
        -g:refused) printf 'wrongTarget\\n' > "$refusal" ;;
        -g:missing) mv "$refusal" marker-moved ;;
        -g:linked) ln "$refusal" marker-link ;;
        -g:replaced|-g:completed)
            printf 'foreign value' > marker-new
            mv marker-new "$refusal"
            if [ "$test_case" = completed ]; then touch "$wav.txt"; fi ;;
        -g:directory)
            mv "$scratch_dir" "$scratch_dir.saved"
            mkdir -m 700 "$scratch_dir"
            mv "$scratch_dir.saved/${refusal##*/}" "$refusal" ;;
    esac
}
pgrep() { echo 42; }
kill() { if [ "$1" = -0 ]; then [ "$alive" = yes ]; else alive=no; fi; }
sleep() {
    [ -n "$pid" ] || return 0
    [ "$test_case" = pending ] || exit 9
    touch "$wav.txt"
}
sysctl() { echo '{ 0 0 0 }'; }
"""
    for test_case in ("pending", "refused", "missing", "replaced", "directory", "linked", "completed"):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            (root / "Evals").symlink_to(ROOT / "Evals", target_is_directory=True)
            (root / "build/bench/latency").mkdir(parents=True)
            summary = root / "build/bench/latency.json"
            summary.write_text("prior summary")
            layout = subprocess.run(
                ["/usr/bin/make", "-n", "--no-print-directory", "bench-latency", f"CURDIR={root}", "LATENCY_INSERT=YES"],
                cwd=ROOT, env=dict(os.environ, MAKEFLAGS=""), check=True, capture_output=True, text=True,
            ).stdout
            wait = layout[layout.index("set -o pipefail; staged="):layout.index("/usr/bin/log show")]
            result = subprocess.run(
                ["/bin/bash", "-s"], cwd=root, env=dict(os.environ, test_case=test_case),
                input=stubs + wait + "break; done\n", capture_output=True, text=True, timeout=5,
            )
            if test_case == "pending":
                ok = result.returncode == 0 and (root / "build/bench/latency/latency-3s.wav.txt").exists()
            else:
                diagnostic = "Halo refused" if test_case == "refused" else "refusal marker unavailable"
                ok = result.returncode == 1 and diagnostic in result.stderr
            if test_case == "linked":
                ok = ok and (root / "marker-link").exists()
            if test_case in ("replaced", "completed"):
                markers = list(root.glob("build/bench/latency/scratch.*/refusal.*"))
                ok = ok and len(markers) == 1 and markers[0].read_text() == "foreign value"
            check(f"latency wait {test_case}", ok and summary.read_text() == "prior summary", result.stderr)


def selftest() -> int:
    failures: List[str] = []

    def check(name: str, ok: bool, detail: str = "") -> None:
        if not ok:
            failures.append(f"{name}{': ' + detail if detail else ''}")

    selftest_checks(check)
    for failure in failures:
        print(f"FAIL {failure}")
    if failures:
        return 1
    print("ok latency selftest")
    return 0


def main(argv: List[str]) -> int:
    parser = argparse.ArgumentParser(prog="latency.py", description=__doc__.splitlines()[0])
    sub = parser.add_subparsers(dest="command", required=True)
    summary = sub.add_parser("summarize")
    summary.add_argument("--fixture", required=True)
    summary.add_argument("--load-start")
    summary.add_argument("--out", default=str(OUT))
    summary.add_argument("--expect-trials", type=int)
    summary.add_argument("--target", default=TARGET)
    cleanup = sub.add_parser("clean-scratch")
    cleanup.add_argument("directory", type=Path)
    cleanup.add_argument("directory_id")
    cleanup.add_argument("file_id")
    cleanup.add_argument("refusal")
    cleanup.add_argument("refusal_id")
    sub.add_parser("selftest")
    args = parser.parse_args(argv)
    try:
        if args.command == "clean-scratch":
            clean_scratch(args.directory, args.directory_id, args.file_id, args.refusal, args.refusal_id)
            return 0
        return cmd_summarize(args) if args.command == "summarize" else selftest()
    except (OSError, KeyError, ValueError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
