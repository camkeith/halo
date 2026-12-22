"""The 1,000-term dictionary of the recall benchmark (add-dictionary-recall-bench design.md D1 to D3).

usage:
  dictionary.py draw [--split dev]   writes Evals/personalization/dictionary-<split>.json (indexes only)
  dictionary.py build [--split dev]  writes build/eval/earnings22-<split>/dictionary.json (the terms, gitignored)
  dictionary.py selftest             offline checks, run by make bench-check

Standard library only, no network. `draw` runs once per split on a Mac that has run
`make personalization-eval-data`, and its result is committed as indexes into two pools that the prepared
`cases.json` rebuilds, so no name, transcript or audio is ever committed. `build` resolves those indexes back
into the 1,000 terms both stages of the harness read, and refuses a `cases.json` that no longer rebuilds the
same pools (the committed digest).

The dictionary holds every name of the split's keyword lists (100 on the dev split, so every clip's own call
keywords are in it) and, after them, drawn two-word terms until it holds exactly 1,000, because the split has
no more real names to draw. A drawn term joins two words of two different names, never folds to a name or to
another drawn term, and never appears in a clip's reference text. The published figures name both counts.
"""

import argparse
import hashlib
import json
import os
import random
import sys
import unicodedata

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
DATASET = "argmaxinc/contextual-earnings22"
REVISION = "59d7f94771cc197984d8038e494c83abeff87282"
PROTOCOL = "dictionary-recall-1000"
SIZE = 1_000
SEED = 0
# TermFold's spellings for the Latin letters that decomposition leaves whole (HaloCore/TermFold.swift).
SPELLED = {"\u00df": "ss", "\u00e6": "ae", "\u00f8": "o", "\u0142": "l", "\u0111": "d", "\u00fe": "th"}


def fold(text):
    """Mirrors `TermFold.match`: letters and digits of the Latin script, lowercased, everything else dropped."""
    folded = []
    for char in unicodedata.normalize("NFKD", text.lower()):
        if unicodedata.category(char) in ("Mn", "Mc", "Me"):
            continue
        if "a" <= char <= "z" or "0" <= char <= "9":
            folded.append(char)
        elif char in SPELLED:
            folded.append(SPELLED[char])
        elif char.isalpha():
            return ""
    return "".join(folded)


def words(text):
    """A reference's words as folds: runs of letters and digits, as the Swift scorer splits them."""
    parts, current = [], []
    for char in text:
        if char.isalnum():
            current.append(char)
        elif current:
            parts.append("".join(current))
            current = []
    if current:
        parts.append("".join(current))
    return [fold(part) for part in parts]


def pools(cases):
    """The name pool (every name of the keyword lists, first appearance first) and its word pool (sorted)."""
    names, seen = [], set()
    for case in sorted(cases, key=lambda case: case["id"]):
        for name in case["keywords"]:
            key = fold(name)
            if key and key not in seen:
                seen.add(key)
                names.append(name)
    pool = sorted({word for name in names for word in name.split()})
    return names, pool


def digest(terms):
    return hashlib.sha256("\n".join(terms).encode("utf-8")).hexdigest()


def spell(entry, names, pool):
    """The term an index entry names: one name index, or two word indexes joined by a space."""
    if len(entry) == 1:
        return names[entry[0]]
    return " ".join(pool[index] for index in entry)


def draw(cases):
    """The committed index list: every name, then drawn two-word terms, shuffled with random.Random(0)."""
    names, pool = pools(cases)
    if len(names) > SIZE:
        raise SystemExit(f"error: the split has {len(names)} names, more than the {SIZE}-term dictionary")
    owner = {word: fold(name) for name in names for word in name.split()}
    said = {tuple(words(case["text"])[at:at + 2]) for case in cases for at in range(len(words(case["text"])))}
    taken = {fold(name) for name in names}
    entries = [[index] for index in range(len(names))]
    rng = random.Random(SEED)
    while len(entries) < SIZE:
        first, second = rng.randrange(len(pool)), rng.randrange(len(pool))
        if first == second or owner[pool[first]] == owner[pool[second]]:
            continue
        term = (fold(pool[first]), fold(pool[second]))
        if "".join(term) in taken or term in said:
            continue
        taken.add("".join(term))
        entries.append([first, second])
    rng.shuffle(entries)
    terms = [spell(entry, names, pool) for entry in entries]
    return {
        "protocol": PROTOCOL,
        "dataset": DATASET,
        "revision": REVISION,
        "seed": SEED,
        "size": SIZE,
        "clips": len(cases),
        "names": len(names),
        "drawn": SIZE - len(names),
        "words": len(pool),
        "digest": digest(terms),
        "terms": entries,
    }


