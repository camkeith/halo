"""The dictation non-interference gate (add-dictation-cleanup design.md D13, synthesis D21).

usage: /usr/bin/python3 -I Evals/dictation-load/g0.py report <g0.jsonl>
       /usr/bin/python3 -I Evals/dictation-load/g0.py selftest
       /usr/bin/python3 -I Evals/dictation-load/g0.py vault-plan MANIFEST LOAD MODE PAIRS OUTPUT
       /usr/bin/python3 -I Evals/dictation-load/g0.py vault-report PLAN

Vault v1 requires one independent run per mode. The plan pins the ordered fixture IDs,
WAV files and manifest bytes. Each JSON line describes one leg, including all its
background steps, completed pre-key work counters and exchange times. All timestamps
are monotonic milliseconds from the same run origin. The paired bootstrap resamples
whole pairs with replacement and takes the nearest-rank 95th percentile of the
10,000 ratios of medians (fixed seed). vault-report emits a JSON verdict even on failure.

`report` reads the JSON lines that `make g0` writes (one per trial: `pair`, `condition`, `fixture`,
`endToInsertMs`, `outcome`, `cleanup`; one per background load step: `condition`, `stepMs`) and
prints per-condition n, p50, p95 and p99 of `endToInsertMs` (nearest-rank), the load p50 divided
by the idle p50, the p99 background step and the gate verdict. It exits 1 on a failed gate.

The gate: at least 200 measured trials (pairs) in every condition, every load p50 at most 1.05
times the idle p50, every condition's p95 at most 500 ms, and the p99 background step at most
150 ms when steps exist.

`brain-saturated` (add-knowledge-graph 5.4) adds one line per loaded trial with how far the graph's and
the retrieval index's work came before the key, while the gate was held and after it opened, and more
clauses: complete ABBA pairs over the same audio, every trial inserted, both producers at work around
every dictation, a paired bootstrap bound of the p50 ratio, and the bars of the Mac's own tier. A Mac
without a bar is pending, never a pass.

`selftest` checks the percentile and each gate clause on in-memory cases, then the committed
samples in testdata/. Standard library only, Python 3.9 or later.
"""
from __future__ import annotations

import hashlib
import json
import math
import random
import runpy
import sys
import uuid
import wave
from pathlib import Path
from typing import Dict, List, Tuple

IDLE = "idle"
BRAIN = "brain-saturated"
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
        if condition.startswith("vault-") or "runID" in row:
            raise SystemExit("error: Vault observations require vault-report with their original plan")
        if condition == BRAIN and "graph" in row:
            continue  # a progress line, which only the brain clauses read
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


def brain_bars(chip: str, memory_bytes: int):
    """Loaded p50 and p95 limits in ms for this Mac, or None when the project has no bar for it (O4c)."""
    gib = round(memory_bytes / 2**30)
    name = chip.split()
    if len(name) == 3 and name[0] == "Apple" and name[2] in ("Pro", "Max") and gib >= 16:
        return 300.0, 500.0
    if name == ["Apple", "M1"] and gib == 8:
        return 700.0, None
    if len(name) == 2 and name[0] == "Apple" and name[1].startswith("M") and gib == 16:
        return None, 500.0
    return None


