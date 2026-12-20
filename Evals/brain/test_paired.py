from fractions import Fraction
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest

from corpus import build
from paired import STRATA, bootstrap_lower_bound, compare, mcnemar


def sample(**counts):
    return [
        {"id": f"{stratum}-{number}", "stratum": stratum,
         "required": [[r"\bfresh\b"]], "not_": [r"\bstale\b"], "evidence": ["gold"]}
        for stratum in sorted(STRATA)
        for number in range(counts.get(stratum, 1))
    ]


def observations(questions, answer="fresh"):
    return [{"id": question["id"], "answer": answer, "ranked_ids": ["gold"]}
            for question in questions]


class PairedTests(unittest.TestCase):
    def test_tied_pairs_and_all_wins(self):
        questions = sample()
        right = observations(questions)
        tied = compare(questions, right, right)
        self.assertEqual((tied["wins"], tied["losses"], tied["ties"]), (0, 0, 11))
        self.assertEqual(tied["mcnemar_p_two_sided"], 1)
        self.assertEqual(tied["g1"]["lower_bound"], 0)
        self.assertTrue(tied["g1"]["pass"])
        self.assertFalse(tied["g2"]["pass"])

        won = compare(questions, observations(questions, "wrong"), right)
        self.assertEqual((won["wins"], won["losses"], won["ties"]), (11, 0, 0))
        self.assertEqual(won["mcnemar_p_two_sided"], 1 / 1024)
        self.assertEqual(won["g1"]["lower_bound"], 1)
        self.assertTrue(won["g1"]["pass"])
        self.assertTrue(won["g2"]["pass"])
        self.assertEqual(mcnemar(3, 1), Fraction(5, 8))

    def test_global_lower_bound_and_stratum_rules(self):
        # A single loss among 400 pairs has a fifth percentile of three
        # losses under Binomial(400, 1/400), so G1 fails only on the stratum.
        questions = sample(**{"known-item": 390})
        before, after = observations(questions), observations(questions)
        next(row for row in after if row["id"] == "aggregate-0")["answer"] = "wrong"
        report = compare(questions, before, after)
        self.assertEqual(report["g1"]["lower_bound"], -3 / 400)
        self.assertEqual(report["g1"]["stratum_deltas"]["aggregate"], -1)
        self.assertFalse(report["g1"]["pass"])

        questions = sample(**{"known-item": 790, "aggregate": 100})
        before, after = observations(questions), observations(questions)
        for row in after:
            if row["id"] in {"aggregate-0", "aggregate-1", "aggregate-2"}:
                row["answer"] = "wrong"
        report = compare(questions, before, after)
        self.assertEqual(report["g1"]["stratum_deltas"]["aggregate"], -0.03)
        self.assertTrue(report["g1"]["pass"])
        self.assertEqual(bootstrap_lower_bound([-1] * 5), -1)

        # One aggregate loss is within the stratum limit at both sizes.
        # Three resampled losses land exactly on the global limit at n=300.
        for known, expected in [(191, True), (190, False)]:
            questions = sample(**{"known-item": known, "aggregate": 100})
            before, after = observations(questions), observations(questions)
            next(row for row in after if row["id"] == "aggregate-0")["answer"] = "wrong"
            report = compare(questions, before, after)
            self.assertEqual(report["g1"]["lower_bound"], -3 / len(questions))
            self.assertIs(report["g1"]["pass"], expected)

    def test_g2_boundary_and_stale_veto(self):
        questions = sample(**{"current": 50, "time-window": 10})
        before, after = observations(questions), observations(questions)
        next(row for row in before if row["id"] == "time-window-0")["answer"] = "wrong"
        next(row for row in after if row["id"] == "current-0")["answer"] = "fresh, not stale"
        report = compare(questions, before, after)
        self.assertEqual((report["wins"], report["losses"]), (1, 1))
        self.assertEqual(report["g2"], {"stale_current_rate": 0.02, "time_window_lift": 0.1, "pass": True})
        next(row for row in after if row["id"] == "current-1")["answer"] = "stale"
        self.assertFalse(compare(questions, before, after)["g2"]["pass"])

    def test_known_item_metric_boundaries(self):
        questions = sample(**{"known-item": 10})
        before, after = observations(questions), observations(questions)
        for row in after:
            if row["id"] in {"known-item-7", "known-item-8", "known-item-9"}:
                rank = 10 if row["id"].endswith("9") else 5
                row["ranked_ids"] = [str(i) for i in range(rank - 1)] + ["gold"]
        report = compare(questions, before, after)["synthetic_known_item_metrics"]["candidate"]
        self.assertEqual(report, {"find_at_5": 0.9, "mrr": 0.75, "meets_thresholds": True})
        next(row for row in after if row["id"] == "known-item-9")["ranked_ids"] = []
        report = compare(questions, before, after)["synthetic_known_item_metrics"]["candidate"]
        self.assertEqual(report, {"find_at_5": 0.9, "mrr": 0.74, "meets_thresholds": False})

    def test_incomplete_or_malformed_observations_are_rejected(self):
        questions = sample()
        rows = observations(questions)
        for invalid, expected in [
            (rows[:-1], "Missing observations"),
            (rows + rows[:1], "Duplicate observation"),
            ([dict(rows[0], id="unknown")] + rows[1:], "Unexpected question"),
            ([dict(rows[0], answer=" ")] + rows[1:], "Missing answer"),
            ([dict(rows[0], skipped=True)] + rows[1:], "Each observation"),
            ([dict(rows[0], ranked_ids=["same", "same"])] + rows[1:], "Invalid ranked"),
            ([dict(rows[0], ranked_ids=[{}])] + rows[1:], "Invalid ranked"),
            ([None] + rows[1:], "Each observation"),
        ]:
            with self.subTest(expected=expected), self.assertRaisesRegex(ValueError, expected):
                compare(questions, rows, invalid)
        with self.assertRaisesRegex(ValueError, "Corpus strata"):
            compare(questions[:-1], rows[:-1], rows[:-1])

    def test_cli_uses_fixed_corpus_and_outputs_only_aggregates(self):
        data = build()
        index = {version["id"]: version["text"] for source in data["sources"]
                 for version in source.get("versions", [source])}
        rows = []
        for question in data["questions"]:
            evidence = " ".join(index[key] for key in question["evidence"])
            answer = " and ".join(re.search(group[0], evidence).group() for group in question["required"])
            rows.append({"id": question["id"], "answer": answer, "ranked_ids": question["evidence"]})
        with tempfile.TemporaryDirectory() as temp:
            baseline = Path(temp) / "baseline.jsonl"
            candidate = Path(temp) / "candidate.jsonl"

            def write(path, results):
                path.write_text("".join(json.dumps(row) + "\n" for row in results), encoding="utf-8")

            write(baseline, [dict(row, answer="private fixture marker") for row in rows])
            write(candidate, rows)
            command = [sys.executable, "-B", str(Path(__file__).with_name("paired.py")),
                       "--baseline", str(baseline), "--candidate", str(candidate)]
            run = subprocess.run(command, capture_output=True, text=True, check=True)
            report = json.loads(run.stdout)
            self.assertEqual(report["scope"], "synthetic Corpus S only")
            self.assertEqual(report["wins"], len(rows))
            self.assertNotIn("private fixture marker", run.stdout + run.stderr)
            self.assertNotIn(rows[0]["id"], run.stdout)
            write(candidate, reversed(rows))
            self.assertEqual(subprocess.check_output(command, text=True), run.stdout)
            candidate.write_text('{"answer":"first","answer":"second"}\n', encoding="utf-8")
            invalid = subprocess.run(command, capture_output=True, text=True)
            self.assertEqual(invalid.returncode, 2)
            self.assertEqual(invalid.stdout, "")
            self.assertIn("Duplicate JSON field", invalid.stderr)