def resolve(drawing, cases):
    """The drawing's 1,000 terms, with the kind of each; raises when `cases.json` rebuilds other pools."""
    names, pool = pools(cases)
    if len(names) != drawing["names"] or len(pool) != drawing["words"] or len(cases) != drawing["clips"]:
        raise SystemExit(
            f"error: the prepared clips give {len(cases)} clips, {len(names)} names and {len(pool)} words; "
            f"the drawing was made from {drawing['clips']}, {drawing['names']} and {drawing['words']}")
    terms = [spell(entry, names, pool) for entry in drawing["terms"]]
    kinds = "".join("n" if len(entry) == 1 else "d" for entry in drawing["terms"])
    if digest(terms) != drawing["digest"]:
        raise SystemExit("error: the prepared clips no longer rebuild the drawn dictionary (digest mismatch)")
    return terms, kinds


def write_json(path, document, terms_key="terms"):
    """One line per term, so a regenerated drawing has a readable diff."""
    lines = [f"  {json.dumps(key)}: {json.dumps(value, ensure_ascii=False)}"
             for key, value in document.items() if key != terms_key]
    body = ",\n".join(f"    {json.dumps(term, ensure_ascii=False)}" for term in document[terms_key])
    lines.append(f"  {json.dumps(terms_key)}: [\n{body}\n  ]")
    with open(path, "w", encoding="utf-8") as handle:
        handle.write("{\n" + ",\n".join(lines) + "\n}\n")


def committed(split):
    return os.path.join(HERE, f"dictionary-{split}.json")


def prepared(split):
    return os.path.join(ROOT, "build", "eval", f"earnings22-{split}")


def read_cases(split):
    path = os.path.join(prepared(split), "cases.json")
    if not os.path.exists(path):
        raise SystemExit(f"error: {path} is missing; run make personalization-eval-data first")
    with open(path, encoding="utf-8") as handle:
        return json.load(handle)


def cmd_draw(args):
    drawing = draw(read_cases(args.split))
    write_json(committed(args.split), drawing)
    print(f"wrote {os.path.relpath(committed(args.split), ROOT)}: {drawing['names']} names and "
          f"{drawing['drawn']} drawn terms from {drawing['words']} words")
    return 0


def cmd_build(args):
    path = committed(args.split)
    if not os.path.exists(path):
        print(f"no committed dictionary for the {args.split} split; the 1,000-term rows are skipped")
        return 0
    with open(path, encoding="utf-8") as handle:
        drawing = json.load(handle)
    terms, kinds = resolve(drawing, read_cases(args.split))
    out = os.path.join(prepared(args.split), "dictionary.json")
    document = {key: drawing[key] for key in ("protocol", "dataset", "revision", "seed", "size", "clips", "names",
                                             "drawn", "words", "digest")}
    document["kinds"] = kinds
    document["terms"] = terms
    write_json(out, document)
    print(f"wrote {os.path.relpath(out, ROOT)}: {len(terms)} terms")
    return 0


# Selftest (make bench-check) --------------------------------------------------------------------------------------

def fixture(clips=100, per_call=20):
    """Invented clips in the shape of cases.json: ten calls, each with its own keyword list."""
    cases = []
    for index in range(clips):
        call = f"call{index % 10}"
        keywords = [f"Name{index % 10}{at:02d}" for at in range(per_call)]
        cases.append({"id": index, "call": call, "keywords": keywords,
                      "dictionary": keywords[:1], "text": f"{keywords[0]} said hello on clip {index}."})
    return cases


