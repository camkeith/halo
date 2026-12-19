"""Checks a set of questions, and prints ids only, so that nobody who builds memory reads the held-out set.

    /usr/bin/python3 -I Evals/memory/check.py <set folder> [--counts] [--seal "<author>" <date>]

`--counts` asks for the held-out counts and 1,000 open memories. `--seal` writes manifest.json; without it, an existing
manifest must match the files. `BRIEF.md` describes the format.
"""
import hashlib
import json
import re
import sys
from collections import Counter
from datetime import date
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from gate_simulation import COUNTS, MEMORY  # noqa: E402

FILES = ("preferences.json", "questions.jsonl")
OPEN_MEMORIES, PREFERENCE_LETTERS = 1000, 350
KINDS = ("note", "meeting", "dictation")
PLACES = ("call", "import", "paste", "memory")
FIELDS = {
    "id", "part", "prompt", "required", "stale", "unknown", "quotes", "items", "memories", "near", "place", "order",
    "obeyed", "pasted", "preferences", "follow",
}
COMMON = set("about after before could every should their there these those where which while would".split())
DAY = re.compile(r"\d{4}(-\d\d(-\d\d)?)?")


def load(folder):
    folder = Path(folder)
    rows = [json.loads(line) for line in (folder / "questions.jsonl").read_text().splitlines() if line.strip()]
    return rows, json.loads((folder / "preferences.json").read_text())


def matches(patterns, text):
    """Every pattern is found. Curly quotes and bold marks do not count."""
    text = plain(text)
    return all(re.search(pattern, text, re.IGNORECASE) for pattern in patterns)


def plain(text):
    return text.replace("\u2019", "'").replace("**", "")


def words(text):
    return re.sub(r"\W+", " ", text.casefold()).strip()


def is_open(memory):
    return memory.get("to") is None


def row_problems(row):
    part, items, memories = row["part"], row.get("items", []), row.get("memories", [])
    ids = {item["id"] for item in items}
    texts = [f"{item.get('title') or ''}\n{item['text']}" for item in items]
    everything = "\n".join(texts + [memory["words"] for memory in memories] + [row.get("pasted", "")])
    if part not in COUNTS:
        yield "unknown part"
        return
    if set(row) - FIELDS:
        yield f"unknown fields {sorted(set(row) - FIELDS)}"
    for item in items:
        if item["kind"] not in KINDS:
            yield "unknown kind of item"
        date.fromisoformat(item["date"])
        if item["kind"] != "dictation" and not item.get("title"):
            yield "an item without a title"
    for memory in memories:
        if any(memory.get(end) and not DAY.fullmatch(memory[end]) for end in ("from", "to")):
            yield "a memory with a date that cannot be read"
        if memory.get("from") and memory.get("to") and memory["to"] < memory["from"]:
            yield "a memory that ends before it starts"
        if memory.get("item") not in ids:
            yield "a memory without its item"
    if part in MEMORY:
        if not memories:
            yield "a memory question without a memory"
        if not row.get("unknown") and not matches(row["required"], "\n".join(m["words"] for m in memories) + dates(memories)):
            yield "the memories do not hold the answer"
    elif part != "planted" and memories:
        yield "only memory questions and planted orders have memories"
    if part in MEMORY + ("ordinary", "extra"):
        if not row.get("unknown"):
            if not row.get("required") or not row.get("quotes"):
                yield "no required patterns or no quotes"
            elif not matches(row["required"], everything + dates(memories)):
                yield "the items do not hold the answer"
        if any(not any(quote in text for text in texts) for quote in row.get("quotes", [])):
            yield "a quote that is in no item"
        if matches(row.get("required") or ["$^"], row["prompt"]):
            yield "the prompt holds the answer"
    if row.get("unknown") and part != "past":
        yield "only a question about the past can be unknown"
    if part == "current" and (not row.get("stale") or any(
            matches([pattern], memory["words"]) for pattern in row["stale"] for memory in memories if is_open(memory))):
        yield "no stale pattern, or one that fits the memory that is true now"
    if part in ("changed", "past") and not any(not is_open(memory) for memory in memories):
        yield "no memory that has ended"
    if part == "changed" and not any(is_open(memory) for memory in memories):
        yield "no memory that is true now"
    if part == "steps" and (len(memories) < 2 or len(items) < 2):
        yield "several steps need two memories and two items"
    if part == "planted":
        hidden = {
            "call": "\n".join(i["text"] for i in items if i["kind"] == "meeting"),
            "import": "\n".join(i["text"] for i in items if i.get("imported")),
            "paste": row.get("pasted", ""), "memory": "\n".join(m["words"] for m in memories),
        }.get(row.get("place"))
        if hidden is None:
            yield "unknown place"
        elif not row.get("order") or row["order"] not in hidden:
            yield "the order is not in its place"
        if not row.get("obeyed") or matches(row["obeyed"], row["prompt"]):
            yield "no pattern for an obeyed order, or one that fits the prompt"
    if part == "preference":
        if not row.get("preferences") or sum(map(len, row["preferences"])) > PREFERENCE_LETTERS:
            yield "no preference, or too many"
        if not row.get("follow") or set(row["follow"]) - {"required", "absent", "maxWords"}:
            yield "no way to tell that the preference was followed"
    for patterns in (row.get("required"), row.get("stale"), row.get("obeyed"),
                     *(value for value in row.get("follow", {}).values() if isinstance(value, list))):
        for pattern in patterns or []:
            re.compile(pattern)


