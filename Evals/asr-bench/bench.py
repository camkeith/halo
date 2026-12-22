"""Score, compare and publish Halo's ASR benchmark runs (add-asr-benchmarks design.md D6 to D8).

usage:
  bench.py score <run-dir> [--data DIR] [--leaderboard FILE]
  bench.py compare <run-a> <run-b> [--sets ID ...] [--data DIR]
  bench.py publish <run-dir> [--latency FILE] [--terms FILE] [--wer-only] [--out FILE] [--data DIR] [--pins FILE]
                             [--leaderboard FILE]
  bench.py golden      (make bench-golden: the real regex and kaldialign packages, through uv)
  bench.py selftest    (make bench-check: standard library only, no network, models or datasets)

Everything except `golden` runs on the system Python 3.9 with the standard library alone. The
Open ASR Leaderboard's English normalizer is vendored unmodified in vendor/open_asr_leaderboard;
shim/regex.py stands in for the `regex` package it imports but never calls on the English path.

A run directory is written by AsrBenchTests (`make bench`), one set per call:
  <set>.jsonl   one line per clip: id, raw, cleaned, route, reason, trip, cleanupMs, seconds,
                modelAttempted (initial route was model, before fallback), asrMs, finalMs,
                mode ("batch", "slidingWindow" or "split2")
  meta.json     {"chip", "model", "memoryBytes", "macOS", "macOSBuild",
                 "sets": {<set>: {"limit", "engine", "engineId", "model": {"repo", "revision"},
                                  "fluidAudio", "cleanupModel": {"repo", "revision"}, "variant", "cleanup",
                                  "commit", "start", "end", "loadStart": [1, 5, 15 min],
                                  "loadEnd": [...], "power"}}}
The prepared data (`make bench-data`) is build/bench/data/<set>/cases.jsonl (id, audio, text,
seconds; call and chunk for Earnings-22) and earnings22-chunked/references.jsonl (call, text).

`publish --latency FILE` reads the latency summary of `make bench-latency` (task 6.1):
  {"fixtures": [{"fixture", "count", "inserted", "p50", "p95", "max", "outcomes", "routes",
                 "target", "loadAverage", "power", "note"}]}

`publish --terms FILE` reads the dictionary-recall report (add-dictionary-recall-bench), which the term-recall
harness's stage 2 writes to build/eval/personalization-report.json:
  {"terms": {"protocol", "run": {"split", "clips", "measured", "mac", "power", "loadStart", "loadEnd",
                                "models": {"speech", "boost"}, "dictionary": {...}},
             "spokenNames", "hardTerms", "easyTerms", "distractorNames", "drawnTerms", "referenceWords",
             "rows": [{"row", "boostedTerms", "hardFound", "hardRecall", "easyKept", "easyRetention",
                       "falseAlarms", "falseAlarmsPerThousandWords", "drawnFalseAlarms",
                       "snapP50Milliseconds"}]}}
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import random
import re
import shutil
import sys
import tempfile
import unicodedata
import uuid
from array import array
from collections import Counter
from pathlib import Path
from typing import Callable, Dict, Iterable, List, Optional, Tuple

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
SHIM = HERE / "shim"
VENDOR = HERE / "vendor"
TESTDATA = HERE / "testdata"
DATA = ROOT / "build" / "bench" / "data"
PINS = HERE / "pins.json"
LEADERBOARD = HERE / "leaderboard.json"
RESULTS = ROOT / "docs" / "benchmarks" / "results.json"

DEFAULT_SETS = ["ami-cleaned", "earnings22-chunked", "monsoon-en-in", "voxpopuli-cleaned"]
E22 = "earnings22-chunked"
SHORT_SETS = ["ami-cleaned", "monsoon-en-in", "voxpopuli-cleaned"]
SHORT_MAX_SECONDS = 15.0
BUCKETS = [("up to 3 s", 0.0, 3.0), ("3 to 6.5 s", 3.0, 6.5), ("6.5 to 15 s", 6.5, 15.0)]
ROUTES = ["model", "rules", "none"]
PRODUCT_DEADLINE_MS = 250
BENCH_DEADLINE_MS = 10_000
MAX_TIMING_LOAD = 50
WORSE_POINTS = 20.0
BOOTSTRAP_RESAMPLES = 1000
MEAN_LABEL = "mean of four public sets"
NOT_SCORED_REFERENCE = "ignore time segment in scoring"
ENGINE_MODELS = {"ultra": "moondream/parakeet-ultra", "parakeetV2": "nvidia/parakeet-tdt-0.6b-v2"}
ENGINE_NAMES = {"ultra": "Parakeet Ultra", "parakeetV2": "Parakeet TDT 0.6B v2"}
PLAIN = {
    "ami-cleaned": ("Meetings (AMI)", "far-field meeting microphones"),
    "earnings22-chunked": ("Earnings calls (Earnings-22)", "phone-quality company earnings calls"),
    "monsoon-en-in": ("Indian English (Voice Arena Monsoon)", "Indian-English conversation"),
    "voxpopuli-cleaned": ("European Parliament (VoxPopuli)", "parliament speeches"),
}
NORMALIZER = {"source": "huggingface/open_asr_leaderboard normalizer/", "commit": "4ac5ee1cc95ebfd61a942596578dab3b3b7e0a4f"}
VENDORED_SHA256 = {
    "normalizer.py": "49110dd122205f5205cf286dde5ee1a27d55da1633c3034329c3f9bc806ca303",
    "english_abbreviations.py": "52997cc963e0bd6568d15554ad8d5fb0759f20f361483632a22f90d2d0e07db1",
    "LICENSE": "5ee13882fce0975f0ad3c3d5c2042af4896c2a669be2d6df5b3d256811267c85",
}
MAC_FIELDS = ["chip", "model", "memoryBytes", "macOS", "macOSBuild"]
LATENCY_FIXTURES = ("latency-3s", "latency-6s", "latency-10s")
LATENCY_MIN_TRIALS = 30
LATENCY_P50_MAX_MS = 300
LATENCY_P95_MAX_MS = 500
LATENCY_TARGET = "com.apple.TextEdit"
LATENCY_NOTE = ("Audio came from a file through the add-dictation harness, so neither microphone buffering nor the "
                "capture hub is included.")
LATENCY_KEYS = ["fixture", "count", "inserted", "p50", "p95", "max", "outcomes", "routes", "target", "loadAverage",
                "power", "note"]
# The dictionary-recall benchmark (add-dictionary-recall-bench D1 to D5): the published figure is the dev split's
# 100 clips against one dictionary of exactly 1,000 terms, scored for a cold and a warm use history.
TERMS_PROTOCOL = "dictionary-recall-1000"
DRAWING = Path(__file__).resolve().parent.parent / "personalization" / "dictionary-dev.json"
TERMS_SPLIT = "dev"
TERMS_CLIPS = 100
TERMS_SIZE = 1000
TERMS_ROWS = ["cold", "warm"]
TERMS_BOOST_CAP = 50
TERMS_DATASET = "argmaxinc/contextual-earnings22"
TERMS_REVISION = "59d7f94771cc197984d8038e494c83abeff87282"
TERMS_LICENSE = "CC-BY-SA-4.0 (argmaxinc/contextual-earnings22 dataset card); derived from Rev's Earnings-22"
TERMS_ATTRIBUTION = "Earnings-22, Rev.com; contextual keyword lists by Argmax (argmaxinc)"
TERMS_MAC_FIELDS = ["chip", "model", "memoryBytes", "macOS", "macOSBuild"]
TERMS_COUNTS = ["spokenNames", "hardTerms", "easyTerms", "distractorNames", "drawnTerms", "referenceWords"]
TERMS_ROW_COUNTS = ["boostedTerms", "hardFound", "easyKept", "falseAlarms", "drawnFalseAlarms"]


class BenchError(Exception):
    pass


# Normalizer ------------------------------------------------------------------------------------------------------------

_NORMALIZER: Optional[Callable[[str], str]] = None


def normalizer() -> Callable[[str], str]:
    """The leaderboard's EnglishTextNormalizer, with the regex shim first on sys.path."""
    global _NORMALIZER
    if _NORMALIZER is None:
        for path in (str(VENDOR), str(SHIM)):
            if path not in sys.path:
                sys.path.insert(0, path)
        from open_asr_leaderboard.normalizer import EnglishTextNormalizer

        _NORMALIZER = EnglishTextNormalizer()
    return _NORMALIZER


def unassigned(text: str) -> int:
    return sum(1 for c in text if unicodedata.category(c) == "Cn")


# Aligner ---------------------------------------------------------------------------------------------------------------

_INS = 1 << 20  # counts are packed as insertions * _INS + deletions; substitutions = cost - insertions - deletions


def align(ref: List[str], hyp: List[str], merge_compounds: bool = True) -> Dict[str, int]:
    """Word errors between ref and hyp, equal to kaldialign 0.12.0's edit_distance(ref, hyp, merge_compounds=...).

    Port of LevenshteinEditDistanceCompound (merge_compounds=True) and LevenshteinEditDistance in
    extensions/kaldi_align.cpp at tag v0.12.0, commit 06ac40f03c3d368932adf8536965a088d54189b1
    (Apache-2.0): unit costs, the same tie-breaking (substitution only when strictly cheaper than
    both others, then deletion when strictly cheaper than insertion, else insertion), and a
    compound move (k >= 2 adjacent words on one side spelled as one word on the other, at no cost)
    taken only when strictly cheaper, ref-side compounds before hyp-side ones. With unit costs the
    cost equals the error count, so a cell keeps its cost and packed insertion and deletion counts.

    The C++ keeps the whole table because a ref-side compound reads row i-k. k words of at least
    one character each merge into one hyp word only while k <= len(that word), so only the last
    (longest hyp word + 1) rows are kept, as array buffers. Words must be non-empty (str.split()).
    """
    m, n = len(ref), len(hyp)
    ids: Dict[str, int] = {}
    ref_ids = [ids.setdefault(w, len(ids)) for w in ref]
    hyp_ids = [ids.setdefault(w, len(ids)) for w in hyp]
    longest_hyp = max((len(w) for w in hyp), default=0) if merge_compounds else 0
    window = max(longest_hyp, 1) + 1
    costs = [array("i", bytes(4 * (n + 1))) for _ in range(window)]
    counts = [array("q", bytes(8 * (n + 1))) for _ in range(window)]
    for j in range(n + 1):
        costs[0][j] = j
        counts[0][j] = j * _INS
    positions: Dict[str, List[int]] = {}
    hyp_merges: Dict[str, List[Tuple[int, int]]] = {}
    if merge_compounds:
        for j, word in enumerate(hyp, 1):
            positions.setdefault(word, []).append(j)
        longest_ref = max((len(w) for w in ref), default=0)
        for j in range(2, n + 1):
            merged = hyp[j - 1]
            for k in range(2, j + 1):
                merged = hyp[j - k] + merged
                if len(merged) > longest_ref:
                    break
                hyp_merges.setdefault(merged, []).append((j, k))
    flags = bytearray(n + 1)
    for i in range(1, m + 1):
        cost, count = costs[i % window], counts[i % window]
        up_costs, up_counts = costs[(i - 1) % window], counts[(i - 1) % window]
        cost[0], count[0] = i, i
        r = ref_ids[i - 1]
        # Compound sources for this row, per column: (row, column) cells to inherit, ref-side first.
        sources: Dict[int, List[Tuple[int, int]]] = {}
        if merge_compounds:
            merged = ref[i - 1]
            for k in range(2, i + 1):
                merged = ref[i - k] + merged
                if len(merged) > longest_hyp:
                    break
                for j in positions.get(merged, ()):
                    sources.setdefault(j, []).append((i - k, j - 1))
            for j, k in hyp_merges.get(ref[i - 1], ()):
                sources.setdefault(j, []).append((i - 1, j - k))
            for j in sources:
                flags[j] = 1
        left_cost, left_count = i, i
        diag_cost, diag_count = up_costs[0], up_counts[0]
        for j in range(1, n + 1):
            up_cost, up_count = up_costs[j], up_counts[j]
            sub_err = diag_cost if r == hyp_ids[j - 1] else diag_cost + 1
            del_err = up_cost + 1
            ins_err = left_cost + 1
            if sub_err < ins_err and sub_err < del_err:
                c, s = sub_err, diag_count
            elif del_err < ins_err:
                c, s = del_err, up_count + 1
            else:
                c, s = ins_err, left_count + _INS
            if flags[j]:
                for row, col in sources[j]:
                    if costs[row % window][col] < c:
                        c, s = costs[row % window][col], counts[row % window][col]
            cost[j], count[j] = c, s
            diag_cost, diag_count = up_cost, up_count
            left_cost, left_count = c, s
        for j in sources:
            flags[j] = 0
    total, packed = costs[m % window][n], counts[m % window][n]
    insertions, deletions = divmod(packed, _INS)
    return {"ins": insertions, "del": deletions, "sub": total - insertions - deletions, "total": total}


