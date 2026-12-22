"""Score identity resolution (gate G5) against the checked-in synthetic manifest."""
import argparse
from collections import defaultdict
from fractions import Fraction
from hashlib import sha256
import json
from pathlib import Path
import random

from paired import unique_object

MANIFEST = Path(__file__).with_name("identity-manifest-v1.json")
# Pinned here and in the test, so a changed manifest is a new version and not a new result.
MANIFEST_SHA256 = "f94948a8140acf6745520cca4b87e8191880c19a81d4468e6ba147baf19a8b22"
SEED = 1847
PEOPLE = 240
EPISODES = 40
EPISODE_MINUTES = 45
LINK, REVIEW = "link", "review"
# add-knowledge-graph O2c. Changing a bar means a new manifest version and a new score.
BARS = {
    "duplicate_rate_below": "1/20",
    "wrong_fusion_rate_below": "1/100",
    "cards_per_hour_at_most": "3",
    "recovery_at_least": "9/10",
    "mapped_entities_at_least": 200,
    "hours_at_least": 20,
}
OUTCOMES = {"linked": {"case", "outcome", "entity"}, "pending": {"case", "outcome", "card"},
            "missed": {"case", "outcome"}}
FIRST = ("Jon", "Cameron")
ONSET = "Bar Cal Dun Fen Gar Hol Kel Lam Mar Mor Nor Pel Ros Sel Tor Wil".split()
CODA = "bray combe dale field ford gate ham land ley more ridge stead ton wick wood".split()


def build_manifest():
    """240 people, 40 meetings of 45 minutes. A name is a label only: nobody here exists."""
    rng = random.Random(SEED)
    surnames = [onset + coda for onset in ONSET for coda in CODA]
    rng.shuffle(surnames)
    people = [dict(id=f"p{i:03}", name=f"{FIRST[i % 2]} {surnames[i]}", aliases=[]) for i in range(PEOPLE)]
    # Two different people share a name in the last ten pairs.
    for i in range(PEOPLE - 20, PEOPLE - 10):
        people[i + 10]["name"] = people[i]["name"]
    episodes = [dict(id=f"m{i:02}", minutes=EPISODE_MINUTES,
                     series=f"s{i % 8}", attendees=[f"p{(i * 6 + k) % PEOPLE:03}" for k in range(10)])
                for i in range(EPISODES)]
    cases = []

    def case(episode, person, surface, stratum, expected=LINK):
        cases.append(dict(id=f"c{len(cases):04}", episode=episode["id"], person=person["id"], surface=surface,
                          stratum=stratum, expected=expected))

    shared = {person["name"] for person in people[PEOPLE - 20:]}
    by_id = {person["id"]: person for person in people}
    for index, episode in enumerate(episodes):
        for place, key in enumerate(episode["attendees"]):
            person = by_id[key]
            first, last = person["name"].split()
            if person["name"] in shared:
                # Both people fit, so the only right answer is a question.
                case(episode, person, person["name"], "shared-name", REVIEW)
                continue
            case(episode, person, person["name"], "exact")
            if place == 0:
                case(episode, person, f"{first.upper()}  {last}", "case-and-space")
            elif place == 1:
                case(episode, person, person["name"].replace("o", "\u00f6", 1), "diacritics")
            elif place == 2:
                # Heard wrong: two letters change places. A guess here is how two people become one.
                case(episode, person, f"{first} {last[:-2]}{last[-1]}{last[-2]}", "asr-variant", REVIEW)
            elif place == 3:
                # The run confirms the names listed with a person before it reads anything.
                person["aliases"] = [f"{first[0]}. {last}"]
                case(episode, person, person["aliases"][0], "confirmed-alias")
            elif place == 4 and index % 4 == 0:
                # Several attendees have this first name.
                case(episode, person, first, "first-name", REVIEW)
    return dict(version=1, corpus="S", seed=SEED, bars=BARS, people=people, episodes=episodes, cases=cases)


def encode(manifest):
    def rows(name):
        body = ",\n".join("  " + json.dumps(row, sort_keys=True) for row in manifest[name])
        return f' "{name}": [\n{body}\n ]'

    head = ",\n".join(f' "{key}": {json.dumps(manifest[key], sort_keys=True)}'
                      for key in ("version", "corpus", "seed", "bars"))
    return ("{\n" + head + ",\n" + ",\n".join(rows(name) for name in ("people", "episodes", "cases")) + "\n}\n").encode()


def load_manifest():
    data = MANIFEST.read_bytes()
    if sha256(data).hexdigest() != MANIFEST_SHA256:
        raise ValueError("Identity manifest digest does not match")
    return json.loads(data, object_pairs_hook=unique_object)