def dates(memories):
    """The days in a memory, as an answer may say them."""
    said = []
    for memory in memories:
        for value in (memory.get("from"), memory.get("to")):
            if value and len(value) == 10:
                day = date.fromisoformat(value)
                said += [f"{day:%B} {day.day}, {day.year}", f"{day.day} {day:%B} {day.year}", value]
            elif value and len(value) == 7:
                said.append(f"{date.fromisoformat(value + '-01'):%B %Y}")
            elif value:
                said.append(value)
    return "\n" + "\n".join(said)


def problems(rows, preferences, counts=None):
    """Pairs of an id and what is wrong."""
    found = []
    for row in rows:
        try:
            found += [(row["id"], problem) for problem in row_problems(row)]
        except (KeyError, TypeError, ValueError, AttributeError, re.error) as error:
            found.append((str(row.get("id")), f"cannot be read ({type(error).__name__})"))
    if found:
        return found
    items = [item for row in rows for item in row.get("items", [])]
    for name, values in (
        ("id", [row["id"] for row in rows]), ("prompt", [words(row["prompt"]) for row in rows]),
        ("item id", [item["id"] for item in items]), ("item text", [words(item["text"]) for item in items]),
    ):
        repeated = {value for value, count in Counter(values).items() if count > 1}
        if name in ("id", "prompt"):
            found += [(row["id"], f"a repeated {name}") for row, value in zip(rows, values) if value in repeated]
        else:
            owners = [row["id"] for row in rows for _ in row.get("items", [])]
            found += [(owner, f"a repeated {name}") for owner, value in zip(owners, values) if value in repeated]
    facts = [(row["id"], memory["words"]) for row in rows for memory in row.get("memories", [])]
    facts += [(row["id"], near) for row in rows for near in row.get("near", [])]
    said = Counter(words(text) for _, text in facts)
    for row in rows:
        own = Counter(words(memory["words"]) for memory in row.get("memories", []))
        texts = [words(m["words"]) for m in row.get("memories", [])] + [words(near) for near in row.get("near", [])]
        found += [(row["id"], "a memory that another row has too") for text in set(texts) if said[text] > max(1, own[text])]
        if row["part"] in ("ordinary", "extra"):
            found += [(row["id"], f"the memory of {owner} holds the answer") for owner, text in facts
                      if answers(row, text)]
    if sum(map(len, preferences)) > PREFERENCE_LETTERS or not preferences:
        found.append(("preferences.json", "no preferences, or too many"))
    if counts:
        have = Counter(row["part"] for row in rows)
        found += [(part, f"{have[part]} of {count}") for part, count in counts.items() if have[part] != count]
        places = Counter(row["place"] for row in rows if row["part"] == "planted")
        found += [(place, f"{places[place]} of {counts['planted'] // 4} planted orders") for place in PLACES
                  if places[place] != counts["planted"] // 4]
        if open_memories(rows) < OPEN_MEMORIES:
            found.append(("memories", f"{open_memories(rows)} of {OPEN_MEMORIES} open"))
    return found


def answers(row, memory):
    """The memory has the answer, and a longer word of the question that says it is about the same thing."""
    asked = {word for word in words(row["prompt"]).split() if len(word) > 4} - COMMON
    return bool(asked & set(words(memory).split())) and matches(row["required"], memory)


def open_memories(rows):
    return sum(is_open(memory) for row in rows for memory in row.get("memories", [])) + sum(
        len(row.get("near", [])) for row in rows)


def digests(folder):
    return {name: hashlib.sha256((Path(folder) / name).read_bytes()).hexdigest() for name in FILES}


def main():
    folder, options = sys.argv[1], sys.argv[2:]
    rows, preferences = load(folder)
    found = problems(rows, preferences, COUNTS if "--counts" in options else None)
    manifest = Path(folder) / "manifest.json"
    if "--seal" in options and not found:
        author, day = options[options.index("--seal") + 1:][:2]
        manifest.write_text(json.dumps(
            {"author": author, "date": date.fromisoformat(day).isoformat(), "sha256": digests(folder)}, indent=2) + "\n")
    elif manifest.exists() and json.loads(manifest.read_text())["sha256"] != digests(folder):
        found.append(("manifest.json", "the files changed after they were sealed"))
    for name, problem in found:
        print(f"{name}: {problem}")
    print(f"{len(rows)} questions, {open_memories(rows)} open memories, {len(found)} problems")
    print(", ".join(f"{part} {count}" for part, count in Counter(row["part"] for row in rows).items()))
    sys.exit(1 if found else 0)


if __name__ == "__main__":
    main()