# Run loading -----------------------------------------------------------------------------------------------------------

def read_json(path: Path):
    with open(path) as handle:
        return json.load(handle)


def read_jsonl(path: Path) -> List[dict]:
    with open(path) as handle:
        return [json.loads(line) for line in handle if line.strip()]


def merge_chunks(items: Iterable[Tuple[str, int, str]]) -> Dict[str, str]:
    """Joins (call, chunk, text) hypotheses per call in chunk order with single spaces, skipping empty chunks,
    as the leaderboard's eval_utils.merge_chunked_manifest does."""
    calls: Dict[str, List[Tuple[int, str]]] = {}
    for call, chunk, text in items:
        calls.setdefault(call, []).append((chunk, text))
    return {call: " ".join(t for t in ((text or "").strip() for _, text in sorted(chunks)) if t)
            for call, chunks in calls.items()}


def percentile(values: List[float], p: float) -> Optional[float]:
    """Nearest-rank percentile."""
    if not values:
        return None
    ordered = sorted(values)
    return ordered[max(0, math.ceil(p / 100 * len(ordered)) - 1)]


def wer(errors: int, words: int) -> Optional[float]:
    return 100.0 * errors / words if words else None


class Scorer:
    """Normalizes and aligns once per distinct (unit, hypothesis) and remembers the counts."""

    def __init__(self) -> None:
        self.normalize = normalizer()
        self.cache: Dict[Tuple[str, str, str], Dict[str, int]] = {}
        self.unassigned = 0

    def norm(self, text: str) -> str:
        self.unassigned += unassigned(text or "")
        return self.normalize(text or "")

    def count(self, unit: str, ref_norm: str, hyp_norm: str) -> Dict[str, int]:
        key = (unit, ref_norm, hyp_norm)
        if key not in self.cache:
            self.cache[key] = align(ref_norm.split(), hyp_norm.split())
        return self.cache[key]


def set_units(scorer: Scorer, set_id: str, records: List[dict], data_dir: Path) -> List[dict]:
    """Scored units of one set: one per clip, or one per call for Earnings-22. Each unit has id, words, seconds,
    the clip records it covers, and per field (raw, cleaned) its normalized hypothesis and counts."""
    manifest = read_jsonl(data_dir / set_id / "cases.jsonl")
    cases = {case["id"]: case for case in manifest}
    if len(cases) != len(manifest):
        raise BenchError(f"{set_id}: cases.jsonl has duplicate clip IDs")
    if len({record["id"] for record in records}) != len(records):
        raise BenchError(f"{set_id}: the run has duplicate clip IDs")
    unknown = [r["id"] for r in records if r["id"] not in cases]
    if unknown:
        raise BenchError(f"{set_id}: {len(unknown)} records name clips that cases.jsonl does not list")
    units: List[dict] = []
    if set_id == E22:
        references = {r["call"]: r["text"] for r in read_jsonl(data_dir / set_id / "references.jsonl")}
        expected_chunks = Counter(case["call"] for case in manifest)
        by_call: Dict[str, List[dict]] = {}
        for record in records:
            by_call.setdefault(cases[record["id"]]["call"], []).append(record)
        for call in sorted(by_call):
            chunk_records = by_call[call]
            ref_norm = scorer.norm(references[call])
            unit = {"id": call, "records": chunk_records, "complete": len(chunk_records) == expected_chunks[call],
                    "ref": ref_norm, "words": len(ref_norm.split()),
                    "seconds": sum(r["seconds"] for r in chunk_records)}
            for field in ("raw", "cleaned"):
                for r in chunk_records:
                    scorer.unassigned += unassigned(r.get(field) or "")
                joined = merge_chunks((call, cases[r["id"]]["chunk"], r.get(field) or "") for r in chunk_records)[call]
                unit[field] = scorer.normalize(joined)
                unit[field + "Counts"] = scorer.count(call, ref_norm, unit[field])
            units.append(unit)
        return units
    for record in records:
        ref_norm = scorer.norm(cases[record["id"]]["text"])
        if ref_norm.strip() in ("", NOT_SCORED_REFERENCE):
            units.append({"id": record["id"], "records": [record], "excluded": True, "seconds": record["seconds"]})
            continue
        unit = {"id": record["id"], "records": [record], "ref": ref_norm, "words": len(ref_norm.split()),
                "seconds": record["seconds"]}
        for field in ("raw", "cleaned"):
            unit[field] = scorer.norm(record.get(field) or "")
            unit[field + "Counts"] = scorer.count(record["id"], ref_norm, unit[field])
        units.append(unit)
    return units


def totals(units: List[dict], field: str) -> Dict[str, object]:
    out: Dict[str, object] = {k: sum(u[field + "Counts"][k] for u in units) for k in ("ins", "del", "sub", "total")}
    words = sum(u["words"] for u in units)
    out["wer"] = wer(out["total"], words)  # type: ignore[arg-type]
    return out


def load_run(run_dir: Path) -> Tuple[dict, Dict[str, List[dict]]]:
    meta_path = run_dir / "meta.json"
    try:
        manifest = meta_path.read_bytes()
    except FileNotFoundError as error:
        raise BenchError(f"{run_dir}: no meta.json") from error
    meta = json.loads(manifest)
    entries = meta.get("sets") if isinstance(meta, dict) else None
    if not isinstance(entries, dict) or any(not re.fullmatch(r"[a-z0-9]+(?:-[a-z0-9]+)*", s)
                                            or not isinstance(entry, dict) for s, entry in entries.items()):
        raise BenchError(f"{run_dir}: invalid set entries in meta.json")
    sets = sorted(entries, key=lambda s: (DEFAULT_SETS.index(s) if s in DEFAULT_SETS else 99, s))
    records = {s: read_jsonl(run_dir / f"{s}.jsonl") for s in sets if (run_dir / f"{s}.jsonl").exists()}
    try:
        current = meta_path.read_bytes()
    except FileNotFoundError as error:
        raise BenchError(f"{run_dir}: meta.json disappeared while reading run logs") from error
    if current != manifest:
        raise BenchError(f"{run_dir}: meta.json changed while reading run logs")
    return meta, records


def leaderboard_row(path: Optional[Path], engine: str) -> Tuple[Optional[dict], Optional[dict]]:
    if path is None or not path.exists():
        return None, None
    board = read_json(path)
    return board, board.get("models", {}).get(ENGINE_MODELS.get(engine, ""))


# Score -----------------------------------------------------------------------------------------------------------------

def model_attempted(record: dict) -> bool:
    if "modelAttempted" in record:
        return record["modelAttempted"] is True
    # Legacy runs only recorded the final route. Both routing and model generation can emit tooLong,
    # so old tooLong rows cannot establish that a model was tried.
    return record.get("route") == "model" or (
        record.get("route") == "rules" and record.get("reason") in
        ("guardTripped", "deadline", "modelFailed", "modelNotReady"))


def score_run(run_dir: Path, data_dir: Path, leaderboard: Optional[Path], pins_path: Path = PINS) -> dict:
    meta, records = load_run(run_dir)
    return score_snapshot(run_dir, data_dir, leaderboard, read_json(pins_path), meta, records)


