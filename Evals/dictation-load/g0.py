"""The dictation non-interference gate (add-dictation-cleanup design.md D13, synthesis D21).

usage: /usr/bin/python3 -I Evals/dictation-load/g0.py report <g0.jsonl>
       /usr/bin/python3 -I Evals/dictation-load/g0.py selftest

`report` reads the JSON lines that `make g0` writes (one per trial: `pair`, `condition`, `fixture`,
`endToInsertMs`, `outcome`, `cleanup`; one per background load step: `condition`, `stepMs`) and
prints per-condition n, p50, p95 and p99 of `endToInsertMs` (nearest-rank), the load p50 divided
by the idle p50, the p99 background step and the gate verdict. It exits 1 on a failed gate.

The gate: at least 200 measured trials (pairs) in every condition, every load p50 at most 1.05
times the idle p50, every condition's p95 at most 500 ms, and the p99 background step at most
150 ms when steps exist.

`selftest` checks the percentile and each gate clause on in-memory cases, then the committed
samples in testdata/. Standard library only, Python 3.9 or later.
"""
from __future__ import annotations

import json
import sys
from pathlib import Path
from typing import Dict, List, Tuple

IDLE = "idle"
MIN_PAIRS = 200
# The p50 ratio limit 105 / 100, compared by cross-multiplying so that exactly 1.05 passes.
RATIO_NUMERATOR = 105
RATIO_DENOMINATOR = 100
P95_LIMIT_MS = 500.0
STEP_P99_LIMIT_MS = 150.0

HERE = Path(__file__).resolve().parent
TESTDATA = HERE / "testdata"


def percentile(values: List[float], p: int) -> float:
    """Nearest-rank percentile: the value at rank ceil(p * n / 100) of the sorted list."""
    if not values:
        raise ValueError("percentile of an empty list")
    ordered = sorted(values)
    rank = max(1, (p * len(ordered) + 99) // 100)
    return ordered[rank - 1]


def load_lines(path: Path) -> Tuple[Dict[str, List[float]], Dict[str, List[float]], int]:
    """Trials per condition, steps per condition, and the count of trials without a measurement."""
    trials: Dict[str, List[float]] = {}
    steps: Dict[str, List[float]] = {}
    unmeasured = 0
    for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), start=1):
        if not line.strip():
            continue
        try:
            row = json.loads(line)
        except json.JSONDecodeError as error:
            raise SystemExit(f"error: {path}:{number}: not JSON ({error.msg})")
        condition = row.get("condition")
        if not isinstance(condition, str):
            raise SystemExit(f"error: {path}:{number}: no condition")
        if "stepMs" in row:
            steps.setdefault(condition, []).append(float(row["stepMs"]))
            continue
        trials.setdefault(condition, [])
        value = row.get("endToInsertMs")
        if isinstance(value, (int, float)) and not isinstance(value, bool):
            trials[condition].append(float(value))
        else:
            unmeasured += 1
    return trials, steps, unmeasured


def gate(trials: Dict[str, List[float]], steps: Dict[str, List[float]]) -> List[Tuple[str, bool, str]]:
    """One (clause, passed, detail) per gate clause; the gate passes when every clause does."""
    results: List[Tuple[str, bool, str]] = []
    loads = sorted(name for name in trials if name != IDLE)
    if IDLE not in trials or not loads:
        return [("conditions", False, f"need {IDLE} and at least one load, found {sorted(trials)}")]

    counts = {name: len(values) for name, values in trials.items()}
    short = [f"{name} {count}" for name, count in sorted(counts.items()) if count < MIN_PAIRS]
    results.append(("pairs", not short, ", ".join(short) or f"every condition has at least {MIN_PAIRS}"))

    measured = {name: values for name, values in trials.items() if values}
    if len(measured) != len(trials):
        return results + [("measured", False, "a condition has no measured trial")]

    idle_p50 = percentile(measured[IDLE], 50)
    ratio_fail = []
    ratio_text = []
    for name in loads:
        load_p50 = percentile(measured[name], 50)
        ratio_text.append(f"{name} {load_p50 / idle_p50:.3f}")
        if load_p50 * RATIO_DENOMINATOR > idle_p50 * RATIO_NUMERATOR:
            ratio_fail.append(name)
    limit = RATIO_NUMERATOR / RATIO_DENOMINATOR
    results.append(("ratio", not ratio_fail, f"p50 / idle p50: {', '.join(ratio_text)} (limit {limit:.2f})"))

    slow = [f"{name} {percentile(values, 95):.1f}" for name, values in sorted(measured.items())
            if percentile(values, 95) > P95_LIMIT_MS]
    results.append(("p95", not slow, ", ".join(slow) or f"every condition at most {P95_LIMIT_MS:.0f} ms"))

    every_step = [value for values in steps.values() for value in values]
    if every_step:
        step_p99 = percentile(every_step, 99)
        results.append(("steps", step_p99 <= STEP_P99_LIMIT_MS,
                        f"p99 background step {step_p99:.1f} ms (limit {STEP_P99_LIMIT_MS:.0f})"))
    return results