def brain_gate(path: Path) -> List[Tuple[str, bool, str]]:
    """The clauses that only `brain-saturated` has. Rows are read in file order: the order is part of the evidence."""
    legs, markers = [], []
    for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), start=1):
        if not line.strip():
            continue
        row = json.loads(line, object_pairs_hook=unique_object)
        if "graph" in row:
            markers.append((number, len(legs), row))
        elif "stepMs" not in row:
            legs.append(row)
    results: List[Tuple[str, bool, str]] = []

    def clause(name, check):
        try:
            detail = check()
        except (KeyError, TypeError, ValueError) as error:
            results.append((name, False, str(error) or type(error).__name__))
        else:
            results.append((name, True, detail))

    def order():
        require(legs and len(legs) % 2 == 0, "incomplete pairs")
        audio = {}
        for index, row in enumerate(legs):
            pair, leg = divmod(index, 2)
            wanted = BRAIN if leg != pair % 2 else IDLE
            require(count(row["pair"]) == pair and row["condition"] == wanted, f"leg {index} is not the ABBA leg")
            require(count(row["samples"]) > 0, "a trial without its sample count")
            require(audio.setdefault(row["fixture"], row["samples"]) == row["samples"], "a fixture changed length")
            if leg:
                require(row["fixture"] == legs[index - 1]["fixture"], f"pair {pair} played two fixtures")
        require(len(set(audio.values())) >= 2, "one fixture length does not show a short and a long hold")
        return f"{len(legs) // 2} ABBA pairs over {len(audio)} fixtures"

    def measured():
        for index, row in enumerate(legs):
            require(row["outcome"] == "inserted" and count(row["endToInsertMs"]) > 0, f"leg {index} was not inserted")
        return "every trial inserted its words"

    def overlap():
        loaded = [index for index, row in enumerate(legs) if row["condition"] == BRAIN]
        # A marker follows its own trial, so one that stands elsewhere is not evidence for it.
        require([position - 1 for _, position, _ in markers] == loaded, "a loaded trial without its own progress line")
        for _, position, row in markers:
            fields(row, ("condition", "pair", "graph", "retrieval", "chip", "memoryBytes"))
            require(row["condition"] == BRAIN and row["pair"] == legs[position - 1]["pair"], "progress of another trial")
            for producer in ("graph", "retrieval"):
                marker = row[producer]
                fields(marker, ("before", "held", "after"))
                require(count(marker["before"]) > 0, f"pair {row['pair']}: {producer} did nothing before the key")
                require(count(marker["held"]) <= 1, f"pair {row['pair']}: {producer} went on while the gate was held")
                require(count(marker["after"]) > 0, f"pair {row['pair']}: {producer} did not go on afterwards")
        return "graph and retrieval both worked around every dictation"

    def paired():
        idle = [ms(row["endToInsertMs"]) for row in legs if row["condition"] == IDLE]
        loaded = [ms(row["endToInsertMs"]) for row in legs if row["condition"] == BRAIN]
        require(idle and len(idle) == len(loaded), "incomplete pairs")
        # Both lists are in pair order, which the order clause checks.
        upper = bootstrap_upper(idle, loaded)
        require(upper <= RATIO_NUMERATOR / RATIO_DENOMINATOR, f"95% upper bound {upper:.3f} (limit 1.05)")
        return f"95% upper bound {upper:.3f} (limit 1.05)"

    def hardware():
        macs = {(row["chip"], count(row["memoryBytes"])) for _, _, row in markers}
        require(len(macs) == 1, "one run is one Mac")
        chip, memory = macs.pop()
        bars = brain_bars(chip, memory)
        require(bars is not None, f"pending: no bar for {chip} with {round(memory / 2**30)} GB")
        loaded = [ms(row["endToInsertMs"]) for row in legs if row["condition"] == BRAIN]
        require(loaded, "no loaded trial")
        texts = []
        for p, limit in zip((50, 95), bars):
            value = percentile(loaded, p)
            if limit is not None:
                require(value <= limit, f"{chip}: loaded p{p} {value:.0f} ms (limit {limit:.0f})")
                texts.append(f"p{p} {value:.0f} of {limit:.0f} ms")
        return f"{chip}: loaded {', '.join(texts)}"

    for name, check in (("order", order), ("measured", measured), ("overlap", overlap), ("bootstrap", paired),
                        ("tier", hardware)):
        clause(name, check)
    return results