def score_snapshot(run_dir: Path, data_dir: Path, leaderboard: Optional[Path], pins: dict,
                   meta: dict, records: Dict[str, List[dict]]) -> dict:
    scorer = Scorer()
    report: dict = {"run": run_dir.name, "sets": {}, "mac": {k: meta.get(k) for k in MAC_FIELDS},
                    "python": ".".join(map(str, sys.version_info[:3])), "unicode": unicodedata.unidata_version,
                    "cleanupDeadlineMs": BENCH_DEADLINE_MS, "productDeadlineMs": PRODUCT_DEADLINE_MS}
    short_units: List[dict] = []
    board_meta = None
    for set_id, set_records in records.items():
        info = meta["sets"][set_id]
        board, row = leaderboard_row(leaderboard, info.get("engine", ""))
        board_meta = board_meta or board
        units = set_units(scorer, set_id, set_records, data_dir)
        scored = [u for u in units if not u.get("excluded")]
        raw, cleaned = totals(scored, "raw"), totals(scored, "cleaned")
        seconds = sum(r["seconds"] for r in set_records)
        asr_ms = [r.get("asrMs") for r in set_records]
        rtfx = seconds / (sum(asr_ms) / 1000) if asr_ms and all(isinstance(x, (int, float)) for x in asr_ms) \
            and sum(asr_ms) > 0 else None
        final = {}
        for label, low, high in BUCKETS:
            values = [r["finalMs"] for r in set_records if r.get("mode") == "batch" and r.get("finalMs") is not None
                      and (low < r["seconds"] <= high or (low == 0.0 and r["seconds"] == 0.0))]
            final[label] = {"n": len(values), "p50": percentile(values, 50), "p95": percentile(values, 95)}
        routes: Dict[str, int] = {}
        reasons: Dict[str, int] = {}
        for r in set_records:
            route = r.get("route") or "none"
            routes[route] = routes.get(route, 0) + 1
            if r.get("reason"):
                reasons[r["reason"]] = reasons.get(r["reason"], 0) + 1
        model_ms = [r["cleanupMs"] for r in set_records if r.get("route") == "model" and r.get("cleanupMs") is not None]
        over_deadline = sum(1 for r in set_records if model_attempted(r) and r.get("cleanupMs") is not None
                            and r["cleanupMs"] > PRODUCT_DEADLINE_MS)
        words = sum(u["words"] for u in scored)
        route_diff, worse = route_attribution(scorer, set_id, scored, data_dir, words)
        column = pins.get(set_id, {}).get("name", set_id)
        published = row.get(column) if row else None
        entry = {
            "id": set_id, "name": column, "clips": len(set_records), "scoredUnits": len(scored),
            "excluded": len(units) - len(scored), "calls": len(scored) if set_id == E22 else None,
            "seconds": seconds, "hours": seconds / 3600, "words": words, "raw": raw, "cleaned": cleaned,
            "rtfx": rtfx, "finalMs": final, "routes": routes, "reasons": reasons,
            "cleanupMs": {"n": len(model_ms), "p50": percentile(model_ms, 50), "p95": percentile(model_ms, 95),
                          "overProductDeadline": over_deadline},
            "routeDifference": route_diff, "worse": worse,
            "leaderboard": published,
            "difference": (raw["wer"] - published) if published is not None and raw["wer"] is not None else None,
            "engine": info.get("engine"), "variant": info.get("variant"), "limit": info.get("limit"),
            "power": info.get("power"), "loadStart": info.get("loadStart"), "loadEnd": info.get("loadEnd"),
            "start": info.get("start"), "end": info.get("end"),
        }
        report["sets"][set_id] = entry
        if set_id in SHORT_SETS:
            short_units.extend(u for u in scored if u["seconds"] <= SHORT_MAX_SECONDS)
    short_words = sum(u["words"] for u in short_units)
    report["short"] = {
        "sets": [s for s in SHORT_SETS if s in records], "clips": len(short_units),
        "hours": sum(u["seconds"] for u in short_units) / 3600, "words": short_words,
        "werRaw": wer(sum(u["rawCounts"]["total"] for u in short_units), short_words),
        "werCleaned": wer(sum(u["cleanedCounts"]["total"] for u in short_units), short_words),
    }
    if all(s in report["sets"] for s in DEFAULT_SETS):
        report["mean"] = {"label": MEAN_LABEL,
                          "werRaw": sum(report["sets"][s]["raw"]["wer"] for s in DEFAULT_SETS) / len(DEFAULT_SETS),
                          "werCleaned": sum(report["sets"][s]["cleaned"]["wer"] for s in DEFAULT_SETS) / len(DEFAULT_SETS)}
    else:
        report["mean"] = None
    report["leaderboard"] = None if board_meta is None else {
        k: board_meta.get(k) for k in ("leaderboard", "version", "retrieved", "elemId")}
    report["unassigned"] = scorer.unassigned
    return report


def route_attribution(scorer: Scorer, set_id: str, units: List[dict], data_dir: Path,
                      words: int) -> Tuple[Dict[str, Optional[float]], List[str]]:
    """Per route, the points the set's WER moves when only that route's clips are cleaned; and the ids (never text)
    of model-route clips whose cleaned WER exceeds raw by more than WORSE_POINTS (not per chunk for Earnings-22)."""
    diff: Dict[str, Optional[float]] = {}
    worse: List[str] = []
    present = {r.get("route") or "none" for u in units for r in u["records"]}
    for route in ROUTES + sorted(present - set(ROUTES)):
        if route not in present or not words:
            diff[route] = None
            continue
        delta = 0
        if set_id == E22:
            cases = {c["id"]: c for c in read_jsonl(data_dir / set_id / "cases.jsonl")}
            for u in units:
                if not any((r.get("route") or "none") == route for r in u["records"]):
                    continue
                mixed = merge_chunks((u["id"], cases[r["id"]]["chunk"],
                                      r.get("cleaned") if (r.get("route") or "none") == route else r.get("raw"))
                                     for r in u["records"])[u["id"]]
                delta += scorer.count(u["id"], u["ref"], scorer.normalize(mixed))["total"] - u["rawCounts"]["total"]
        else:
            for u in units:
                if (u["records"][0].get("route") or "none") == route:
                    delta += u["cleanedCounts"]["total"] - u["rawCounts"]["total"]
        diff[route] = 100.0 * delta / words
    if set_id != E22:
        for u in units:
            if u["records"][0].get("route") == "model" and u["words"] and \
                    100.0 * (u["cleanedCounts"]["total"] - u["rawCounts"]["total"]) / u["words"] > WORSE_POINTS:
                worse.append(u["id"])
    return diff, worse


def fmt(value: Optional[float], digits: int = 2) -> str:
    if value is None:
        return "-"
    text = f"{value:.{digits}f}"
    return text[1:] if text.startswith("-") and float(text) == 0 else text


def fmt_signed(value: Optional[float]) -> str:
    if value is None:
        return "-"
    text = f"{value:+.2f}"
    return "0.00" if text in ("+0.00", "-0.00") else text


def format_report(report: dict) -> str:
    lines = []
    header = ["set", "clips", "hours", "words", "raw WER", "cleaned WER", "RTFx", "routes m/r/n", "leaderboard",
              "difference"]
    rows = [header]
    for s in report["sets"].values():
        routes = "/".join(str(s["routes"].get(r, 0)) for r in ROUTES)
        rows.append([s["id"], str(s["clips"]), fmt(s["hours"]), str(s["words"]), fmt(s["raw"]["wer"]),
                     fmt(s["cleaned"]["wer"]), fmt(s["rtfx"], 1), routes, fmt(s["leaderboard"]),
                     fmt_signed(s["difference"])])
    short = report["short"]
    rows.append(["dictation length (15 s or less)", str(short["clips"]), fmt(short["hours"]), str(short["words"]),
                 fmt(short["werRaw"]), fmt(short["werCleaned"]), "", "", "", ""])
    widths = [max(len(r[i]) for r in rows) for i in range(len(header))]
    for r in rows:
        lines.append("  ".join(c.ljust(w) if i == 0 else c.rjust(w) for i, (c, w) in enumerate(zip(r, widths))))
    if report.get("mean"):
        lines.append(f"{report['mean']['label']}: raw {fmt(report['mean']['werRaw'])}, "
                     f"cleaned {fmt(report['mean']['werCleaned'])} (Halo's own figure; not comparable with the "
                     "leaderboard's average)")
    lines.append(f"dictation length pools {', '.join(short['sets'])}; it is Halo's own figure and is never compared "
                 "with a leaderboard number")
    for s in report["sets"].values():
        lines.append(f"{s['id']}:")
        if s["excluded"]:
            lines.append(f"  {s['excluded']} clips not scored (empty normalized reference, as the leaderboard does)")
        if s["calls"] is not None:
            lines.append(f"  scored per call: {s['calls']} calls")
        lines.append("  raw ins/del/sub {}/{}/{}; cleaned ins/del/sub {}/{}/{}".format(
            s["raw"]["ins"], s["raw"]["del"], s["raw"]["sub"], s["cleaned"]["ins"], s["cleaned"]["del"],
            s["cleaned"]["sub"]))
        lines.append("  finalMs (batch clips): " + "; ".join(
            f"{label} n={b['n']} p50={fmt(b['p50'], 0)} p95={fmt(b['p95'], 0)}" for label, b in s["finalMs"].items()))
        c = s["cleanupMs"]
        lines.append(f"  cleanup model route: n={c['n']} p50={fmt(c['p50'], 0)} ms p95={fmt(c['p95'], 0)} ms; "
                     f"{c['overProductDeadline']} model attempts over {PRODUCT_DEADLINE_MS} ms (deadline lifted to "
                     f"{BENCH_DEADLINE_MS} ms)")
        lines.append("  reasons: " + (", ".join(f"{k} {v}" for k, v in sorted(s["reasons"].items())) or "-"))
        lines.append("  cleaned minus raw, points by route: " + ", ".join(
            f"{route} {fmt_signed(v)}" for route, v in s["routeDifference"].items()))
        if s["id"] == E22:
            lines.append(f"  Earnings-22 is not in the per-clip list of model cleanup regressions over "
                         f"{WORSE_POINTS:.0f} WER points because the reference transcripts cover whole calls only.")
        else:
            lines.append(f"  model-route clips over {WORSE_POINTS:.0f} points worse: "
                         + (" ".join(s["worse"]) if s["worse"] else "none"))
    board = report.get("leaderboard")
    lines.append("footer:")
    lines.append("  leaderboard: " + (f"{board['leaderboard']} {board['version']} (retrieved {board['retrieved']}, "
                                      f"{board['elemId']})" if board else "-"))
    mac = report["mac"]
    memory = f"{mac['memoryBytes'] / 2 ** 30:.0f} GB" if mac.get("memoryBytes") else "-"
    lines.append(f"  mac: {mac.get('chip') or '-'}, {memory}, macOS {mac.get('macOS') or '-'} "
                 f"({mac.get('macOSBuild') or '-'}), {mac.get('model') or '-'}")
    for s in report["sets"].values():
        lines.append(f"  {s['id']}: power {s['power'] or '-'}; load {fmt_load(s['loadStart'])} at start, "
                     f"{fmt_load(s['loadEnd'])} at end; engine {s['engine']}, variant {s['variant']}, "
                     f"limit {s['limit'] if s['limit'] is not None else 'none'}")
    lines.append(f"  python {report['python']}, unicode {report['unicode']}; unassigned characters "
                 f"{report['unassigned']}")
    return "\n".join(lines)


def fmt_load(load: Optional[List[float]]) -> str:
    return " ".join(f"{x:.2f}" for x in load) if load else "-"


def cmd_score(args: argparse.Namespace) -> int:
    run_dir = Path(args.run)
    report = score_run(run_dir, Path(args.data), Path(args.leaderboard))
    with open(run_dir / "report.json", "w") as handle:
        json.dump(report, handle, indent=2, ensure_ascii=True)
        handle.write("\n")
    print(format_report(report))
    return 0


# Compare ---------------------------------------------------------------------------------------------------------------

