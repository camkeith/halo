import hashlib
import json
import re
import tempfile
import unittest
from collections import Counter
from pathlib import Path

from corpus import build, generate, grade, day, PEOPLE, ORGS, PROJECTS


class CorpusTests(unittest.TestCase):
    def test_reproduction(self):
        with tempfile.TemporaryDirectory() as root:
            fixture = Path(__file__).parent / "S"
            for run in ("a", "b"):
                out = Path(root) / run
                generate(out)
                manifest = json.loads((out / "manifest.json").read_bytes())
                for name, digest in manifest["sha256"].items():
                    self.assertEqual(hashlib.sha256((out / name).read_bytes()).hexdigest(), digest)
                for path in fixture.iterdir():
                    self.assertEqual(path.read_bytes(), (out / path.name).read_bytes())

    def test_inventory(self):
        data = build()
        self.assertEqual([len(set(items)) for items in (PEOPLE, ORGS, PROJECTS)], [19, 6, 7])
        rows = data["sources"]
        self.assertEqual(Counter(r["kind"] for r in rows),
                         dict(meeting=48, note=14, dictation=32, vault=60))
        dates = [r["date"] for r in rows if r["kind"] != "vault"]
        self.assertEqual((min(dates), max(dates)), (day(0), day(39)))
        series = Counter(r["series"] for r in rows if "series" in r)
        self.assertEqual(len(series), 7)
        self.assertGreater(min(series.values()), 1)
        titles = {r["title"] for r in rows if "title" in r}
        self.assertEqual(len(titles), 60)
        for row in rows:
            if "versions" in row:
                old, new = row["versions"]
                self.assertLess(old["date"], new["date"])
                self.assertNotIn("## Review", old["text"])
                self.assertIn("## Review", new["text"])
                self.assertIn(new["text"].split("[[")[1].split("]]")[0], titles)
        facts = data["facts"]
        self.assertEqual(len(facts), 26)
        for old, new in zip(facts[::2], facts[1::2]):
            self.assertEqual(old["subject"], new["subject"])
            self.assertEqual(old["end"], new["start"])
            self.assertNotEqual(old["lead"], new["lead"])

    def test_answers(self):
        data = build()
        spans = [v for r in data["sources"] for v in r.get("versions", [r])]
        index = {v["id"]: v["text"] for v in spans}
        self.assertEqual(len(index), len(spans))
        questions = data["questions"]
        self.assertGreaterEqual(len(questions), 150)
        for field in ("id", "prompt"):
            self.assertEqual(len({q[field] for q in questions}), len(questions))
        self.assertEqual({q["stratum"] for q in questions}, set(
            "known-item current history change multi-hop aggregate disambiguation "
            "time-window link-structure edited-away-text late-added-section".split()))
        for q in questions:
            text = " ".join(index[key] for key in q["evidence"])
            answers = [re.search(group[0], text).group() for group in q["required"]]
            answer = " and ".join(answers)
            self.assertTrue(grade(q, answer.upper()), q)
            self.assertFalse(grade(q, answers[0][:-1]), q)
            if len(answers) > 1:
                self.assertFalse(grade(q, answers[0]), q)
            for stale in q["not_"]:
                self.assertFalse(grade(q, answer + " or " + re.search(stale, " ".join(index.values())).group()))

    def test_change_checks_the_requested_order(self):
        data = build()
        change = next(q for q in data["questions"] if q["id"] == "change-0")
        outgoing, incoming = [fact["lead"] for fact in data["facts"][:2]]
        self.assertTrue(grade(change, f"Outgoing: {outgoing}\nIncoming: {incoming}"))
        self.assertFalse(grade(change, f"Outgoing: {incoming}\nIncoming: {outgoing}"))
