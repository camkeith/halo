"""Made-up `brain-saturated` runs, one defect at a time. No app, model or release evidence."""

import contextlib
import copy
import io
import json
import tempfile
from pathlib import Path

M4_MAX = ("Apple M4 Max", 64 * 2**30)
SAMPLES = {"3s": 48000, "6s": 96000, "10s": 160000}


def observations(pairs=200, idle=200, loaded=205, mac=M4_MAX):
    """Rows as the app writes them: a trial, its progress when it ran under the load, then its steps."""
    rows, fixtures = [], list(SAMPLES)
    for index in range(2 * pairs):
        pair, leg = divmod(index, 2)
        under_load = leg != pair % 2
        fixture = fixtures[pair % 3]
        rows.append({
            "pair": pair, "condition": "brain-saturated" if under_load else "idle", "fixture": fixture,
            "samples": SAMPLES[fixture], "endToInsertMs": loaded if under_load else idle, "outcome": "inserted",
            "cleanup": "s1-mini-q4km"})
        if under_load:
            rows.append({
                "condition": "brain-saturated", "pair": pair, "chip": mac[0], "memoryBytes": mac[1],
                "graph": {"before": 4, "held": 1, "after": 2}, "retrieval": {"before": 9, "held": 0, "after": 5}})
            rows.append({"condition": "brain-saturated", "stepMs": 12.5})
    return rows


def check(g0):
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder) / "g0.jsonl"

        def failing(rows):
            path.write_text("".join(json.dumps(row) + "\n" for row in rows), encoding="utf-8")
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                status = g0.report(path)
            failed = [line.split()[2].rstrip(":") for line in out.getvalue().splitlines() if line.startswith("FAIL g0")]
            if (status == 0) == bool(failed):
                raise AssertionError((status, out.getvalue()))
            return failed

        def expect(label, rows, wanted):
            found = failing(rows)
            if found != wanted:
                raise AssertionError(f"{label}: expected {wanted}, got {found}")

        def changed(change, **options):
            rows = copy.deepcopy(observations(**options))
            change(rows)
            return rows

        def legs(rows):
            return [row for row in rows if "outcome" in row]

        def marks(rows):
            return [row for row in rows if "graph" in row]

        expect("a complete run", observations(), [])

        # A load that stood still measures nothing, whichever half it was and whenever it stopped.
        for producer in ("graph", "retrieval"):
            for field, value in (("before", 0), ("after", 0), ("held", 2)):
                expect(f"{producer} {field} {value}",
                       changed(lambda rows: marks(rows)[7][producer].update({field: value})), ["overlap"])
        expect("no progress line", changed(lambda rows: rows.remove(marks(rows)[3])), ["overlap"])
        expect("two progress lines",
               changed(lambda rows: rows.insert(rows.index(marks(rows)[3]), marks(rows)[3])), ["overlap"])

        def borrow(rows):
            # Work of a loaded trial written behind the idle one beside it.
            mark = marks(rows)[1]
            rows.remove(mark)
            idle = next(row for row in legs(rows) if row["pair"] == mark["pair"] and row["condition"] == "idle")
            rows.insert(rows.index(idle) + 1, mark)

        expect("progress behind an idle trial", changed(borrow), ["overlap"])
        expect("progress of another pair", changed(lambda rows: marks(rows)[3].update(pair=90)), ["overlap"])
        expect("a negative count", changed(lambda rows: marks(rows)[3]["graph"].update(before=-1)), ["overlap"])
        expect("a field nobody expects", changed(lambda rows: marks(rows)[3].update(note="x")), ["overlap"])

        # Order, identifiers and audio.
        def swap(rows):
            first, second = [index for index, row in enumerate(rows) if row.get("pair") == 4 and "outcome" in row]
            rows[first], rows[second] = rows[second], rows[first]

        expect("legs out of order", changed(swap), ["order", "overlap"])
        expect("a pair number twice", changed(lambda rows: legs(rows)[8].update(pair=3)), ["order"])
        expect("a pair with two fixtures", changed(lambda rows: legs(rows)[9].update(fixture="3s", samples=48000)),
               ["order"])
        expect("a leg cut short", changed(lambda rows: legs(rows)[9].update(samples=100)), ["order"])
        expect("no sample count", changed(lambda rows: legs(rows)[9].pop("samples")), ["order"])
        expect("one length only", changed(lambda rows: [row.update(samples=48000) for row in legs(rows)]), ["order"])

        # Missing observations are not dropped from the median.
        def lose(rows):
            row = next(row for row in legs(rows) if row["condition"] == "idle")
            row.update(outcome="failed:nothingHeard")
            row.pop("endToInsertMs")

        expect("a trial that inserted nothing", changed(lose), ["pairs", "measured", "bootstrap"])
        expect("199 pairs", observations(pairs=199), ["pairs"])

        # The medians are 200 and 208, a ratio of 1.04, but which trials land in the middle is close to chance.
        def noisy(rows):
            idle = [row for row in legs(rows) if row["condition"] == "idle"]
            loaded = [row for row in legs(rows) if row["condition"] == "brain-saturated"]
            for index, row in enumerate(loaded):
                row["endToInsertMs"] = 208 if index < 101 else 240
            for row in idle:
                row["endToInsertMs"] = 200

        rows = changed(noisy)
        loaded = [row["endToInsertMs"] for row in legs(rows) if row["condition"] == "brain-saturated"]
        if g0.percentile(loaded, 50) * 100 > 200 * 105:
            raise AssertionError("the point estimate was meant to pass")
        expect("a point estimate that passes by luck", rows, ["bootstrap"])

        # Bars by Mac. No other Mac borrows them.
        expect("M4 Max p50 301", observations(idle=300, loaded=301), ["tier"])
        m1, base = ("Apple M1", 8 * 2**30), ("Apple M4", 16 * 2**30)
        expect("M1 8 GB p50 700", observations(idle=690, loaded=700, mac=m1), [])
        expect("M1 8 GB p50 701", observations(idle=690, loaded=701, mac=m1), ["tier"])
        expect("base 16 GB p95 500", observations(idle=490, loaded=500, mac=base), [])
        expect("base 16 GB p95 501", observations(idle=490, loaded=501, mac=base), ["p95", "tier"])
        for mac in (("Apple M1", 16 * 2**30 + 2**33), ("Apple M2", 8 * 2**30), ("This Mac", 64 * 2**30)):
            expect(f"{mac[0]} has no bar", observations(mac=mac), ["tier"])
        expect("two Macs in one run", changed(lambda rows: marks(rows)[5].update(chip="Apple M2 Pro")), ["tier"])

        # The report names the tier as pending, so a run on another Mac is not read as a failed bar.
        failing(observations(mac=("Apple M2", 8 * 2**30)))
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            g0.report(path)
        if "pending: no bar for Apple M2 with 8 GB" not in out.getvalue():
            raise AssertionError(out.getvalue())