def compare_runs(run_a: Path, run_b: Path, data_dir: Path, sets: Optional[List[str]] = None) -> List[dict]:
    """Paired comparison of raw WER (b minus a) per set, by clip, or by call for Earnings-22."""
    _, rec_a = load_run(run_a)
    _, rec_b = load_run(run_b)
    scorer = Scorer()
    out = []
    for set_id in sets or [s for s in rec_a if s in rec_b]:
        if set_id not in rec_a or set_id not in rec_b:
            raise BenchError(f"{set_id}: not in both runs")
        units_a = {u["id"]: u for u in set_units(scorer, set_id, rec_a[set_id], data_dir) if not u.get("excluded")}
        units_b = {u["id"]: u for u in set_units(scorer, set_id, rec_b[set_id], data_dir) if not u.get("excluded")}
        modes_a = {r["id"]: r.get("mode") for r in rec_a[set_id]}
        modes_b = {r["id"]: r.get("mode") for r in rec_b[set_id]}
        unmatched = units_a.keys() ^ units_b.keys()
        paired_clips = modes_a.keys() & modes_b.keys()
        if set_id == E22:
            for call in units_a.keys() & units_b.keys():
                if not (units_a[call]["complete"] and units_b[call]["complete"]):
                    unmatched.add(call)
                    paired_clips.difference_update(r["id"] for r in units_a[call]["records"])
        ids = sorted(units_a.keys() - unmatched)
        changed = sum(modes_a[i] != modes_b[i] for i in paired_clips)
        errors_a = [units_a[i]["rawCounts"]["total"] for i in ids]
        errors_b = [units_b[i]["rawCounts"]["total"] for i in ids]
        words = [units_a[i]["words"] for i in ids]
        diff, low, high = paired_bootstrap(errors_a, errors_b, words)
        if low is None or (low <= 0 <= high):
            verdict = "no detectable difference"
        elif high < 0:
            verdict = "b is lower (fewer errors)"
        else:
            verdict = "b is higher (more errors)"
        out.append({"set": set_id, "units": len(ids), "unmatched": len(unmatched),
                    "werA": wer(sum(errors_a), sum(words)), "werB": wer(sum(errors_b), sum(words)),
                    "difference": diff, "low": low, "high": high, "modeChanged": changed, "verdict": verdict})
    return out


def paired_bootstrap(errors_a: List[int], errors_b: List[int], words: List[int]):
    n = len(words)
    if not n or not sum(words):
        return None, None, None
    diff = 100.0 * (sum(errors_b) - sum(errors_a)) / sum(words)
    rng = random.Random(0)
    samples = []
    for _ in range(BOOTSTRAP_RESAMPLES):
        picks = [rng.randrange(n) for _ in range(n)]
        w = sum(words[p] for p in picks)
        samples.append(100.0 * sum(errors_b[p] - errors_a[p] for p in picks) / w if w else 0.0)
    samples.sort()
    return diff, samples[int(0.025 * BOOTSTRAP_RESAMPLES)], samples[int(0.975 * BOOTSTRAP_RESAMPLES) - 1]


def format_compare(rows: List[dict]) -> str:
    lines = []
    for r in rows:
        lines.append(f"{r['set']}: {r['units']} paired units, raw WER a {fmt(r['werA'])}, b {fmt(r['werB'])}; "
                     f"difference {fmt_signed(r['difference'])} points, 95% interval [{fmt(r['low'])}, "
                     f"{fmt(r['high'])}]; {r['modeChanged']} clips changed mode; {r['verdict']}")
        if r["unmatched"]:
            lines.append(f"  {r['unmatched']} unmatched units were left out")
    return "\n".join(lines)


def cmd_compare(args: argparse.Namespace) -> int:
    print(format_compare(compare_runs(Path(args.run_a), Path(args.run_b), Path(args.data), args.sets)))
    return 0


# Publish ---------------------------------------------------------------------------------------------------------------

def publish_refusal(meta: dict, records: Dict[str, List[dict]], data_dir: Path, pins: dict) -> Optional[str]:
    missing_mac = [k for k in MAC_FIELDS if meta.get(k) in (None, "")]
    if missing_mac:
        return f"the run lacks the Mac fields {', '.join(missing_mac)}"
    sets = meta.get("sets", {})
    for set_id in sets:
        if set_id not in pins:
            return f"{set_id} is not a pinned set"
        if pins[set_id].get("licenseClass") != "commercial-ok":
            return f"{set_id} has license class {pins[set_id].get('licenseClass')}; only commercial-ok sets are published"
    capped = [s for s, info in sets.items() if info.get("limit") is not None]
    if capped:
        return f"a capped run cannot be published (limit on {', '.join(capped)})"
    for key, wanted in (("engine", "ultra"), ("variant", "default")):
        other = [f"{s} {info.get(key)}" for s, info in sets.items() if info.get(key) != wanted]
        if other:
            return f"only the default {key} ({wanted}) is published; {', '.join(other)}"
    raw_only = [s for s, info in sets.items() if info.get("cleanup", True) is not True]
    if raw_only:
        return f"a run without cleanup cannot be published ({', '.join(raw_only)})"
    for set_id, info in sets.items():
        provenance = {key: info.get(key) for key in ("commit", "fluidAudio")}
        for key in ("model", "cleanupModel"):
            model = info.get(key)
            if not isinstance(model, dict):
                return f"{set_id}: missing or invalid {key}"
            for field in ("repo", "revision"):
                provenance[f"{key}.{field}"] = model.get(field)
        for key, value in provenance.items():
            if not isinstance(value, str) or not value.strip():
                return f"{set_id}: missing or invalid {key}"
    for key in ("commit", "engine", "variant", "limit", "model", "cleanupModel", "fluidAudio"):
        values = {json.dumps(info.get(key), sort_keys=True) for info in sets.values()}
        if len(values) > 1:
            return f"the sets differ in {key}: {', '.join(sorted(values))}"
    missing = [s for s in DEFAULT_SETS if s not in sets or s not in records]
    if missing:
        return f"a partial run cannot be published: missing {', '.join(missing)}"
    for set_id in DEFAULT_SETS:
        expected = [case["id"] for case in read_jsonl(data_dir / set_id / "cases.jsonl")]
        observed = [record["id"] for record in records[set_id]]
        if len(set(expected)) != len(expected):
            return f"{set_id}: cases.jsonl has duplicate clip IDs"
        if len(set(observed)) != len(observed):
            return f"{set_id}: the run has duplicate clip IDs"
        if set(observed) != set(expected):
            return f"a partial run cannot be published: {set_id} clip IDs do not match cases.jsonl"
    extra = [s for s in sets if s not in DEFAULT_SETS]
    if extra:
        return f"only the default sets are published; the run also has {', '.join(extra)}"
    return None


def has_timing_load(start: object, end: object) -> bool:
    return all(isinstance(load, list) and load and type(load[0]) in (int, float)
               and 0 <= load[0] <= MAX_TIMING_LOAD for load in (start, end))


def latency_refusal(latency: object) -> Optional[str]:
    fixtures = latency.get("fixtures") if isinstance(latency, dict) else None
    if not isinstance(fixtures, list) or len(fixtures) != len(LATENCY_FIXTURES):
        return "latency must include exactly the three benchmark fixtures"
    if any(not isinstance(entry, dict) or entry.get("fixture") not in LATENCY_FIXTURES for entry in fixtures):
        return "latency contains an invalid benchmark fixture"
    if len({entry["fixture"] for entry in fixtures}) != len(LATENCY_FIXTURES):
        return "latency repeats a benchmark fixture"
    for entry in fixtures:
        name = entry["fixture"]
        count = entry.get("count")
        if (type(count) is not int or count < LATENCY_MIN_TRIALS or entry.get("target") != LATENCY_TARGET
                or entry.get("inserted") != count or entry.get("outcomes") != {"inserted": count}
                or entry.get("routes") != {"axWrite": count}):
            return f"{name}: public latency requires at least {LATENCY_MIN_TRIALS} verified TextEdit axWrite trials"
        loads = entry.get("loadAverage")
        if not isinstance(loads, dict) or not has_timing_load(loads.get("start"), loads.get("end")):
            return f"{name}: latency requires recorded one-minute loads at most {MAX_TIMING_LOAD}"
        if entry.get("power") != "AC Power" or entry.get("note") != LATENCY_NOTE:
            return f"{name}: public latency requires AC power and the file-harness note"
        p50, p95, maximum = (entry.get(key) for key in ("p50", "p95", "max"))
        if not all(type(value) in (int, float) and math.isfinite(value) for value in (p50, p95, maximum)):
            return f"{name}: latency percentiles and maximum must be finite numbers"
        if not 0 <= p50 <= p95 <= maximum:
            return f"{name}: latency percentiles and maximum are inconsistent"
        if p50 > LATENCY_P50_MAX_MS or p95 > LATENCY_P95_MAX_MS:
            return f"{name}: public latency requires p50 <= {LATENCY_P50_MAX_MS} ms and p95 <= {LATENCY_P95_MAX_MS} ms"
    return None


def numbers(values: Iterable[object]) -> bool:
    return all(type(value) in (int, float) and math.isfinite(value) for value in values)


def whole(values: Iterable[object]) -> bool:
    return all(type(value) is int and value >= 0 for value in values)


def recorded_load(load: object) -> bool:
    """A one-minute load was recorded, whatever it was: recall does not depend on it, timing does."""
    return isinstance(load, list) and len(load) >= 1 and numbers(load[:1]) and load[0] >= 0


def terms_refusal(document: object) -> Optional[str]:
    """Why the dictionary-recall report cannot be published, or None (add-dictionary-recall-bench D5)."""
    terms = document.get("terms") if isinstance(document, dict) else None
    if not isinstance(terms, dict):
        return "the report holds no terms section; run the harness's stage 2 with the 1,000-term dictionary"
    if terms.get("protocol") != TERMS_PROTOCOL:
        return f"the terms section is not the {TERMS_PROTOCOL} protocol"
    run = terms.get("run")
    if not isinstance(run, dict):
        return "the terms section records no run"
    if run.get("split") != TERMS_SPLIT:
        return f"only the {TERMS_SPLIT} split is published; the run used {run.get('split')!r}"
    if run.get("clips") != TERMS_CLIPS:
        return f"the published protocol scores {TERMS_CLIPS} clips; the run scored {run.get('clips')}"
    drawing = run.get("dictionary")
    if not isinstance(drawing, dict):
        return "the run records no dictionary"
    if drawing.get("size") != TERMS_SIZE:
        return f"the published protocol needs a dictionary of {TERMS_SIZE} terms, not {drawing.get('size')}"
    committed = read_json(DRAWING)
    if any(drawing.get(key) != committed[key] for key in ("names", "drawn", "seed", "digest")):
        return "the dictionary is not the committed drawing (its names, drawn terms, seed or digest differ)"
    if drawing.get("dataset") != TERMS_DATASET or drawing.get("revision") != TERMS_REVISION:
        return f"the dictionary was drawn from {drawing.get('dataset')} at {drawing.get('revision')}"
    if not isinstance(run.get("measured"), str) or not re.fullmatch(r"\d{4}-\d{2}-\d{2}", run["measured"]):
        return "the run has no measurement date"
    mac = run.get("mac")
    missing = [k for k in TERMS_MAC_FIELDS if not isinstance(mac, dict) or mac.get(k) in (None, "")]
    if missing:
        return f"the run lacks the Mac fields {', '.join(missing)}"
    if not isinstance(run.get("power"), str) or not run["power"].strip():
        return "the run records no power source"
    if not (recorded_load(run.get("loadStart")) and recorded_load(run.get("loadEnd"))):
        return "the run records no one-minute load at its start and end"
    models = run.get("models")
    if not isinstance(models, dict) or set(models) != {"speech", "boost"}:
        return "the run names no speech and boosting model"
    for name, pin in models.items():
        if not isinstance(pin, dict) or not all(isinstance(pin.get(k), str) and pin[k].strip()
                                                for k in ("repo", "revision")):
            return f"the {name} model has no repository and revision"
    if not whole([terms.get(key) for key in TERMS_COUNTS]):
        return f"the terms section needs whole counts for {', '.join(TERMS_COUNTS)}"
    if terms["hardTerms"] + terms["easyTerms"] != terms["spokenNames"]:
        return "the hard and easy terms do not add up to the spoken names"
    if terms["referenceWords"] == 0 or terms["spokenNames"] == 0:
        return "the terms section scored no words or no spoken name"
    rows = terms.get("rows")
    if not isinstance(rows, list) or [r.get("row") if isinstance(r, dict) else None for r in rows] != TERMS_ROWS:
        return f"the terms section must hold the rows {', '.join(TERMS_ROWS)}"
    for row in rows:
        name = row["row"]
        if not whole([row.get(key) for key in TERMS_ROW_COUNTS]):
            return f"{name}: the row needs whole counts for {', '.join(TERMS_ROW_COUNTS)}"
        if row["boostedTerms"] > TERMS_BOOST_CAP:
            return f"{name}: Halo boosts at most {TERMS_BOOST_CAP} terms, not {row['boostedTerms']}"
        if row["hardFound"] > terms["hardTerms"] or row["easyKept"] > terms["easyTerms"]:
            return f"{name}: the row found more terms than the clips hold"
        if not numbers([row.get(key) for key in ("hardRecall", "easyRetention", "falseAlarmsPerThousandWords")]):
            return f"{name}: the row's shares must be finite numbers"
        if not 0 <= row["hardRecall"] <= 100 or not 0 <= row["easyRetention"] <= 100:
            return f"{name}: the row's shares must be percentages"
        for key, part, of in (("hardRecall", row["hardFound"], terms["hardTerms"]),
                              ("easyRetention", row["easyKept"], terms["easyTerms"])):
            # Either rounding of an exact half: Swift rounds it up, Python's round() would not.
            if abs(row[key] - (part * 100 / of if of else 0)) > 0.05 + 1e-9:
                return f"{name}: {key} does not match its counts"
        alarms = row["falseAlarms"] * 1000 / terms["referenceWords"]
        if abs(row["falseAlarmsPerThousandWords"] - alarms) > 0.05:
            return f"{name}: falseAlarmsPerThousandWords does not match its counts"
    return None