def gate_with_brain(path: Path, trials, steps) -> List[Tuple[str, bool, str]]:
    results = gate(trials, steps)
    if BRAIN not in trials:
        return results
    brain = brain_gate(path)
    # The M1 8 GB tier has its own p50 bar and none for the p95, so the shared 500 ms does not decide it.
    chips = [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if '"graph"' in line]
    if chips and brain_bars(str(chips[0].get("chip")), int(chips[0].get("memoryBytes", 0))) == (700.0, None):
        results = [result for result in results if result[0] != "p95"]
    return results + brain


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
    results = gate_with_brain(path, trials, steps)
    for clause, passed, detail in results:
        print(f"{'ok' if passed else 'FAIL'} g0 {clause}: {detail}")
    failed = [clause for clause, passed, _ in results if not passed]
    if failed:
        print(f"g0 gate failed: {', '.join(failed)}")
        return 1
    print("g0 gate passed")
    return 0


# The first counter measures useful progress for each leg. Every counter must
# advance across the run. Each mode is gated separately, even under vault-pack.
VAULT_MODES = {
    ("vault-import", "import"): ("committed", "scanned", "parsed", "indexed", "maxSizeAssets"),
    ("vault-pack", "fresh"): ("markdownBytes", "published", "verified"),
    ("vault-pack", "managed"): ("markdownBytes", "published", "verified", "retired"),
    ("vault-pack", "history"): ("packBytes", "markdownBytes", "published", "verified", "acIdleChecks"),
    ("vault-jsonl", "jsonl"): ("jsonlBytes", "records", "published", "verified", "maxSizeAssets"),
}
FIXTURES = (("3s", 48000), ("6.5s", 104000))
BOOTSTRAP_DRAWS = 10000
TRIAL_FIELDS = {
    "version",
    "runID",
    "pair",
    "condition",
    "mode",
    "fixture",
    "fixtureSHA256",
    "outcome",
    "endToInsertMs",
    "cleanupMs",
    "writerChecks",
    "writerWaits",
    "keyDownMs",
    "settledMs",
    "steps",
    "work",
    "exchangeMs",
}


def require(ok, message):
    if not ok:
        raise ValueError(message)


def unique_object(items):
    result = dict(items)
    require(len(items) == len(result), "duplicate JSON field")
    return result


def fields(value, keys):
    require(isinstance(value, dict) and set(value) == set(keys), "missing or unexpected fields")


def count(value):
    require(type(value) is int and value >= 0, "invalid counter")
    return value


def ms(value):
    require(type(value) in (int, float) and math.isfinite(value) and value >= 0, "invalid timing")
    return value


def digest(data):
    return hashlib.sha256(data).hexdigest()


def vault_plan(manifest, load, mode, pairs, output, run_id):
    require((load, mode) in VAULT_MODES, "unknown Vault condition")
    require(count(pairs) >= MIN_PAIRS, "at least 200 pairs required")
    require(str(uuid.UUID(run_id)) == run_id, "invalid run ID")
    require(Path(output).is_absolute(), "output must be absolute")
    raw = manifest.read_bytes()
    spec = json.loads(raw, object_pairs_hook=unique_object)
    fields(spec, ("version", "fixtures"))
    require(
        count(spec["version"]) == 1
        and isinstance(spec["fixtures"], list)
        and len(spec["fixtures"]) == len(FIXTURES),
        "expected two v1 fixtures",
    )
    paths, hashes = [], []
    for entry, (name, frames) in zip(spec["fixtures"], FIXTURES):
        fields(entry, ("id", "path", "sha256"))
        path = Path(entry["path"])
        require(
            entry["id"] == name and not path.is_absolute() and ".." not in path.parts,
            "invalid fixture order or relative path",
        )
        path = manifest.parent / path
        require(digest(path.read_bytes()) == entry["sha256"], "fixture hash mismatch")
        with wave.open(str(path), "rb") as audio:
            require(
                audio.getparams()[:4] == (1, 2, 16000, frames)
                and audio.getcomptype() == "NONE"
                and len(audio.readframes(frames)) == 2 * frames,
                "expected complete PCM16 mono 16k fixture",
            )
        paths.append(str(path))
        hashes.append(entry["sha256"])
    return {
        "version": 1,
        "runID": run_id,
        "load": load,
        "mode": mode,
        "pairs": pairs,
        "gapMilliseconds": 1500,
        "output": output,
        "manifest": str(manifest),
        "manifestSHA256": digest(raw),
        "fixtures": paths,
        "fixtureIDs": [name for name, _ in FIXTURES],
        "fixtureSHA256": hashes,
    }


