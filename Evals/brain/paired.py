"""Score paired observations against the checked-in synthetic Corpus S."""
import argparse
from collections import defaultdict
from fractions import Fraction
from hashlib import sha256
import json
from math import comb
from pathlib import Path
import random
import re

from corpus import grade

BOOTSTRAP_SEED = 1123
BOOTSTRAP_DRAWS = 10_000
STRATA = frozenset(
    "known-item current history change multi-hop aggregate disambiguation "
    "time-window link-structure edited-away-text late-added-section".split()
)


def index_observations(rows, questions):
    observations = {}
    for row in rows:
        if not isinstance(row, dict) or set(row) != {"id", "answer", "ranked_ids"}:
            raise ValueError("Each observation needs id, answer and ranked_ids")
        key, answer, ranked = row["id"], row["answer"], row["ranked_ids"]
        if not isinstance(key, str) or key not in questions:
            raise ValueError("Unexpected question ID")
        if key in observations:
            raise ValueError(f"Duplicate observation for {key}")
        if not isinstance(answer, str) or not answer.strip():
            raise ValueError(f"Missing answer for {key}")
        if (not isinstance(ranked, list)
                or not all(isinstance(item, str) and item.strip() for item in ranked)
                or len(set(ranked)) != len(ranked)):
            raise ValueError(f"Invalid ranked IDs for {key}")
        observations[key] = row
    missing = questions.keys() - observations.keys()
    if missing:
        raise ValueError(f"Missing observations for {', '.join(sorted(missing))}")
    return observations


def bootstrap_lower_bound(differences):
    rng = random.Random(BOOTSTRAP_SEED)
    size = len(differences)
    sums = sorted(
        sum(differences[rng.randrange(size)] for _ in range(size))
        for _ in range(BOOTSTRAP_DRAWS)
    )
    # Nearest-rank fifth percentile of paired accuracy differences.
    return Fraction(sums[(BOOTSTRAP_DRAWS + 19) // 20 - 1], size)


def mcnemar(wins, losses):
    discordant = wins + losses
    tails = sum(comb(discordant, i) for i in range(min(wins, losses) + 1))
    return min(Fraction(1), Fraction(2 * tails, 2 ** discordant))


def known_item_metrics(questions, observations):
    ranks = []
    for question in questions:
        relevant = set(question["evidence"])
        ranked = observations[question["id"]]["ranked_ids"]
        ranks.append(next((i for i, key in enumerate(ranked, 1) if key in relevant), None))
    find = Fraction(sum(rank is not None and rank <= 5 for rank in ranks), len(ranks))
    mrr = sum(Fraction(1, rank) for rank in ranks if rank is not None) / Fraction(len(ranks))
    return {
        "find_at_5": float(find),
        "mrr": float(mrr),
        "meets_thresholds": find >= Fraction(9, 10) and mrr >= Fraction(3, 4),
    }


def compare(questions, baseline_rows, candidate_rows):
    indexed = {question["id"]: question for question in questions}
    if len(indexed) != len(questions):
        raise ValueError("Duplicate corpus question ID")
    if {question["stratum"] for question in questions} != STRATA:
        raise ValueError("Corpus strata are incomplete or unexpected")
    baseline = index_observations(baseline_rows, indexed)
    candidate = index_observations(candidate_rows, indexed)
    differences, baseline_correct, candidate_correct = [], 0, 0
    by_stratum = defaultdict(list)
    stale = 0
    for key, question in sorted(indexed.items()):
        before = grade(question, baseline[key]["answer"])
        after = grade(question, candidate[key]["answer"])
        baseline_correct += before
        candidate_correct += after
        delta = int(after) - int(before)
        differences.append(delta)
        stratum = question["stratum"]
        by_stratum[stratum].append(delta)
        if stratum == "current" and any(
            re.search(pattern, candidate[key]["answer"], re.I) for pattern in question["not_"]
        ):
            stale += 1
    deltas = {key: Fraction(sum(values), len(values)) for key, values in by_stratum.items()}
    count = len(differences)
    lower = bootstrap_lower_bound(differences)
    wins, losses = differences.count(1), differences.count(-1)
    stale_rate = Fraction(stale, len(by_stratum["current"]))
    time_lift = deltas["time-window"]
    known = [question for question in questions if question["stratum"] == "known-item"]
    return {
        "scope": "synthetic Corpus S only",
        "pairs": count,
        "baseline_accuracy": baseline_correct / count,
        "candidate_accuracy": candidate_correct / count,
        "wins": wins,
        "losses": losses,
        "ties": count - wins - losses,
        "mcnemar_p_two_sided": float(mcnemar(wins, losses)),
        "g1": {
            "lower_bound": float(lower),
            "stratum_deltas": {key: float(value) for key, value in sorted(deltas.items())},
            "pass": lower >= Fraction(-1, 100) and min(deltas.values()) >= Fraction(-3, 100),
        },
        "g2": {
            "stale_current_rate": float(stale_rate),
            "time_window_lift": float(time_lift),
            "pass": stale_rate <= Fraction(2, 100) and time_lift >= Fraction(1, 10),
        },
        "synthetic_known_item_metrics": {
            "baseline": known_item_metrics(known, baseline),
            "candidate": known_item_metrics(known, candidate),
        },
    }


def unique_object(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError("Duplicate JSON field")
    return result


def read_jsonl(path):
    with path.open(encoding="utf-8") as stream:
        return [json.loads(line, object_pairs_hook=unique_object) for line in stream]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, required=True)
    parser.add_argument("--candidate", type=Path, required=True)
    args = parser.parse_args()
    try:
        corpus = Path(__file__).with_name("S")
        manifest = json.loads((corpus / "manifest.json").read_bytes())
        question_bytes = (corpus / "questions.jsonl").read_bytes()
        digest = sha256(question_bytes).hexdigest()
        if digest != manifest["sha256"]["questions.jsonl"]:
            raise ValueError("Synthetic question digest does not match the manifest")
        questions = [json.loads(line, object_pairs_hook=unique_object) for line in question_bytes.splitlines()]
        report = compare(questions, read_jsonl(args.baseline), read_jsonl(args.candidate))
        report["questions_sha256"] = digest
        report["bootstrap"] = {"seed": BOOTSTRAP_SEED, "draws": BOOTSTRAP_DRAWS}
    except (OSError, ValueError) as error:
        parser.exit(2, f"brain evaluation: {error}\n")
    print(json.dumps(report, indent=2, sort_keys=True))
    return 0 if report["g1"]["pass"] and report["g2"]["pass"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