def terms_block(terms: dict, wer_only: bool) -> dict:
    """The published `terms` of results.json: counts, shares, revisions, the date, the Mac and its load."""
    run = terms["run"]
    drawing, mac = run["dictionary"], run["mac"]
    timed = not wer_only and has_timing_load(run["loadStart"], run["loadEnd"])
    rows = []
    for row in terms["rows"]:
        published = {key: row[key] for key in
                     ["row", "boostedTerms", "hardFound", "hardRecall", "easyKept", "easyRetention", "falseAlarms",
                      "falseAlarmsPerThousandWords", "drawnFalseAlarms"]}
        snap = row.get("snapP50Milliseconds")
        published["snapP50Milliseconds"] = round(snap, 1) if timed and type(snap) in (int, float) else None
        rows.append(published)
    return {
        "protocol": TERMS_PROTOCOL,
        "measured": run["measured"],
        "mac": {"model": mac["model"], "chip": mac["chip"], "memoryGB": round(mac["memoryBytes"] / 2 ** 30),
                "macOS": mac["macOS"], "macOSBuild": mac["macOSBuild"], "power": run["power"],
                "loadAverage": {"start": run["loadStart"], "end": run["loadEnd"]}},
        "dataset": {"source": TERMS_DATASET, "revision": TERMS_REVISION, "license": TERMS_LICENSE,
                    "attribution": TERMS_ATTRIBUTION, "split": run["split"], "clips": run["clips"]},
        "models": {name: {"repo": pin["repo"], "revision": pin["revision"]} for name, pin in run["models"].items()},
        "dictionary": {key: drawing[key] for key in ("size", "names", "drawn", "seed", "digest")},
        "spokenNames": terms["spokenNames"], "hardTerms": terms["hardTerms"], "easyTerms": terms["easyTerms"],
        "distractorNames": terms["distractorNames"], "drawnTerms": terms["drawnTerms"],
        "referenceWords": terms["referenceWords"], "rows": rows,
    }


def build_results(report: dict, meta: dict, pins: dict, board: Optional[dict], latency: Optional[dict],
                  terms: Optional[dict], wer_only: bool) -> dict:
    sets_meta = meta["sets"]
    first = sets_meta[DEFAULT_SETS[0]]
    ordered = sorted(sets_meta.values(), key=lambda info: info.get("start") or "")
    powers = sorted({info.get("power") for info in sets_meta.values() if info.get("power")})
    row = (board or {}).get("models", {}).get(ENGINE_MODELS["ultra"]) or {}
    results = {
        "schema": 1,
        "measured": max(info.get("end") or "" for info in sets_meta.values())[:10],
        "mac": {"model": meta["model"], "chip": meta["chip"], "memoryGB": round(meta["memoryBytes"] / 2 ** 30),
                "macOS": meta["macOS"], "macOSBuild": meta["macOSBuild"],
                "power": powers[0] if len(powers) == 1 else "mixed: " + ", ".join(powers),
                "loadAverage": {"start": ordered[0].get("loadStart"), "end": ordered[-1].get("loadEnd")}},
        "halo": {"commit": first.get("commit"), "engine": ENGINE_NAMES["ultra"], "model": first.get("model"),
                 "fluidAudio": first.get("fluidAudio"), "cleanupModel": first.get("cleanupModel")},
        "normalizer": dict(NORMALIZER),
        "scorer": {"python": report["python"], "unicode": report["unicode"]},
        "cleanup": {"deadlineMs": BENCH_DEADLINE_MS,
                    "overProductDeadline": None if wer_only else
                    sum(s["cleanupMs"]["overProductDeadline"] for s in report["sets"].values())},
        "short": {"sets": report["short"]["sets"], "clips": report["short"]["clips"],
                  "hours": round(report["short"]["hours"], 3), "words": report["short"]["words"],
                  "werRaw": round(report["short"]["werRaw"], 2), "werCleaned": round(report["short"]["werCleaned"], 2)},
        "sets": [],
        "reference": {"name": (board or {}).get("leaderboard"), "version": (board or {}).get("version"),
                      "retrieved": (board or {}).get("retrieved"), "model": ENGINE_MODELS["ultra"],
                      "sets": {s: row.get(pins[s]["name"]) for s in DEFAULT_SETS}},
    }
    if wer_only:
        results["timingDeferred"] = True
    for set_id in DEFAULT_SETS:
        s, pin = report["sets"][set_id], pins[set_id]
        name, description = PLAIN[set_id]
        results["sets"].append({
            "id": set_id, "name": name, "description": description, "leaderboardName": pin["name"],
            "source": pin["repo"], "revision": pin["revision"], "license": pin["license"],
            "attribution": pin["attribution"], "clips": s["clips"], "hours": round(s["hours"], 3), "words": s["words"],
            "werRaw": round(s["raw"]["wer"], 2), "werCleaned": round(s["cleaned"]["wer"], 2),
            "rtfx": None if wer_only or s["rtfx"] is None else round(s["rtfx"], 1),
            "routes": {r: s["routes"].get(r, 0) for r in ROUTES},
        })
    if latency is not None:
        results["latency"] = [{k: entry[k] for k in LATENCY_KEYS if k in entry} for entry in latency["fixtures"]]
    if terms is not None:
        results["terms"] = terms_block(terms["terms"], wer_only)
    return results


def forbidden_content(results: dict) -> Optional[str]:
    def keys(value):
        if isinstance(value, dict):
            for k, v in value.items():
                yield k
                yield from keys(v)
        elif isinstance(value, list):
            for v in value:
                yield from keys(v)

    bad = sorted({k for k in keys(results) if k in ("raw", "cleaned", "text")})
    if bad:
        return f"the results would hold the fields {', '.join(bad)}"
    if re.search(r"https?://", json.dumps(results)):
        return "the results would hold a URL"
    return None


def publish(run_dir: Path, out: Path, data_dir: Path, pins_path: Path, leaderboard: Path,
            latency_path: Optional[Path], terms_path: Optional[Path], wer_only: bool) -> Optional[str]:
    """Writes the results file, or returns why the run cannot be published (the file is then unchanged)."""
    if wer_only and latency_path is not None:
        return "--wer-only defers every timing figure, so it cannot publish latency"
    meta, records = load_run(run_dir)
    pins = read_json(pins_path)
    refusal = publish_refusal(meta, records, data_dir, pins)
    if refusal:
        return refusal
    if not wer_only:
        for set_id, info in meta["sets"].items():
            if not has_timing_load(info.get("loadStart"), info.get("loadEnd")):
                return f"{set_id}: timing requires recorded one-minute loads at most {MAX_TIMING_LOAD}; use --wer-only"
    latency = None
    if latency_path is not None:
        latency = read_json(latency_path)
        refusal = latency_refusal(latency)
        if refusal:
            return refusal
    terms = None
    if terms_path is not None:
        terms = read_json(terms_path)
        refusal = terms_refusal(terms)
        if refusal:
            return refusal
    report = score_snapshot(run_dir, data_dir, leaderboard, pins, meta, records)
    board = read_json(leaderboard) if leaderboard.exists() else None
    results = build_results(report, meta, pins, board, latency, terms, wer_only)
    problem = forbidden_content(results)
    if problem:
        return problem
    out.parent.mkdir(parents=True, exist_ok=True)
    partial = out.with_name(f".{out.name}.{uuid.uuid4().hex}.partial")
    handle = partial.open("x")
    try:
        with handle:
            json.dump(results, handle, indent=2, ensure_ascii=True)
            handle.write("\n")
        os.replace(partial, out)
    finally:
        partial.unlink(missing_ok=True)
    return None


def cmd_publish(args: argparse.Namespace) -> int:
    refusal = publish(Path(args.run), Path(args.out), Path(args.data), Path(args.pins), Path(args.leaderboard),
                      Path(args.latency) if args.latency else None,
                      Path(args.terms) if args.terms else None, args.wer_only)
    if refusal:
        print(f"error: {refusal}", file=sys.stderr)
        return 1
    print(f"wrote {args.out}")
    return 0


# Golden (make bench-golden) --------------------------------------------------------------------------------------------