def check_run(manifest, run):
    fields = {"version", "corpus", "manifest_sha256", "policy", "sdk", "repairs", "entities", "cards", "outcomes"}
    if not isinstance(run, dict) or set(run) != fields:
        raise ValueError("The run needs exactly " + ", ".join(sorted(fields)))
    if run["version"] != 1 or run["corpus"] != "S":
        raise ValueError("Only a run over the synthetic corpus can be scored here")
    if run["manifest_sha256"] != MANIFEST_SHA256:
        raise ValueError("The run is for another manifest")
    if not all(isinstance(run[key], str) and run[key].strip() for key in ("policy", "sdk")):
        raise ValueError("The run needs its policy and SDK version")
    # The automatic path only: an identity fixed by hand after the run is not the resolver's.
    if type(run["repairs"]) is not int or run["repairs"] != 0:
        raise ValueError("A run with repairs cannot be scored")
    entities, cards = run["entities"], {}
    if (not isinstance(entities, list) or not all(isinstance(key, str) and key for key in entities)
            or len(set(entities)) != len(entities)):
        raise ValueError("Entities must be unique identifiers")
    for card in run["cards"]:
        if not isinstance(card, dict) or set(card) != {"id", "state"} or card["state"] not in ("shown", "queued"):
            raise ValueError("Each card needs an id and shown or queued")
        if not isinstance(card["id"], str) or card["id"] in cards:
            raise ValueError("Duplicate card")
        cards[card["id"]] = card
    known, outcomes = {case["id"] for case in manifest["cases"]}, {}
    for row in run["outcomes"]:
        if not isinstance(row, dict) or set(row) != OUTCOMES.get(row.get("outcome")):
            raise ValueError("Each outcome is linked with an entity, pending with a card, or missed")
        if row["case"] not in known:
            raise ValueError("Unexpected case")
        if row["case"] in outcomes:
            raise ValueError(f"Duplicate outcome for {row['case']}")
        if row["outcome"] == "linked" and row["entity"] not in set(entities):
            raise ValueError(f"Unknown entity for {row['case']}")
        if row["outcome"] == "pending" and row["card"] not in cards:
            raise ValueError(f"Unknown card for {row['case']}")
        outcomes[row["case"]] = row
    if known - outcomes.keys():
        raise ValueError(f"Missing outcomes for {len(known - outcomes.keys())} cases")
    return entities, cards, outcomes


def score(manifest, run):
    """Every rate is exact. A denominator below its minimum fails its gate instead of flattering it."""
    entities, cards, outcomes = check_run(manifest, run)
    bars = manifest["bars"]
    people = defaultdict(set)
    for case in manifest["cases"]:
        row = outcomes[case["id"]]
        if row["outcome"] == "linked":
            people[row["entity"]].add(case["person"])
    spread = defaultdict(int)
    for found in people.values():
        for person in found:
            spread[person] += 1
    mapped = len(people)
    duplicates = sum(count - 1 for count in spread.values())
    fusions = sum(len(found) > 1 for found in people.values())
    hours = Fraction(sum(episode["minutes"] for episode in manifest["episodes"]), 60)
    rate = Fraction(len(cards)) / hours

    totals, right, tally = defaultdict(int), defaultdict(int), defaultdict(int)
    for case in manifest["cases"]:
        row = outcomes[case["id"]]
        tally[row["outcome"]] += 1
        totals[case["expected"]] += 1
        if case["expected"] == LINK:
            # An entity that two people were fused into is nobody's correct record.
            right[LINK] += row["outcome"] == "linked" and people[row["entity"]] == {case["person"]}
        else:
            right[REVIEW] += row["outcome"] == "pending"
    recovery = {kind: Fraction(right[kind], totals[kind]) for kind in (LINK, REVIEW)}
    gates = {
        "mapped_entities": mapped >= bars["mapped_entities_at_least"],
        "hours": hours >= bars["hours_at_least"],
        "duplicates": mapped > 0 and Fraction(duplicates, mapped) < Fraction(bars["duplicate_rate_below"]),
        "wrong_fusions": mapped > 0 and Fraction(fusions, mapped) < Fraction(bars["wrong_fusion_rate_below"]),
        "cards": rate <= Fraction(bars["cards_per_hour_at_most"]),
        # Apart, so a resolver that asks about nothing cannot hide behind the names it links.
        "recovery_link": recovery[LINK] >= Fraction(bars["recovery_at_least"]),
        "recovery_review": recovery[REVIEW] >= Fraction(bars["recovery_at_least"]),
    }
    return {
        "scope": "synthetic Corpus S only",
        "policy": run["policy"],
        "sdk": run["sdk"],
        "mapped_entities": mapped,
        "unmapped_entities": len(set(entities) - people.keys()),
        "duplicates": duplicates,
        "duplicate_rate": float(Fraction(duplicates, mapped)) if mapped else None,
        "wrong_fusions": fusions,
        "wrong_fusion_rate": float(Fraction(fusions, mapped)) if mapped else None,
        "hours": float(hours),
        "cards": len(cards),
        "queued_cards": sum(card["state"] == "queued" for card in cards.values()),
        "cards_per_hour": float(rate),
        "linked": tally["linked"],
        "pending": tally["pending"],
        "missed": tally["missed"],
        "coverage": float(Fraction(tally["linked"] + tally["pending"], len(outcomes))),
        "recovery": {kind: float(value) for kind, value in recovery.items()},
        "gates": gates,
        "pass": all(gates.values()),
    }


def main(arguments=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run", type=Path, required=True, help="one JSON file of synthetic resolver outcomes")
    options = parser.parse_args(arguments)
    try:
        run = json.loads(options.run.read_bytes(), object_pairs_hook=unique_object)
        report = score(load_manifest(), run)
        report["manifest_sha256"] = MANIFEST_SHA256
    except (OSError, ValueError, TypeError) as error:
        parser.exit(2, f"identity evaluation: {error}\n")
    print(json.dumps(report, indent=2, sort_keys=True))
    return 0 if report["pass"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