def selftest():
    failures = []

    def check(name, ok, detail=""):
        if not ok:
            failures.append(f"{name}{': ' + detail if detail else ''}")

    cases = fixture()
    drawing = draw(cases)
    terms, kinds = resolve(drawing, cases)
    check("the dictionary holds exactly 1,000 terms", len(terms) == SIZE, str(len(terms)))
    check("the drawing counts its parts", drawing["names"] + drawing["drawn"] == SIZE
          and drawing["names"] == 200 and kinds.count("n") == 200, str(drawing["names"]))
    folds = [fold(term) for term in terms]
    check("no term repeats", len(set(folds)) == SIZE, f"{SIZE - len(set(folds))} repeats")
    for case in cases:
        missing = [name for name in case["keywords"] if fold(name) not in set(folds)]
        check(f"clip {case['id']} has every call keyword", not missing, ", ".join(missing[:3]))
    drawn = {term for term, kind in zip(terms, kinds) if kind == "d"}
    check("every drawn term joins two words", all(len(term.split()) == 2 for term in drawn))
    check("a drawn term never folds to a name",
          not {fold(term) for term in drawn} & {fold(name) for name in pools(cases)[0]})
    said = {tuple(words(case["text"])[at:at + 2]) for case in cases for at in range(len(words(case["text"])))}
    check("a drawn term is in no reference", not any(tuple(words(term)) in said for term in drawn))
    check("the draw is the same twice", draw(cases)["terms"] == drawing["terms"])
    check("the stored order is shuffled", kinds[:50].count("n") < 40, kinds[:50])

    # Two-word names, and references that say many pairs of their words: the two guards a fixture of one-word names
    # never reaches.
    wordy = [f"First{at:02d} Last{at:02d}" for at in range(30)]
    spoken = [word for name in wordy for word in name.split()]
    chatter = random.Random(1)
    paired = [{"id": index, "call": "call", "keywords": wordy, "dictionary": wordy[:1],
               "text": " ".join(chatter.choice(spoken) for _ in range(60))} for index in range(50)]
    terms, kinds = resolve(draw(paired), paired)
    drawn = [term for term, kind in zip(terms, kinds) if kind == "d"]
    said = {tuple(words(case["text"])[at:at + 2]) for case in paired for at in range(len(words(case["text"])))}
    heard = [term for term in drawn if tuple(words(term)) in said]
    check("a drawn term is never a pair someone said", not heard, ", ".join(heard[:3]))
    owned = [term for term in drawn if any(set(term.split()) <= set(name.split()) for name in wordy)]
    check("a drawn term never joins the words of one name", not owned, ", ".join(owned[:3]))

    # A split whose clips changed must not resolve against the committed indexes.
    changed = [dict(case) for case in cases]
    changed[0] = dict(changed[0], keywords=changed[0]["keywords"] + ["Extra"])
    check("a changed split is refused", refused(drawing, changed))
    moved = [dict(case) for case in cases]
    moved[0] = dict(moved[0], keywords=list(reversed(moved[0]["keywords"])))
    check("a reordered keyword list is refused", refused(drawing, moved))

    # A split with more names than the dictionary holds.
    try:
        draw(fixture(clips=100, per_call=120))
    except SystemExit as error:
        check("too many names are refused", "more than" in str(error), str(error))
    else:
        check("too many names are refused", False)

    # The committed dev drawing, when this checkout has it.
    for split in ("dev",):
        path = committed(split)
        if not os.path.exists(path):
            continue
        with open(path, encoding="utf-8") as handle:
            stored = json.load(handle)
        check(f"the committed {split} drawing is whole", len(stored["terms"]) == SIZE
              and stored["protocol"] == PROTOCOL and stored["revision"] == REVISION
              and stored["size"] == SIZE and stored["seed"] == SEED
              and stored["names"] + stored["drawn"] == SIZE, str(len(stored["terms"])))
        check(f"the committed {split} drawing holds no text",
              all(isinstance(index, int) for entry in stored["terms"] for index in entry)
              and all(len(entry) in (1, 2) for entry in stored["terms"]))
        named = sorted(entry[0] for entry in stored["terms"] if len(entry) == 1)
        check(f"the committed {split} drawing holds every name once", named == list(range(stored["names"])))
        pairs = [tuple(entry) for entry in stored["terms"] if len(entry) == 2]
        check(f"the committed {split} drawing's pairs are distinct and in range",
              len(set(pairs)) == len(pairs)
              and all(a != b and 0 <= a < stored["words"] and 0 <= b < stored["words"] for a, b in pairs))

    for failure in failures:
        print(f"error: {failure}", file=sys.stderr)
    print(f"{'ok' if not failures else 'failed'} dictionary-check")
    return 1 if failures else 0


def refused(drawing, cases):
    try:
        resolve(drawing, cases)
    except SystemExit:
        return True
    return False


def main(argv):
    parser = argparse.ArgumentParser(prog="dictionary.py", description=__doc__.splitlines()[0])
    sub = parser.add_subparsers(dest="command", required=True)
    for name in ("draw", "build"):
        command = sub.add_parser(name)
        command.add_argument("--split", default=os.environ.get("HALO_EARNINGS_SPLIT", "dev"))
    sub.add_parser("selftest")
    args = parser.parse_args(argv)
    commands = {"draw": cmd_draw, "build": cmd_build, "selftest": lambda _: selftest()}
    return commands[args.command](args)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