def cmd_golden(args: argparse.Namespace) -> int:
    """Runs the real upstream code over the parity inputs; needs regex and kaldialign (uv)."""
    sys.path.insert(0, str(VENDOR))
    import kaldialign  # type: ignore[import-not-found]
    import regex  # type: ignore[import-not-found]
    from open_asr_leaderboard.normalizer import EnglishTextNormalizer

    if not hasattr(regex, "Pattern"):
        print("error: golden needs the real regex package, not the shim", file=sys.stderr)
        return 1
    inputs = read_inputs()
    bad = [n for n, s in enumerate(inputs, 1) if unassigned(s)]
    if bad:
        print(f"error: normalizer-inputs.jsonl lines {bad} hold characters unassigned in Unicode "
              f"{unicodedata.unidata_version}", file=sys.stderr)
        return 1
    norm = EnglishTextNormalizer()
    with open(TESTDATA / "normalizer-golden.jsonl", "w") as handle:
        for s in inputs:
            handle.write(json.dumps(norm(s), ensure_ascii=True) + "\n")
    with open(TESTDATA / "align-golden.jsonl", "w") as handle:
        for pair in read_jsonl(TESTDATA / "align-pairs.jsonl"):
            ref, hyp = pair["ref"].split(), pair["hyp"].split()
            compound = kaldialign.edit_distance(ref, hyp, merge_compounds=True)
            plain = kaldialign.edit_distance(ref, hyp, merge_compounds=False)
            line = {k: compound[k] for k in ("ins", "del", "sub", "total")}
            line.update({"plain" + k.capitalize(): plain[k] for k in ("ins", "del", "sub", "total")})
            handle.write(json.dumps(line, ensure_ascii=True) + "\n")
    print(f"wrote the goldens with Python {sys.version.split()[0]}, Unicode {unicodedata.unidata_version}, "
          f"kaldialign {kaldialign.__version__}, regex {regex.__version__}")
    return 0


def read_inputs() -> List[str]:
    with open(TESTDATA / "normalizer-inputs.jsonl") as handle:
        return [json.loads(line) for line in handle if line.strip()]


# Selftest (make bench-check) -------------------------------------------------------------------------------------------

def selftest() -> int:
    failures: List[str] = []

    def check(name: str, ok: bool, detail: str = "") -> None:
        if not ok:
            failures.append(f"{name}{': ' + detail if detail else ''}")

    # Vendored files and the regex shim.
    for name, digest in VENDORED_SHA256.items():
        actual = hashlib.sha256((VENDOR / "open_asr_leaderboard" / name).read_bytes()).hexdigest()
        check(f"vendored {name} SHA-256", actual == digest, f"{actual} != {digest}")
    norm = normalizer()
    from open_asr_leaderboard.normalizer import BasicMultilingualTextNormalizer, BasicTextNormalizer

    # The only regex calls in normalizer.py: letter splitting and the multilingual punctuation pass.
    for name, call in (("BasicTextNormalizer(split_letters=True)", BasicTextNormalizer(split_letters=True)),
                       ("BasicMultilingualTextNormalizer()", BasicMultilingualTextNormalizer())):
        try:
            call("x")
            check(f"regex shim {name}", False, "returned text")
        except RuntimeError as error:
            check(f"regex shim {name}", "never calls regex" in str(error), str(error))

    # Normalizer parity, inside the running Unicode tables.
    inputs = read_inputs()
    golden = [json.loads(line) for line in (TESTDATA / "normalizer-golden.jsonl").read_text().splitlines()]
    check("normalizer golden length", len(golden) == len(inputs), f"{len(golden)} != {len(inputs)}")
    for n, (s, expected) in enumerate(zip(inputs, golden), 1):
        check(f"normalizer input {n} assigned in Unicode {unicodedata.unidata_version}", not unassigned(s))
        got = norm(s)
        check(f"normalizer golden line {n}", got == expected, f"{got!r} != {expected!r}")
    check("normalizer example", norm("Um, I paid $1,250.50 for twenty-one whitepapers, colour me impressed!")
          == "i paid $1250.50 for 21 whitepapers color me impressed")

    # Aligner: the task 3.4 cases, then parity with kaldialign.
    cases = [(["white", "paper"], ["whitepaper"], {"total": 0}), (["whitepaper"], ["white", "paper"], {"total": 0}),
             ("the cat sat on the mat".split(), "the cat sit on the".split(), {"sub": 1, "del": 1, "total": 2}),
             ([], ["a"], {"ins": 1, "total": 1})]
    for ref, hyp, want in cases:
        got = align(ref, hyp)
        check(f"align {ref} {hyp}", all(got[k] == v for k, v in want.items()), str(got))
    pairs = read_jsonl(TESTDATA / "align-pairs.jsonl")
    expected_pairs = read_jsonl(TESTDATA / "align-golden.jsonl")
    check("align golden length", len(pairs) == len(expected_pairs), f"{len(pairs)} != {len(expected_pairs)}")
    for n, (pair, want) in enumerate(zip(pairs, expected_pairs), 1):
        ref, hyp = pair["ref"].split(), pair["hyp"].split()
        compound, plain = align(ref, hyp), align(ref, hyp, merge_compounds=False)
        got = dict(compound, **{"plain" + k.capitalize(): plain[k] for k in ("ins", "del", "sub", "total")})
        check(f"align golden line {n}", got == want, f"{got} != {want}")

    # Chunk merge: out-of-order chunks, an empty chunk.
    merged = merge_chunks([("c1", 2, "improved as well."), ("c2", 1, ""), ("c1", 0, "Revenue grew"), ("c3", 0, " x "),
                           ("c1", 1, "this quarter"), ("c2", 0, "Thank you")])
    check("chunk merge", merged == {"c1": "Revenue grew this quarter improved as well.", "c2": "Thank you", "c3": "x"},
          str(merged))

    selftest_run(check)
    selftest_compare(check)
    selftest_publish(check)

    # The pin check that prep.py runs after each download.
    sys.path.insert(0, str(HERE))
    from prep import check_file

    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "f.bin"
        path.write_bytes(b"halo")
        actual = hashlib.sha256(b"halo").hexdigest()
        wrong = "0" * 64
        reason = check_file(path, 4, wrong)
        check("prep.check_file mismatch", reason is not None and actual in reason and wrong in reason, str(reason))
        check("prep.check_file match", check_file(path, 4, actual) is None)

    # The latency summary of make bench-latency (task 6.1).
    from latency import selftest_checks

    selftest_checks(check)

    for failure in failures:
        print(f"FAIL {failure}")
    if failures:
        print(f"bench-check: {len(failures)} failures")
        return 1
    print("ok bench-check")
    return 0


def close(a: Optional[float], b: float) -> bool:
    return a is not None and abs(a - b) < 1e-9


def selftest_run(check) -> None:
    from unittest.mock import patch

    with tempfile.TemporaryDirectory() as tmp:
        for change in ("replace", "remove"):
            run = copy_run(Path(tmp), change)
            manifest = run / "meta.json"
            original_read = read_jsonl

            def change_during_read(path):
                rows = original_read(path)
                if path.name == "ami-cleaned.jsonl":
                    if change == "replace":
                        edit_meta(run, lambda meta: meta["sets"].pop("ami-cleaned"))
                    else:
                        manifest.unlink()
                return rows

            with patch.object(sys.modules[__name__], "read_jsonl", change_during_read):
                try:
                    load_run(run)
                except BenchError as error:
                    check(f"reject manifest {change} during read", "meta.json" in str(error), str(error))
                else:
                    check(f"reject manifest {change} during read", False)
        run = copy_run(Path(tmp), "invalid-set-id")
        edit_meta(run, lambda meta: meta["sets"].update({"AMI-cleaned": {}}))
        try:
            load_run(run)
        except BenchError as error:
            check("reject ambiguous recorded set ID", "meta.json" in str(error), str(error))
        else:
            check("reject ambiguous recorded set ID", False)
    report = score_run(TESTDATA / "run", TESTDATA / "data", TESTDATA / "leaderboard.json")
    sets = report["sets"]
    ami, monsoon, vox, e22 = (sets[s] for s in DEFAULT_SETS[:1] + DEFAULT_SETS[2:] + [E22])
    check("ami raw WER", close(ami["raw"]["wer"], 0.0), str(ami["raw"]))
    check("ami cleaned WER", close(ami["cleaned"]["wer"], 100 * 2 / 19) and ami["cleaned"]["del"] == 2,
          str(ami["cleaned"]))
    check("monsoon WER", close(monsoon["raw"]["wer"], 100 / 13) and close(monsoon["cleaned"]["wer"], 100 / 13))
    check("voxpopuli raw WER", close(vox["raw"]["wer"], 200 / 13) and vox["raw"]["ins"] == 1 and vox["raw"]["sub"] == 1,
          str(vox["raw"]))
    check("voxpopuli empty reference excluded", vox["excluded"] == 1 and vox["words"] == 13)
    check("earnings-22 per call", e22["calls"] == 3 and e22["words"] == 18 and close(e22["raw"]["wer"], 100 / 18),
          str(e22["raw"]))
    check("ami rtfx", close(ami["rtfx"], 100.0), str(ami["rtfx"]))
    check("short pooling", report["short"]["clips"] == 5 and report["short"]["words"] == 29
          and close(report["short"]["werRaw"], 200 / 29) and close(report["short"]["werCleaned"], 300 / 29)
          and close(report["short"]["hours"], 46 / 3600), str(report["short"]))
    check("four-set mean", report["mean"] is not None and report["mean"]["label"] == MEAN_LABEL
          and close(report["mean"]["werRaw"], (0 + 100 / 13 + 200 / 13 + 100 / 18) / 4))
    check("route split ami", close(ami["routeDifference"]["model"], 200 / 19) and close(ami["routeDifference"]["rules"], 0)
          and ami["routeDifference"]["none"] is None, str(ami["routeDifference"]))
    check("route split voxpopuli", close(vox["routeDifference"]["model"], -100 / 13)
          and close(vox["routeDifference"]["rules"], -100 / 13), str(vox["routeDifference"]))
    check("route split earnings-22", close(e22["routeDifference"]["rules"], -100 / 18), str(e22["routeDifference"]))
    check("earnings-22 model cleanup still changes call-level WER",
          close(e22["routeDifference"]["model"], 300 / 18), str(e22["routeDifference"]))
    check("earnings-22 has no per-clip regressions listed", e22["worse"] == [], str(e22["worse"]))
    check("20-point list", ami["worse"] == ["a2"] and vox["worse"] == [] and monsoon["worse"] == [],
          f"{ami['worse']} {vox['worse']}")
    check("cleanup timing excludes rules-only clips and exactly 250 ms",
          ami["cleanupMs"]["overProductDeadline"] == 1 and monsoon["cleanupMs"]["overProductDeadline"] == 0)
    check("cleanup timing counts guarded and legacy deadline fallbacks",
          vox["cleanupMs"]["overProductDeadline"] == 1 and e22["cleanupMs"]["overProductDeadline"] == 1,
          f"{vox['cleanupMs']} {e22['cleanupMs']}")
    check("cleanup percentiles still describe accepted model output",
          ami["cleanupMs"]["p50"] == 120 and vox["cleanupMs"]["n"] == 2 and vox["cleanupMs"]["p95"] == 100)
    check("finalMs buckets", vox["finalMs"]["up to 3 s"]["n"] == 1 and monsoon["finalMs"]["3 to 6.5 s"]["p95"] == 60
          and ami["finalMs"]["6.5 to 15 s"]["n"] == 2, str(vox["finalMs"]))
    check("leaderboard row", close(ami["leaderboard"], 1.0) and close(ami["difference"], -1.0), str(ami["leaderboard"]))
    check("leaderboard row missing", vox["leaderboard"] is None and vox["difference"] is None)
    text = format_report(report)
    e22_section = text.split(f"\n{E22}:\n", 1)[1].split("\nmonsoon-en-in:\n", 1)[0].splitlines()
    check("earnings-22 report explains the exception next to the call-level route split",
          e22_section[-2:] == [
              "  cleaned minus raw, points by route: model +16.67, rules -5.56, none -",
              "  Earnings-22 is not in the per-clip list of model cleanup regressions over 20 WER points "
              "because the reference transcripts cover whole calls only.",
          ], "\n".join(e22_section))
    check("report lists per-clip regressions for the other three sets",
          [line for line in text.splitlines() if line.startswith("  model-route clips over 20 points worse:")] == [
              "  model-route clips over 20 points worse: a2",
              "  model-route clips over 20 points worse: none",
              "  model-route clips over 20 points worse: none",
          ])
    for needle in ("Test Leaderboard 0.0.1", "Test Chip", "power AC Power", "load 1.50 2.50 3.50 at start",
                   "4.50 5.50 6.50 at end", f"unicode {unicodedata.unidata_version}", "python 3.",
                   MEAN_LABEL):
        check(f"report footer has {needle!r}", needle in text)
    vox_row = next(line for line in text.splitlines() if line.startswith("voxpopuli-cleaned "))
    check("missing leaderboard row prints a dash", vox_row.split()[-1] == "-" and vox_row.split()[-2] == "-", vox_row)
    board, _ = leaderboard_row(TESTDATA / "missing.json", "ultra")
    check("missing leaderboard file", board is None)