def bootstrap_upper(idle, loaded):
    rng = random.Random(0)
    ratios = []
    for _ in range(BOOTSTRAP_DRAWS):
        sample = rng.choices(range(len(idle)), k=len(idle))
        ratios.append(percentile([loaded[i] for i in sample], 50) / percentile([idle[i] for i in sample], 50))
    return percentile(ratios, 95)


def vault_measurements(plan, rows):
    load, mode = plan["load"], plan["mode"]
    counters = VAULT_MODES[load, mode]
    totals = dict.fromkeys(counters, 0)
    idle, loaded, idle_cleanup, cleanup, steps = [], [], [], [], []
    drain = cpu = last_settled = 0
    checks = 0
    require(len(rows) == 2 * plan["pairs"], "incomplete or extra trials")
    for index, row in enumerate(rows):
        pair, leg = divmod(index, 2)
        under_load = leg != pair % 2
        fixture = pair % 2
        fields(row, TRIAL_FIELDS)
        require(
            count(row["version"]) == 1
            and row["runID"] == plan["runID"]
            and count(row["pair"]) == pair
            and row["mode"] == mode
            and row["condition"] == (load if under_load else IDLE)
            and row["fixture"] == plan["fixtureIDs"][fixture]
            and row["fixtureSHA256"] == plan["fixtureSHA256"][fixture],
            "unmatched ABBA leg",
        )
        require(row["outcome"] == "inserted", "unsuccessful insertion")
        key, settled = ms(row["keyDownMs"]), ms(row["settledMs"])
        latency = count(row["endToInsertMs"])
        require(last_settled < key < settled and 0 < latency <= settled - key, "invalid trial timeline")
        require(settled - key >= FIXTURES[fixture][1] / 16, "trial shorter than fixture")
        require(count(row["writerChecks"]) > 0 and count(row["writerWaits"]) == 0, "unmeasured or blocked writer")
        checks += row["writerChecks"]
        (loaded if under_load else idle).append(latency)
        (cleanup if under_load else idle_cleanup).append(ms(row["cleanupMs"]))
        work = row["work"]
        fields(work, counters if under_load else ())
        require(isinstance(row["steps"], list) and isinstance(row["exchangeMs"], list), "invalid step evidence")
        if under_load:
            for name in counters:
                totals[name] += count(work[name])
            require(
                work[counters[0]] > 0 and work.get("acIdleChecks", 1) > 0 and work.get("maxSizeAssets", 1) > 0,
                "no eligible pre-key work",
            )
            # One synchronous exchange can have finished with its verification still in flight at key-down.
            published = work.get("published", 0)
            require(0 <= published - work.get("verified", 0) <= 1, "unmatched verification count")
            require(len(row["exchangeMs"]) == published, "unmatched exchange count")
            # NotesWorkGate holds the guard through one second after settlement.
            available = last_settled + 1000
            previous = available
            for stamp in row["exchangeMs"]:
                require(previous < ms(stamp) < key, "exchange during guard or outside trial")
                previous = stamp
            completed = False
            for step in row["steps"]:
                fields(step, ("startMs", "endMs", "cpuMs"))
                start, end, unit = ms(step["startMs"]), ms(step["endMs"]), ms(step["cpuMs"])
                require(
                    available <= start < key and start < end <= settled and unit > 0, "invalid or guarded step"
                )
                steps.append(end - start)
                cpu = max(cpu, unit)
                drain = max(drain, end - key)
                completed |= end <= key
            require(completed, "no completed pre-key step")
        else:
            require(not row["steps"] and not row["exchangeMs"], "idle leg contains load")
        last_settled = settled

    require(all(totals.values()), "missing required mode progress")
    metrics = {
        "idleP50Ms": percentile(idle, 50),
        "loadedP50Ms": percentile(loaded, 50),
        "loadedP95Ms": percentile(loaded, 95),
        "idleCleanupP95Ms": percentile(idle_cleanup, 95),
        "cleanupP95Ms": percentile(cleanup, 95),
        "stepP99Ms": percentile(steps, 99),
        "maxDrainMs": drain,
        "maxCpuMs": cpu,
        "upper95Ratio": bootstrap_upper(idle, loaded),
    }
    limits = {
        "loadedP50Ms": 300,
        "loadedP95Ms": 500,
        "idleCleanupP95Ms": 250,
        "cleanupP95Ms": 250,
        "stepP99Ms": 150,
        "maxDrainMs": 300,
        "maxCpuMs": 10,
        "upper95Ratio": 1.05,
    }
    return {
        "metrics": metrics,
        "limits": limits,
        "writerChecks": checks,
        "writerWaits": 0,
        "work": totals,
        "pairs": len(loaded),
        "steps": len(steps),
        "bootstrapDraws": BOOTSTRAP_DRAWS,
        "failed": [name for name, limit in limits.items() if metrics[name] > limit],
    }


