from hashlib import sha256
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

import identity
from identity import LINK, MANIFEST, MANIFEST_SHA256, REVIEW, build_manifest, encode, load_manifest, score


def perfect(manifest):
    """One record a person, and one question for each ambiguous name of a meeting."""
    entities, cards, outcomes = {}, {}, []
    for case in manifest["cases"]:
        if case["expected"] == LINK:
            entities[case["person"]] = f"e-{case['person']}"
            outcomes.append(dict(case=case["id"], outcome="linked", entity=entities[case["person"]]))
        else:
            card = f"{case['episode']} {case['surface']}"
            cards.setdefault(card, dict(id=card, state="queued" if len(cards) % 2 else "shown"))
            outcomes.append(dict(case=case["id"], outcome="pending", card=card))
    return dict(version=1, corpus="S", manifest_sha256=MANIFEST_SHA256, policy="deterministic-1", sdk="26.0",
                repairs=0, entities=sorted(entities.values()), cards=list(cards.values()), outcomes=outcomes)


class IdentityTests(unittest.TestCase):
    def setUp(self):
        self.manifest = load_manifest()
        self.run_ = perfect(self.manifest)

    def outcome(self, case):
        return next(row for row in self.run_["outcomes"] if row["case"] == case["id"])

    def links(self):
        """The first linked case of each person."""
        seen = {}
        for case in self.manifest["cases"]:
            if case["expected"] == LINK:
                seen.setdefault(case["person"], case)
        return list(seen.values())

    def test_the_manifest_is_the_frozen_one(self):
        data = MANIFEST.read_bytes()
        self.assertEqual(data, encode(build_manifest()))
        self.assertEqual(sha256(data).hexdigest(), MANIFEST_SHA256)
        # The bars and minimums are the decision, so a change of either shows here and not only in a digest.
        self.assertEqual(self.manifest["bars"], {
            "duplicate_rate_below": "1/20", "wrong_fusion_rate_below": "1/100", "cards_per_hour_at_most": "3",
            "recovery_at_least": "9/10", "mapped_entities_at_least": 200, "hours_at_least": 20})
        strata = {case["stratum"] for case in self.manifest["cases"]}
        self.assertEqual(strata, {"exact", "case-and-space", "diacritics", "confirmed-alias", "asr-variant",
                                  "shared-name", "first-name"})
        names = [person["name"] for person in self.manifest["people"]]
        self.assertEqual(len(names) - len(set(names)), 10)

    def test_a_correct_run_passes_with_every_count_reported(self):
        report = score(self.manifest, self.run_)
        self.assertTrue(report["pass"], report)
        self.assertGreaterEqual(report["mapped_entities"], 200)
        self.assertEqual((report["duplicates"], report["wrong_fusions"], report["missed"]), (0, 0, 0))
        self.assertEqual((report["coverage"], report["hours"], report["unmapped_entities"]), (1, 30, 0))
        self.assertEqual(report["recovery"], {LINK: 1, REVIEW: 1})
        self.assertEqual(report["linked"] + report["pending"], len(self.manifest["cases"]))

    def test_duplicates_fail_at_five_percent(self):
        people = self.links()
        mapped = len(people)
        # d extra records make (mapped + d) mapped entities, so the rate is d / (mapped + d).
        limit = next(d for d in range(mapped) if 20 * d >= mapped + d)
        twice = [person for person in people
                 if sum(c["person"] == person["person"] and c["expected"] == LINK for c in self.manifest["cases"]) > 1]
        self.assertGreater(len(twice), limit)
        for count, passes in [(limit - 1, True), (limit, False)]:
            self.run_ = perfect(self.manifest)
            for case in twice[:count]:
                self.run_["entities"].append(f"copy-{case['person']}")
                self.outcome(case)["entity"] = f"copy-{case['person']}"
            report = score(self.manifest, self.run_)
            self.assertEqual(report["duplicates"], count)
            self.assertIs(report["gates"]["duplicates"], passes)
            self.assertIs(report["pass"], passes)

    def test_wrong_fusions_fail_at_one_percent(self):
        people = self.links()
        self.assertGreater(len(people), 200)
        for count, passes in [(2, True), (3, False)]:
            self.run_ = perfect(self.manifest)
            for left, right in zip(people[:count], people[-count:]):
                self.outcome(right)["entity"] = f"e-{left['person']}"
            report = score(self.manifest, self.run_)
            self.assertEqual(report["wrong_fusions"], count)
            self.assertIs(report["gates"]["wrong_fusions"], passes)

    def test_queued_cards_count_like_shown_ones(self):
        hours = 30
        for total, passes in [(3 * hours, True), (3 * hours + 1, False)]:
            self.run_ = perfect(self.manifest)
            extra = total - len(self.run_["cards"])
            self.assertGreater(extra, 0)
            self.run_["cards"] += [dict(id=f"extra-{i}", state="queued") for i in range(extra)]
            report = score(self.manifest, self.run_)
            self.assertEqual(report["cards"], total)
            self.assertIs(report["gates"]["cards"], passes)
            self.assertIs(report["pass"], passes)

    def test_an_empty_resolver_and_an_empty_inbox_fail(self):
        empty = dict(self.run_, entities=[], cards=[],
                     outcomes=[dict(case=case["id"], outcome="missed") for case in self.manifest["cases"]])
        report = score(self.manifest, empty)
        # No record and no question makes no mistake. It must still not pass.
        self.assertEqual((report["duplicates"], report["wrong_fusions"], report["cards"]), (0, 0, 0))
        self.assertIsNone(report["duplicate_rate"])
        self.assertFalse(report["pass"])
        for gate in ("mapped_entities", "duplicates", "wrong_fusions", "recovery_link", "recovery_review"):
            self.assertFalse(report["gates"][gate], gate)

        # Links everything that is clear and asks nothing: most of the names are right, and it fails.
        self.run_["outcomes"] = [
            row if row["outcome"] == "linked" else dict(case=row["case"], outcome="missed")
            for row in self.run_["outcomes"]]
        self.run_["cards"] = []
        report = score(self.manifest, self.run_)
        self.assertEqual([gate for gate, ok in report["gates"].items() if not ok], ["recovery_review"])
        self.assertFalse(report["pass"])

    def test_a_guess_at_an_ambiguous_name_is_not_recovery(self):
        for case in self.manifest["cases"]:
            if case["expected"] == REVIEW and case["stratum"] == "asr-variant":
                row = self.outcome(case)
                row.clear()
                row.update(case=case["id"], outcome="linked", entity=f"e-{case['person']}")
        report = score(self.manifest, self.run_)
        self.assertEqual(report["wrong_fusions"], 0)
        self.assertFalse(report["gates"]["recovery_review"])

    def test_too_few_mapped_people_or_hours_fail(self):
        people = self.links()
        for count, passes in [(len(people) - 200, True), (len(people) - 199, False)]:
            self.run_ = perfect(self.manifest)
            gone = {case["person"] for case in people[:count]}
            for case in self.manifest["cases"]:
                if case["person"] in gone and case["expected"] == LINK:
                    row = self.outcome(case)
                    row.clear()
                    row.update(case=case["id"], outcome="missed")
            report = score(self.manifest, self.run_)
            self.assertEqual(report["mapped_entities"], len(people) - count)
            self.assertEqual(report["unmapped_entities"], count)
            self.assertIs(report["gates"]["mapped_entities"], passes)
        short = json.loads(json.dumps(self.manifest))
        for episode in short["episodes"]:
            episode["minutes"] = 29
        self.assertFalse(score(short, perfect(short))["gates"]["hours"])

    def test_recovery_boundary(self):
        clear = [case for case in self.manifest["cases"] if case["expected"] == LINK]
        limit = len(clear) // 10
        for count, passes in [(limit, True), (limit + 1, False)]:
            self.run_ = perfect(self.manifest)
            for case in clear[-count:]:
                row = self.outcome(case)
                row.clear()
                row.update(case=case["id"], outcome="missed")
            self.assertIs(score(self.manifest, self.run_)["gates"]["recovery_link"], passes)

    def test_invalid_runs_are_refused(self):
        def changed(**fields):
            return dict(perfect(self.manifest), **fields)

        first = self.run_["outcomes"][0]
        linked = next(row for row in self.run_["outcomes"] if row["outcome"] == "linked")
        rest = self.run_["outcomes"][1:]
        bad = {
            "repaired after the run": changed(repairs=1),
            "repairs hidden as a flag": changed(repairs=False),
            "private corpus": changed(corpus="R"),
            "other manifest": changed(manifest_sha256="0" * 64),
            "no policy": changed(policy=" "),
            "extra field": dict(self.run_, note="x"),
            "missing outcome": changed(outcomes=rest),
            "duplicate outcome": changed(outcomes=self.run_["outcomes"] + [first]),
            "unknown case": changed(outcomes=rest + [dict(first, case="c9999")]),
            "unknown entity": changed(outcomes=[dict(row, entity="nobody") if row is linked else row
                                                for row in self.run_["outcomes"]]),
            "pending without a card": changed(cards=[]),
            "duplicate card": changed(cards=self.run_["cards"] + self.run_["cards"][:1]),
            "card state": changed(cards=[dict(card, state="hidden") for card in self.run_["cards"]]),
            "duplicate entity": changed(entities=self.run_["entities"] + self.run_["entities"][:1]),
            "half an outcome": changed(outcomes=rest + [dict(case=first["case"], outcome="linked")]),
        }
        for name, run in bad.items():
            with self.subTest(name), self.assertRaises(ValueError):
                score(self.manifest, run)

    def test_the_command_reads_only_a_run_over_the_checked_in_manifest(self):
        def call(run):
            with tempfile.TemporaryDirectory() as folder:
                path = Path(folder) / "run.json"
                path.write_text(run if isinstance(run, str) else json.dumps(run), encoding="utf-8")
                return subprocess.run(
                    [sys.executable, "-B", str(Path(identity.__file__)), "--run", str(path)],
                    capture_output=True, text=True, check=False)

        done = call(self.run_)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertTrue(json.loads(done.stdout)["pass"])
        self.assertEqual(call(dict(self.run_, corpus="R")).returncode, 2)
        self.assertEqual(call('{"version": 1, "version": 1}').returncode, 2)
        self.assertEqual(call("[]").returncode, 2)
        failed = dict(self.run_, cards=self.run_["cards"] + [dict(id=f"x{i}", state="queued") for i in range(40)])
        self.assertEqual(call(failed).returncode, 1)
        # There is no option that could name another manifest or an owner's library.
        for option in ("--manifest", "--corpus", "--store"):
            with self.assertRaises(SystemExit) as stop, _quiet():
                identity.main([option, "x", "--run", "y"])
            self.assertEqual(stop.exception.code, 2)


class _quiet:
    def __enter__(self):
        self.kept, sys.stderr = sys.stderr, io.StringIO()

    def __exit__(self, *_):
        sys.stderr = self.kept


if __name__ == "__main__":
    unittest.main()