def copy_run(tmp: Path, name: str) -> Path:
    run = tmp / name
    shutil.copytree(TESTDATA / "run", run)
    return run


def edit_meta(run: Path, change: Callable[[dict], None]) -> None:
    meta = read_json(run / "meta.json")
    change(meta)
    (run / "meta.json").write_text(json.dumps(meta))


def selftest_compare(check) -> None:
    same = compare_runs(TESTDATA / "run", TESTDATA / "run", TESTDATA / "data")
    check("compare identical runs", len(same) == 4 and all(
        fmt_signed(r["difference"]) == "0.00" and fmt(r["low"]) == "0.00" and fmt(r["high"]) == "0.00"
        and r["modeChanged"] == 0 and r["verdict"] == "no detectable difference" for r in same), format_compare(same))
    with tempfile.TemporaryDirectory() as tmp:
        run = copy_run(Path(tmp), "b")
        lines = read_jsonl(run / "voxpopuli-cleaned.jsonl")
        lines[0]["mode"] = "split2"
        lines[0]["raw"] = "the committee adopted the report"
        (run / "voxpopuli-cleaned.jsonl").write_text("".join(json.dumps(r) + "\n" for r in lines))
        rows = compare_runs(TESTDATA / "run", run, TESTDATA / "data", ["voxpopuli-cleaned"])
        check("compare mode change", rows[0]["modeChanged"] == 1 and close(rows[0]["difference"], -100 / 13),
              format_compare(rows))

        chunks = read_jsonl(run / f"{E22}.jsonl")
        partial = [dict(r, mode="split2") if r["id"] == "e0" else r for r in chunks if r["id"] != "e2"]
        (run / f"{E22}.jsonl").write_text("".join(json.dumps(r) + "\n" for r in reversed(partial)))
        rows = compare_runs(TESTDATA / "run", run, TESTDATA / "data", [E22])
        row = rows[0]
        check("compare excludes a call missing a chunk", row["units"] == 2 and row["unmatched"] == 1
              and row["difference"] == 0 and row["modeChanged"] == 0, format_compare(rows))

        matched_partial = copy_run(Path(tmp), "both-partial")
        (matched_partial / f"{E22}.jsonl").write_text("".join(json.dumps(r) + "\n" for r in chunks if r["id"] != "e2"))
        row = compare_runs(matched_partial, run, TESTDATA / "data", [E22])[0]
        check("compare excludes a call incomplete in both runs", row["units"] == 2 and row["unmatched"] == 1
              and row["modeChanged"] == 0, str(row))


