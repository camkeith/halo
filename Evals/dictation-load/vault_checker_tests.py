"""Synthetic, temporary checker inputs only. No app, audio capture or release evidence."""

import contextlib
import copy
import io
import json
import tempfile
import wave
from pathlib import Path


def invoke(g0, args, passed):
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        status = g0.main(args)
    result = json.loads(out.getvalue())
    if (status == 0) != passed or result.get("passed", True) != passed:
        raise AssertionError((args[0], status, result))
    return result


def observations(plan, counters):
    rows = []
    for index in range(2 * plan["pairs"]):
        pair, leg = divmod(index, 2)
        loaded = leg != pair % 2
        key = 9000 * index + 2000
        rows.append(
            {
                "version": 1,
                "runID": plan["runID"],
                "pair": pair,
                "mode": plan["mode"],
                "condition": plan["load"] if loaded else "idle",
                "fixture": plan["fixtureIDs"][pair % 2],
                "fixtureSHA256": plan["fixtureSHA256"][pair % 2],
                "outcome": "inserted",
                "endToInsertMs": 210 if loaded else 200,
                "cleanupMs": 250,
                "writerChecks": 2,
                "writerWaits": 0,
                "keyDownMs": key,
                "settledMs": key + (3000 if pair % 2 == 0 else 6500) + 250,
                "steps": [{"startMs": key - 200, "endMs": key - 50, "cpuMs": 10}] if loaded else [],
                "exchangeMs": [key - 60] if loaded and "published" in counters else [],
                "work": dict.fromkeys(counters, 1) if loaded else {},
            }
        )
    return rows


def check(g0):
    with tempfile.TemporaryDirectory() as temp:
        base = Path(temp)
        fixtures = []
        for name, frames in g0.FIXTURES:
            path = base / (name + ".wav")
            with wave.open(str(path), "wb") as audio:
                audio.setparams((1, 2, 16000, frames, "NONE", ""))
                audio.writeframes(bytes(frames * 2))
            fixtures.append({"id": name, "path": path.name, "sha256": g0.digest(path.read_bytes())})
        manifest, output, plan_path = base / "manifest.json", base / "observations.jsonl", base / "plan.json"
        manifest.write_text(json.dumps({"version": 1, "fixtures": fixtures}))
        report = ["vault-report", str(plan_path)]
        invoke(g0, report, False)
        load, mode = "vault-pack", "managed"
        plan_args = ["vault-plan", str(manifest), load, mode, "200", str(output)]
        plan = invoke(g0, plan_args, True)
        invoke(g0, [*plan_args[:4], "199", str(output)], False)
        invoke(g0, [*plan_args[:3], "jsonl", "200", str(output)], False)
        plan_path.write_text(json.dumps(plan))
        missing = invoke(g0, report, False)
        if missing["stage"] != "observations" or missing["error"] != "missing input":
            raise AssertionError("missing observations receipt")
        rows = observations(plan, g0.VAULT_MODES[load, mode])

        def save(data):
            output.write_text("".join(json.dumps(row) + "\n" for row in data))

        rows[1]["work"]["verified"] = 0  # One in flight, with other legs fully verified.
        save(rows)
        invoke(g0, report, True)
        save(rows[:-1])
        invoke(g0, report, False)
        save(rows)
        path.write_bytes(path.read_bytes()[:-2])
        invoke(g0, report, False)
        invoke(g0, plan_args, False)

        # Remaining tests use the validated in-memory plan. Aggregate all threshold
        # failures into one run to keep the bootstrap self-test inexpensive.
        def reject(label, data):
            try:
                g0.vault_measurements(plan, data)
            except ValueError:
                return
            raise AssertionError("accepted " + label)

        reject("reversed ABBA", [rows[1], rows[0]] + rows[2:])
        reject("extra leg", rows + rows[-1:])
        for key, bad in [
            ("pair", 1),
            ("mode", "fresh"),
            ("fixture", "6.5s"),
            ("fixtureSHA256", "wrong"),
            ("outcome", "failed"),
            ("writerChecks", 0),
            ("writerWaits", 1),
            ("cleanupMs", float("nan")),
            ("endToInsertMs", True),
            ("steps", []),
            ("exchangeMs", [rows[1]["keyDownMs"]]),
            ("work", dict(rows[1]["work"], markdownBytes=0)),
            ("work", dict(rows[1]["work"], published=2)),
            ("work", dict(rows[1]["work"], verified=2)),
            ("exchangeMs", []),
            ("exchangeMs", [6000]),
            ("steps", [{"startMs": 11001, "endMs": 11002, "cpuMs": 1}]),
        ]:
            reject(key, [rows[0], dict(rows[1], **{key: bad})] + rows[2:])
        missing = dict(rows[1])
        del missing["cleanupMs"]
        reject("missing cleanup", [rows[0], missing] + rows[2:])
        slow = copy.deepcopy(rows)
        for row in slow:
            row["cleanupMs"] = 251
            if row["work"]:
                row["endToInsertMs"] = 501
                row["steps"].append(
                    {"startMs": row["keyDownMs"] - 1, "endMs": row["keyDownMs"] + 301, "cpuMs": 11}
                )
        verdict = g0.vault_measurements(plan, slow)
        if set(verdict["failed"]) != set(verdict["limits"]):
            raise AssertionError("absolute or bootstrap limit missed")
        for row in slow:
            if row["work"]:
                row["work"]["verified"] = 0
        reject("no verified publications", slow)
        for row in slow:
            if row["work"]:
                row["work"]["verified"] = 1
                row["work"]["retired"] = 0
        reject("no verified stale retirement", slow)

        # The point ratio is 1.0, but enough pairs get slower to fail its upper bound.
        if g0.bootstrap_upper([200] * 200, [200] * 101 + [240] * 99) <= 1.05:
            raise AssertionError("bootstrap confidence limit missed")
        for (load, mode), counters in g0.VAULT_MODES.items():
            test_plan = dict(plan, load=load, mode=mode)
            zero = observations(test_plan, counters)
            if g0.vault_measurements(test_plan, zero)["failed"]:
                raise AssertionError("rejected valid synthetic " + mode)
            for counter in [counters[0], *(["maxSizeAssets"] if "maxSizeAssets" in counters else [])]:
                negative = [zero[0], dict(zero[1], work=dict(zero[1]["work"], **{counter: 0})), *zero[2:]]
                try:
                    g0.vault_measurements(test_plan, negative)
                except ValueError:
                    continue
                raise AssertionError(f"accepted {mode} without evidence for {counter}")