def report(path: Path) -> int:
    trials, steps, unmeasured = load_lines(path)
    print(f"{'condition':<12}{'n':>6}{'p50':>10}{'p95':>10}{'p99':>10}")
    for name in sorted(trials, key=lambda value: (value != IDLE, value)):
        values = trials[name]
        if values:
            print(f"{name:<12}{len(values):>6}{percentile(values, 50):>10.1f}"
                  f"{percentile(values, 95):>10.1f}{percentile(values, 99):>10.1f}")
        else:
            print(f"{name:<12}{0:>6}")
    for name, values in sorted(steps.items()):
        print(f"steps {name}: n {len(values)}, p99 {percentile(values, 99):.1f} ms")
    if unmeasured:
        print(f"unmeasured trials (no endToInsertMs): {unmeasured}")
    results = gate(trials, steps)
    for clause, passed, detail in results:
        print(f"{'ok' if passed else 'FAIL'} g0 {clause}: {detail}")
    failed = [clause for clause, passed, _ in results if not passed]
    if failed:
        print(f"g0 gate failed: {', '.join(failed)}")
        return 1
    print("g0 gate passed")
    return 0


def _failing(trials: Dict[str, List[float]], steps: Dict[str, List[float]]) -> List[str]:
    return [clause for clause, passed, _ in gate(trials, steps) if not passed]


def selftest() -> int:
    problems: List[str] = []

    def expect(name: str, actual: object, wanted: object) -> None:
        if actual != wanted:
            problems.append(f"{name}: expected {wanted!r}, got {actual!r}")

    known = [15.0, 20.0, 35.0, 40.0, 50.0]
    expect("p5 of the known list", percentile(known, 5), 15.0)
    expect("p30 of the known list", percentile(known, 30), 20.0)
    expect("p40 of the known list", percentile(known, 40), 20.0)
    expect("p50 of the known list", percentile(known, 50), 35.0)
    expect("p100 of the known list", percentile(known, 100), 50.0)
    expect("p95 of 1 to 200", percentile([float(value) for value in range(1, 201)], 95), 190.0)

    def base() -> Tuple[Dict[str, List[float]], Dict[str, List[float]]]:
        return {IDLE: [200.0] * MIN_PAIRS, "spin": [200.0] * MIN_PAIRS}, {"spin": [20.0] * 100}

    trials, steps = base()
    expect("the passing base", _failing(trials, steps), [])

    trials, steps = base()
    trials["spin"] = trials["spin"][:-1]
    expect("199 pairs", _failing(trials, steps), ["pairs"])

    trials, steps = base()
    trials["spin"] = [200.0] * 180 + [501.0] * 20
    expect("a p95 of 501 ms", _failing(trials, steps), ["p95"])
    expect("that p95", percentile(trials["spin"], 95), 501.0)

    trials, steps = base()
    steps["spin"] = [151.0] * 100
    expect("a background step p99 of 151 ms", _failing(trials, steps), ["steps"])

    trials, steps = base()
    trials["spin"] = [210.0] * MIN_PAIRS
    expect("a p50 ratio of exactly 1.05", _failing(trials, steps), [])

    trials, steps = base()
    trials["spin"] = [212.0] * MIN_PAIRS
    expect("a p50 ratio of 1.06", _failing(trials, steps), ["ratio"])

    trials, steps = base()
    expect("no steps", _failing(trials, {}), [])
    expect("no load condition", _failing({IDLE: trials[IDLE]}, steps), ["conditions"])

    trials, steps, unmeasured = load_lines(TESTDATA / "pass.jsonl")
    expect("pass.jsonl", _failing(trials, steps), [])
    expect("pass.jsonl unmeasured", unmeasured, 0)
    trials, steps, unmeasured = load_lines(TESTDATA / "fail.jsonl")
    expect("fail.jsonl", _failing(trials, steps), ["ratio"])

    for problem in problems:
        print(f"FAIL g0-check: {problem}")
    if problems:
        return 1
    print("ok g0-check")
    return 0


def main(arguments: List[str]) -> int:
    if len(arguments) == 2 and arguments[0] == "report":
        return report(Path(arguments[1]))
    if arguments == ["selftest"]:
        return selftest()
    print(__doc__.split("\n\n")[1], file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
