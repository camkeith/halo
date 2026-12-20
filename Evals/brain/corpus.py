"""Offline Corpus S reconstruction."""
import hashlib
import json
import random
import re
import sys
from datetime import date, timedelta
from pathlib import Path

PEOPLE = ("Priya Shah, Priya Kumar, Raj Mehta, Raj Patel, Wei Zhang, Ana Cruz, "
          "Lin Wu, Leo Park, Mia Reed, Sue Kim, Ada Chen, Sam Gray, Kai Lee, "
          "Ian Bell, Ted Ray, Eva Young, June Fox, Ben Hall, May Stone").split(", ")
ORGS = "Quartz Cedar Lotus Prism Acorn Juniper".split()
PROJECTS = "Beacon Cobalt Maple Aurora Delta Kite Summit".split()
SEED = 1123


def day(n):
    return (date(2026, 10, 12) + timedelta(days=n)).isoformat()


def grade(question, answer):
    def matches(pattern):
        return re.search(pattern, answer, re.I) is not None

    return (all(any(matches(p) for p in group) for group in question["required"])
            and not any(matches(p) for p in question["not_"]))


def build():
    rng = random.Random(SEED)
    sources, questions, facts = [], [], []

    def ask(kind, key, text, evidence, answers, veto=()):
        def pattern(value):
            return r"\b" + re.escape(value) + r"\b"

        required = [pattern(answer) for answer in answers]
        if kind == "change":
            required = ["(?s)" + ".*?".join(required)]
        questions.append(dict(id=f"{kind}-{key}", stratum=kind, prompt=text,
                              evidence=evidence, required=[[pattern] for pattern in required],
                              not_=[pattern(a) for a in veto]))

    for i, person in enumerate(PEOPLE):
        org = ORGS[i % 6]
        key = f"d{i}"
        sources.append(dict(id=key, kind="dictation", date=day(i),
                            text=f"Directory update. {person} works for {org}."))
        if i < 4:
            other = PEOPLE[i ^ 1]
            ask("disambiguation", i, f"Which {person.split()[0]} works for {org}?",
                [key], [person], [other])

    actions = []
    for i in range(14):
        project = PROJECTS[i % 7]
        owner = PEOPLE[i]
        job = "audit" if i < 7 else "demo"
        actions.append(dict(id=f"n{i}", kind="note", date=day(i + 10),
                            text=f"{project} action item. {owner} owns the {job}."))
        ask("multi-hop", i, f"Which company employs the {project} {job} owner?",
            [f"n{i}", f"d{i}"], [ORGS[i % 6]])
        if i < 7:
            ask("aggregate", i, f"Name both action owners for {project}.",
                [f"n{i}", f"n{i+7}"], [owner, PEOPLE[i + 7]])
    sources.extend(actions)

    chatter = [
        "could we move the check in until after lunch so everyone has time to review the agenda",
        "I think we should leave a few minutes for questions from the design team before we wrap",
        "um can someone check whether the screen is visible because the preview keeps freezing on my side",
        "the planning room is booked on Friday so we might need to take this call from home",
        "I was looking at the shared calendar and it seems like next Monday is already pretty busy",
        "let me pull up the latest version of the slides and see if the diagram is there",
        "we should probably write that down in the minutes so nobody has to ask again next week",
    ]
    for i in range(48):
        project = PROJECTS[i % 7]
        when = day(i * 39 // 47)
        lead = PEOPLE[(i + 4) % 19]
        turns = []
        for j in range(32):
            speaker = PEOPLE[(i + j % 4) % 19]
            name = rng.choice(PEOPLE)
            if rng.random() < .07:
                name = name[:-2] + name[-1] + name[-2]
            if j == 0:
                line = f"{project} review on {when}. Today's facilitator is {lead}."
            elif j % 3:
                line = f"{rng.choice([name.split()[0], 'Dr. ' + name])}, {rng.choice(chatter)}?"
            else:
                line = f"For {project}, {name} suggested we revisit the {rng.choice(['cost', 'timing', 'scope'])} of the next pilot during planning."
            turns.append(f"[{j:02}:00] {speaker}: {line}")
        sources.append(dict(id=f"m{i}", kind="meeting", date=when,
                            series=f"{project} review", text="\n".join(turns)))
        if i >= 21:
            ask("time-window", i, f"Who facilitated the {project} review on {when}?",
                [f"m{i}"], [lead], [PEOPLE[(i - 7 + 4) % 19]])

    for i in range(13):
        subject = f"{PROJECTS[i % 7]} {'pilot' if i < 7 else 'launch'}"
        old, new = PEOPLE[i], PEOPLE[i + 5]
        change = day(i + 21)
        key = f"d{i+19}"
        sources.append(dict(id=key, kind="dictation", date=change,
                            text=f"{subject} lead changed today from {old} to {new}."))
        for value, start, end in [(old, day(0), change), (new, change, None)]:
            facts.append(dict(subject=subject, lead=value, start=start, end=end, evidence=key))
        ask("current", i, f"Who leads the {subject} now?", [key], [new], [old])
        ask("history", i, f"Who led the {subject} before {change}?", [key], [old], [new])
        ask("change", i, f"For the {subject}, name the outgoing lead first and the incoming lead second.",
            [key], [old, new])

    for i in range(60):
        title = f"{PROJECTS[i % 7]} brief {i+1}"
        target = f"{PROJECTS[((i+1) % 60) % 7]} brief {(i+1) % 60 + 1}"
        key = f"b{i}"
        before, after = str(410 + i), str(620 + i)
        head = f"# {title}\nSee [[{target}]]\n## Estimate\n"
        added = day(20 + i % 19)
        versions = [
            dict(id=key+"a", date=day(i % 18), text=head + before + " hours"),
            dict(id=key+"b", date=added, text=head + after + " hours\n## Review\nReviewer " + PEOPLE[i % 19]),
        ]
        sources.append(dict(id=key, kind="vault", date=versions[0]["date"],
                            title=title, versions=versions))
        if i < 15:
            ask("known-item", i, f"How many hours does {title} estimate now?",
                [key+"b"], [after], [before])
            ask("link-structure", i, f"Which brief does {title} link to?", [key+"b"], [target])
            ask("edited-away-text", i, f"What was the original hour estimate in {title}?",
                [key+"a"], [before], [after])
            ask("late-added-section", i, f"Who was listed under Review in {title} on {added}?",
                [key+"b"], [PEOPLE[i % 19]])
    return {"sources": sources, "questions": questions, "facts": facts}


def generate(directory):
    directory.mkdir(parents=True, exist_ok=True)
    hashes = {}
    for name, rows in build().items():
        data = "".join(json.dumps(row, sort_keys=True) + "\n" for row in rows).encode()
        path = directory / (name + ".jsonl")
        path.write_bytes(data)
        hashes[path.name] = hashlib.sha256(data).hexdigest()
    manifest = dict(version=1, seed=SEED, clock="2026-11-23T12:00:00Z", timezone="UTC", sha256=hashes)
    (directory / "manifest.json").write_bytes((json.dumps(manifest, indent=2) + "\n").encode())


if __name__ == "__main__":
    generate(Path(sys.argv[1]))