def vault_command(args):
    receipt = {"version": 1, "passed": False, "stage": "plan"}
    try:
        if args[0] == "vault-plan":
            require(len(args) == 6, "expected MANIFEST LOAD MODE PAIRS OUTPUT")
            plan = vault_plan(
                Path(args[1]).absolute(), args[2], args[3], int(args[4]), args[5], str(uuid.uuid4())
            )
            print(json.dumps(plan, sort_keys=True))
            return 0
        require(len(args) == 2, "expected PLAN")
        receipt["stage"] = "plan"
        raw = Path(args[1]).read_bytes()
        receipt["planSHA256"] = digest(raw)
        plan = json.loads(raw, object_pairs_hook=unique_object)
        receipt["stage"] = "fixtures"
        require(
            count(plan["version"]) == 1 and Path(plan["manifest"]).is_absolute(), "invalid plan version or path"
        )
        expected = vault_plan(
            Path(plan["manifest"]), plan["load"], plan["mode"], plan["pairs"], plan["output"], plan["runID"]
        )
        require(count(plan["gapMilliseconds"]) == 1500 and plan == expected, "plan or pinned fixture mismatch")
        receipt.update(
            runID=plan["runID"],
            load=plan["load"],
            mode=plan["mode"],
            manifestSHA256=plan["manifestSHA256"],
            stage="observations",
        )
        raw = Path(plan["output"]).read_bytes()
        receipt["observationsSHA256"] = digest(raw)
        receipt["lines"] = len(raw.splitlines())
        rows = [json.loads(line, object_pairs_hook=unique_object) for line in raw.splitlines()]
        receipt["stage"] = "measurements"
        receipt.update(vault_measurements(plan, rows))
        receipt.update(stage="complete", passed=not receipt["failed"])
    except FileNotFoundError:
        receipt["error"] = "missing input"
    except (
        OSError,
        EOFError,
        wave.Error,
        TypeError,
        KeyError,
        AttributeError,
        OverflowError,
        UnicodeError,
        RecursionError,
        json.JSONDecodeError,
    ) as error:
        receipt["error"] = type(error).__name__
    except ValueError as error:
        receipt["error"] = str(error)
    print(json.dumps(receipt, sort_keys=True, allow_nan=False))
    return 0 if receipt["passed"] else 1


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
    runpy.run_path(str(HERE / "vault_checker_tests.py"))["check"](sys.modules[__name__])
    runpy.run_path(str(HERE / "brain_checker_tests.py"))["check"](sys.modules[__name__])
    print("ok g0-check")
    return 0


def main(arguments: List[str]) -> int:
    if len(arguments) == 2 and arguments[0] == "report":
        return report(Path(arguments[1]))
    if arguments and arguments[0] in ("vault-plan", "vault-report"):
        return vault_command(arguments)
    if arguments == ["selftest"]:
        return selftest()
    print(__doc__.split("\n\n")[1], file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