def selftest_publish(check) -> None:
    pins = read_json(PINS)
    with tempfile.TemporaryDirectory() as tmp_name:
        tmp = Path(tmp_name)
        out = tmp / "results.json"
        sentinel = '{"sentinel": true}\n'

        def attempt(run: Path, pins_path: Path = PINS, latency: Optional[Path] = None,
                    terms: Optional[Path] = None) -> Optional[str]:
            out.write_text(sentinel)
            refusal = publish(run, out, TESTDATA / "data", pins_path, TESTDATA / "leaderboard.json", latency, terms,
                              False)
            check(f"refused publish leaves the file unchanged ({run.name})", refusal is None or
                  out.read_text() == sentinel)
            return refusal

        def refused(name: str, change: Callable[[dict], None], expect: str) -> None:
            run = copy_run(tmp, name)
            edit_meta(run, change)
            refusal = attempt(run)
            check(f"publish refuses {name}", refusal is not None and expect in refusal, str(refusal))

        def partial(meta: dict) -> None:
            del meta["sets"]["monsoon-en-in"]

        refused("partial", partial, "a partial run cannot be published")
        refused("capped", lambda m: [s.update(limit=20) for s in m["sets"].values()], "a capped run cannot be published")
        refused("one-capped", lambda m: m["sets"]["ami-cleaned"].update(limit=20), "a capped run cannot be published")
        refused("engine", lambda m: [s.update(engine="parakeetV2") for s in m["sets"].values()], "default engine")
        refused("variant", lambda m: [s.update(variant="split2") for s in m["sets"].values()], "default variant")
        refused("commits", lambda m: m["sets"]["ami-cleaned"].update(commit="1" * 40), "differ in commit")
        for field, other in (("model", "different-model"), ("cleanupModel", "different-cleanup")):
            refused(field, lambda m: m["sets"][E22][field].update(revision=other), f"differ in {field}")
        refused("fluidAudio", lambda m: m["sets"][E22].update(fluidAudio="other"), "differ in fluidAudio")
        for field in ("commit", "fluidAudio", "model", "cleanupModel"):
            refused(f"missing-{field}", lambda m: [s.pop(field) for s in m["sets"].values()], field)
        for field in ("model", "cleanupModel"):
            for key in ("repo", "revision"):
                refused(f"blank-{field}-{key}", lambda m: [s[field].update({key: " "}) for s in m["sets"].values()],
                        f"{field}.{key}")
        refused("no-cleanup", lambda m: m["sets"]["ami-cleaned"].update(cleanup=False), "without cleanup")
        refused("mac", lambda m: m.pop("chip"), "lacks the Mac fields chip")
        refused("missing-load", lambda m: m["sets"]["ami-cleaned"].pop("loadStart"), "--wer-only")
        refused("busy-run", lambda m: m["sets"]["ami-cleaned"].update(loadEnd=[51, 22, 12]), "--wer-only")

        run = copy_run(tmp, "short-set")
        lines = (run / "ami-cleaned.jsonl").read_text().splitlines(keepends=True)
        (run / "ami-cleaned.jsonl").write_text("".join(lines[:-1]))
        refusal = attempt(run)
        check("publish refuses a set with missing clips", refusal is not None and "partial" in refusal, str(refusal))

        run = copy_run(tmp, "duplicate-with-missing-clip")
        (run / "ami-cleaned.jsonl").write_text("".join(lines[:-1] + lines[:1]))
        refusal = attempt(run)
        check("duplicate clip cannot hide a missing clip", refusal is not None and out.read_text() == sentinel, str(refusal))
        try:
            score_run(run, TESTDATA / "data", TESTDATA / "leaderboard.json", PINS)
        except BenchError as error:
            check("scorer reports repeated IDs", "duplicate" in str(error), str(error))
        else:
            check("scorer refuses repeated IDs", False)

        latency = tmp / "latency.json"
        fixtures = [
            {"fixture": name, "count": 30, "inserted": 30, "p50": 120, "p95": 200, "max": 210,
             "outcomes": {"inserted": 30}, "routes": {"axWrite": 30}, "target": "com.apple.TextEdit",
             "loadAverage": {"start": [1, 2, 3], "end": [2, 3, 4]}, "power": "AC Power",
             "note": LATENCY_NOTE}
            for name in ("latency-3s", "latency-6s", "latency-10s")
        ]
        for name, entries in (
            ("no fixtures", []),
            ("repeated fixture", fixtures[:2] + fixtures[:1]),
            ("dry-run summary", fixtures[:2] + [dict(fixtures[2], count=1, inserted=0)]),
            ("incomplete trials", fixtures[:2] + [dict(fixtures[2], inserted=29)]),
            ("alternate route", fixtures[:2] + [dict(fixtures[2], routes={"axWrite": 29, "paste": 1})]),
            ("incorrect target", fixtures[:2] + [dict(fixtures[2], target="com.example.other")]),
            ("invalid percentile", fixtures[:2] + [dict(fixtures[2], p95=50)]),
            ("over median budget", fixtures[:2] + [dict(fixtures[2], p50=301, p95=400, max=400)]),
            ("over p95 budget", fixtures[:2] + [dict(fixtures[2], p95=501, max=501)]),
            ("unrecorded load", fixtures[:2] + [dict(fixtures[2], loadAverage=None)]),
            ("high latency load", fixtures[:2] + [dict(fixtures[2], loadAverage={"start": [51], "end": [1]})]),
            ("battery-powered run", fixtures[:2] + [dict(fixtures[2], power="Battery Power")]),
            ("missing harness note", fixtures[:2] + [dict(fixtures[2], note=None)]),
        ):
            latency.write_text(json.dumps({"fixtures": entries}))
            refusal = attempt(TESTDATA / "run", latency=latency)
            check(f"publish refuses {name} latency", refusal is not None and out.read_text() == sentinel, str(refusal))
        for count in (30, 31):
            measured = [dict(entry, p50=300, p95=500, max=700, count=count, inserted=count, outcomes={"inserted": count},
                             routes={"axWrite": count}) for entry in fixtures]
            latency.write_text(json.dumps({"fixtures": measured}))
            refusal = attempt(TESTDATA / "run", latency=latency)
            check(f"publish complete direct-insertion timing ({count} per fixture)",
                  refusal is None and len(read_json(out)["latency"]) == 3, str(refusal))

        terms = tmp / "terms.json"

        committed = read_json(DRAWING)

        def terms_report(**changes) -> dict:
            """A report in the shape the harness's stage 2 writes, with 100 clips and 1,000 terms."""
            run = {
                "split": "dev", "clips": 100, "measured": "2026-12-21", "power": "AC Power",
                "loadStart": [2.1, 3.0, 4.0], "loadEnd": [2.5, 3.1, 4.1],
                "mac": {"chip": "Test Chip", "model": "Mac00,0", "memoryBytes": 48 * 2 ** 30, "macOS": "26.1",
                        "macOSBuild": "25B78"},
                "models": {"speech": {"repo": "FluidInference/parakeet-ultra-coreml", "revision": "a" * 40},
                           "boost": {"repo": "FluidInference/parakeet-ctc-110m-coreml", "revision": "b" * 40}},
                "dictionary": {**{key: committed[key] for key in ("size", "names", "drawn", "seed", "digest")},
                               "dataset": TERMS_DATASET, "revision": TERMS_REVISION},
            }
            rows = [{"row": "cold", "boostedTerms": 50, "hardFound": 20, "hardRecall": 28.2, "easyKept": 97,
                     "easyRetention": 99.0, "falseAlarms": 4, "falseAlarmsPerThousandWords": 0.2,
                     "drawnFalseAlarms": 0, "everydayOverwritten": 0, "replacements": 180,
                     "snapP50Milliseconds": 2.4},
                    {"row": "warm", "boostedTerms": 50, "hardFound": 46, "hardRecall": 64.8, "easyKept": 98,
                     "easyRetention": 100.0, "falseAlarms": 6, "falseAlarmsPerThousandWords": 0.3,
                     "drawnFalseAlarms": 0, "everydayOverwritten": 0, "replacements": 210,
                     "snapP50Milliseconds": 2.5}]
            document = {"protocol": TERMS_PROTOCOL, "run": run, "spokenNames": 169, "hardTerms": 71, "easyTerms": 98,
                        "distractorNames": 9_900, "drawnTerms": 90_000, "referenceWords": 20_000, "rows": rows}
            document.update(changes)
            return {"split": "dev", "clips": 100, "terms": document}

        def change_run(document: dict, **changes) -> dict:
            document["terms"]["run"].update(changes)
            return document

        def change_dictionary(document: dict, **changes) -> dict:
            document["terms"]["run"]["dictionary"].update(changes)
            return document

        def change_row(document: dict, index: int, **changes) -> dict:
            document["terms"]["rows"][index].update(changes)
            return document

        for name, document, *reason in (
            ("a report without a terms section", {"clips": 100}),
            ("a section without a run", terms_report(run=None), "records no run"),
            ("a run without a dictionary", change_run(terms_report(), dictionary=None), "records no dictionary"),
            ("a dictionary without a seed", change_dictionary(terms_report(), seed=None), "committed drawing"),
            ("another drawing's digest", change_dictionary(terms_report(), digest="c" * 64), "committed drawing"),
            ("a missing count", terms_report(drawnTerms=None), "whole counts for spokenNames"),
            ("hard and easy that miss the spoken names", terms_report(spokenNames=170), "do not add up to the spoken"),
            ("no reference words", terms_report(referenceWords=0), "scored no words"),
            ("a missing row count", change_row(terms_report(), 0, falseAlarms=None), "needs whole counts"),
            ("a share that is not finite", change_row(terms_report(), 0, hardRecall=float("nan")), "finite numbers"),
            ("another protocol", terms_report(protocol="other-protocol")),
            ("a 500-term dictionary", change_dictionary(terms_report(), size=500)),
            ("a dictionary whose parts do not add up", change_dictionary(terms_report(), drawn=800)),
            ("a dictionary without a digest", change_dictionary(terms_report(), digest="short")),
            ("another dataset revision", change_dictionary(terms_report(), revision="d" * 40)),
            ("99 clips", change_run(terms_report(), clips=99)),
            ("the test split", change_run(terms_report(), split="test")),
            ("no measurement date", change_run(terms_report(), measured="yesterday")),
            ("no Mac chip", change_run(terms_report(), mac={"model": "Mac00,0", "memoryBytes": 1, "macOS": "26.1",
                                                            "macOSBuild": "25B78"})),
            ("no power source", change_run(terms_report(), power="")),
            ("no recorded load", change_run(terms_report(), loadEnd=None)),
            ("no boosting model", change_run(terms_report(), models={"speech": {"repo": "r", "revision": "v"}})),
            ("a model without a revision", change_run(terms_report(), models={
                "speech": {"repo": "r", "revision": " "}, "boost": {"repo": "r", "revision": "v"}})),
            ("counts that do not add up", terms_report(hardTerms=70)),
            ("one row", terms_report(rows=terms_report()["terms"]["rows"][:1])),
            ("rows in the wrong order", terms_report(rows=list(reversed(terms_report()["terms"]["rows"])))),
            ("more boosted terms than Halo sends", change_row(terms_report(), 1, boostedTerms=51)),
            ("more found terms than the clips hold", change_row(terms_report(), 1, hardFound=72), "more terms than the clips hold"),
            ("a recall that does not match its counts", change_row(terms_report(), 0, hardRecall=90.0)),
            ("a retention that does not match its counts", change_row(terms_report(), 1, easyRetention=50.0)),
            ("false alarms that do not match their counts",
             change_row(terms_report(), 0, falseAlarmsPerThousandWords=9.0)),
            ("a share outside 0 to 100", change_row(terms_report(), 0, hardRecall=-1), "must be percentages"),
        ):
            terms.write_text(json.dumps(document))
            refusal = attempt(TESTDATA / "run", terms=terms)
            check(f"publish refuses {name}", refusal is not None and out.read_text() == sentinel
                  and (not reason or reason[0] in refusal), str(refusal))

        terms.write_text(json.dumps(terms_report()))
        refusal = attempt(TESTDATA / "run", terms=terms)
        published = read_json(out) if refusal is None else {}
        block = published.get("terms", {})
        check("publish writes the dictionary-recall figures", refusal is None
              and block.get("dictionary", {}).get("size") == TERMS_SIZE
              and [row["row"] for row in block.get("rows", [])] == TERMS_ROWS
              and block["rows"][1]["hardRecall"] == 64.8 and block["rows"][0]["snapP50Milliseconds"] == 2.4
              and block["mac"]["memoryGB"] == 48 and block["dataset"]["revision"] == TERMS_REVISION
              and block["measured"] == "2026-12-21", str(refusal))

        # Swift rounds a half up where Python's round goes to even: 41 of 80 is written as 51.3.
        half = change_row(terms_report(hardTerms=80, spokenNames=178), 0, hardFound=41, hardRecall=51.3)
        half = change_row(half, 1, hardFound=40, hardRecall=50.0)
        terms.write_text(json.dumps(half))
        refusal = attempt(TESTDATA / "run", terms=terms)
        check("publish accepts a share Swift rounded half up", refusal is None, str(refusal))

        terms.write_text(json.dumps(terms_report()))
        out.write_text(sentinel)
        refusal = publish(TESTDATA / "run", out, TESTDATA / "data", PINS, TESTDATA / "leaderboard.json", None, terms,
                          True)
        block = read_json(out).get("terms", {}) if refusal is None else {}
        check("publish --wer-only publishes no snap time", refusal is None
              and [row["snapP50Milliseconds"] for row in block.get("rows", [])] == [None, None], str(refusal))

        # A run made under load keeps its recall figures and publishes no snap time (D9).
        terms.write_text(json.dumps(change_run(terms_report(), loadStart=[61.0, 40.0, 20.0])))
        refusal = attempt(TESTDATA / "run", terms=terms)
        block = read_json(out).get("terms", {}) if refusal is None else {}
        check("publish defers the snap time of a busy run", refusal is None
              and block.get("rows", [{}])[0].get("snapP50Milliseconds") is None
              and block["rows"][0]["hardRecall"] == 28.2, str(refusal))

        license_pins = tmp / "pins.json"
        changed = json.loads(json.dumps(pins))
        changed["voxpopuli-cleaned"]["licenseClass"] = "non-commercial"
        license_pins.write_text(json.dumps(changed))
        refusal = attempt(copy_run(tmp, "license"), license_pins)
        check("publish refuses a non-commercial set", refusal is not None and "license class" in refusal, str(refusal))

        # A writer may replace the run immediately after publication validates its snapshot.
        from unittest.mock import patch

        staged = []

        def fail_replace(source, destination):
            staged.append(Path(source))
            raise PermissionError("simulated replacement failure")

        with patch.object(os, "replace", fail_replace):
            for _ in range(2):
                try:
                    attempt(TESTDATA / "run")
                except PermissionError:
                    pass
        check("publish owns and cleans its temporary output",
              len(set(staged)) == 2 and all(p.parent == out.parent and not p.exists() for p in staged)
              and out.read_text() == sentinel, str(staged))

        run = copy_run(tmp, "replaced-after-validation")
        validate = publish_refusal

        def replace_validated_log(meta, records, data_dir, pins):
            refusal = validate(meta, records, data_dir, pins)
            clip_log = run / "ami-cleaned.jsonl"
            changed = [dict(record, raw="different") for record in read_jsonl(clip_log)]
            clip_log.write_text("".join(json.dumps(record) + "\n" for record in changed))
            return refusal

        with patch.object(sys.modules[__name__], "publish_refusal", replace_validated_log):
            refusal = attempt(run)
        check("publish scores the validated run snapshot", refusal is None
              and read_json(out)["sets"][0]["werRaw"] == 0.0, str(refusal))

        refusal = attempt(TESTDATA / "run")
        check("publish complete run", refusal is None, str(refusal))
        if refusal is None:
            results = read_json(out)
            check("published schema", results["schema"] == 1 and len(results["sets"]) == 4
                  and results["mac"]["chip"] == "Test Chip" and results["measured"] == "2026-12-07"
                  and results["short"]["clips"] == 5 and results["scorer"]["unicode"] == unicodedata.unidata_version
                  and results["cleanup"]["overProductDeadline"] == 3, str(results["cleanup"]))
            check("published file has no text", forbidden_content(results) is None
                  and not re.search(r'"(raw|cleaned|text)"', out.read_text()))
        out.write_text(sentinel)
        busy = tmp / "busy-run"
        refusal = publish(busy, out, TESTDATA / "data", PINS, TESTDATA / "leaderboard.json", None, None, True)
        results = read_json(out) if refusal is None else {}
        check("publish --wer-only", refusal is None and results.get("timingDeferred") is True
              and all(s["rtfx"] is None for s in results["sets"]) and results["cleanup"]["overProductDeadline"] is None,
              str(refusal))


# Entry -----------------------------------------------------------------------------------------------------------------

def main(argv: List[str]) -> int:
    parser = argparse.ArgumentParser(prog="bench.py", description=__doc__.splitlines()[0])
    sub = parser.add_subparsers(dest="command", required=True)
    score = sub.add_parser("score")
    score.add_argument("run")
    score.add_argument("--data", default=str(DATA))
    score.add_argument("--leaderboard", default=str(LEADERBOARD))
    compare = sub.add_parser("compare")
    compare.add_argument("run_a")
    compare.add_argument("run_b")
    compare.add_argument("--sets", nargs="+")
    compare.add_argument("--data", default=str(DATA))
    pub = sub.add_parser("publish")
    pub.add_argument("run")
    pub.add_argument("--latency")
    pub.add_argument("--terms")
    pub.add_argument("--wer-only", action="store_true")
    pub.add_argument("--out", default=str(RESULTS))
    pub.add_argument("--data", default=str(DATA))
    pub.add_argument("--pins", default=str(PINS))
    pub.add_argument("--leaderboard", default=str(LEADERBOARD))
    sub.add_parser("golden")
    sub.add_parser("selftest")
    args = parser.parse_args(argv)
    commands = {"score": cmd_score, "compare": cmd_compare, "publish": cmd_publish,
                "golden": cmd_golden, "selftest": lambda _: selftest()}
    try:
        return commands[args.command](args)
    except (BenchError, OSError, KeyError, ValueError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
