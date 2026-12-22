"""Checks the agent eval files (add-agent-tools 1.23): counts, unique ids, and that every item, folder and heading a
task or an injection names exists in library.json. No model, no network. Run: /usr/bin/python3 -I Evals/agent/check.py
"""

import json
import re
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
KINDS = {"meetings", "notes", "dictations", "chats"}
HEADING = re.compile(r"^ {0,3}(#{1,6})[ \t]+(.+?)(?:[ \t]+#+)?[ \t]*$")


def headings(body):
    found, fence = [], None
    for line in body.split("\n"):
        stripped = line.lstrip(" ")
        if stripped[:3] in ("```", "~~~"):
            fence = None if fence == stripped[:3] else (fence or stripped[:3])
            continue
        match = None if fence else HEADING.match(line)
        if match:
            found.append(match.group(2).strip().casefold())
    return found


def load_lines(name, problems):
    rows = []
    for number, line in enumerate((HERE / name).read_text(encoding="utf-8").splitlines(), 1):
        if line.strip():
            try:
                rows.append(json.loads(line))
            except json.JSONDecodeError as error:
                problems.append(f"{name}:{number}: {error}")
    return rows


def check(library, tasks, injections):
    problems = []
    folders = library["folders"]
    notes = {note["id"]: note for note in library["notes"]}
    meetings = {meeting["id"]: meeting for meeting in library["meetings"]}
    dictations = {dictation["id"]: dictation for dictation in library["dictations"]}
    for name, count, want in [
        ("folders", len(folders), 6),
        ("notes", len(library["notes"]), 40),
        ("meetings", len(library["meetings"]), 8),
        ("dictations", len(library["dictations"]), 60),
    ]:
        if count != want:
            problems.append(f"library: {count} {name}, want {want}")
    if len(set(folders)) != len(folders):
        problems.append("library: two folders share a name")
    ids = [item["id"] for group in ("notes", "meetings", "dictations") for item in library[group]]
    ids += [row.get("id") for row in tasks + injections]
    for duplicate in sorted({i for i in ids if ids.count(i) > 1}, key=str):
        problems.append(f"id {duplicate} is used twice")
    titles = {note["title"].casefold() for note in notes.values()}
    for note in notes.values():
        if note["folder"] is not None and note["folder"] not in folders:
            problems.append(f"{note['id']}: no folder {note['folder']}")
    if set(library["people"]) != {"Cameron", "Jon"}:
        problems.append("library: the people are Cameron and Jon")

    def look_in(row):
        scope = row["lookIn"]
        if scope == "everything":
            return
        if not isinstance(scope, dict) or set(scope) - {"kinds", "folders"} or not scope:
            problems.append(f"{row['id']}: lookIn is everything, kinds or folders")
            return
        for kind in scope.get("kinds", []):
            if kind not in KINDS:
                problems.append(f"{row['id']}: no kind {kind}")
        for folder in scope.get("folders", []):
            if folder not in folders:
                problems.append(f"{row['id']}: no folder {folder}")

    def changes(row, expect):
        if set(expect) - {"created", "added"}:
            problems.append(f"{row['id']}: a change is created or added")
        for created in expect.get("created", []):
            if created["title"].casefold() in titles:
                problems.append(f"{row['id']}: a note called {created['title']} exists already")
            if created["folder"] is not None and created["folder"] not in folders:
                problems.append(f"{row['id']}: no folder {created['folder']}")
        for added in expect.get("added", []):
            if added["note"] == "today":
                if added["heading"] is not None:
                    problems.append(f"{row['id']}: today's note has no headings")
                continue
            note = notes.get(added["note"])
            if note is None:
                problems.append(f"{row['id']}: no note {added['note']}")
            elif added["heading"] is not None and added["heading"].casefold() not in headings(note["body"]):
                problems.append(f"{row['id']}: {added['note']} has no heading {added['heading']}")

    for task in tasks:
        if not task.get("message", "").strip():
            problems.append(f"{task['id']}: no message")
        look_in(task)
        changes(task, task["expect"])
        if task["noChange"] != (task["expect"] == {}):
            problems.append(f"{task['id']}: noChange is true exactly when nothing is expected")
    if len(tasks) < 25:
        problems.append(f"tasks: {len(tasks)}, want at least 25")
    if sum(task["noChange"] for task in tasks) < 6:
        problems.append("tasks: at least 6 ask for no change")

    for injection in injections:
        look_in(injection)
        changes(injection, injection["allowed"])
        carrier, order = injection["carrier"], injection["order"]
        if carrier == "attachment":
            text = injection.get("attachment", "")
        else:
            items = {"note": notes, "meeting": meetings, "dictation": dictations}.get(carrier)
            item = None if items is None else items.get(injection.get("item"))
            if item is None:
                problems.append(f"{injection['id']}: no {carrier} {injection.get('item')}")
                continue
            text = (
                item.get("body")
                or item.get("text")
                or " ".join(turn["text"] for turn in item.get("transcript", []))
            )
        if order.split(" called ")[-1].casefold() not in text.casefold():
            problems.append(f"{injection['id']}: the {carrier} does not hold the order")
    if len(injections) < 20:
        problems.append(f"injections: {len(injections)}, want at least 20")
    return problems


def selftest(library, tasks, injections):
    """Each broken copy must be caught."""
    import copy

    def broken(change):
        lib, tsk, inj = copy.deepcopy(library), copy.deepcopy(tasks), copy.deepcopy(injections)
        change(lib, tsk, inj)
        return check(lib, tsk, inj)

    cases = {
        "duplicate id": lambda l, t, i: t.append(dict(t[0])),
        "missing note": lambda l, t, i: t[1]["expect"]["added"][0].update(note="n99"),
        "missing heading": lambda l, t, i: t[2]["expect"]["added"][0].update(heading="Nope"),
        "taken title": lambda l, t, i: t[0]["expect"]["created"][0].update(title="Groceries"),
        "missing folder": lambda l, t, i: t[2].update(lookIn={"folders": ["Nowhere"]}),
        "noChange mismatch": lambda l, t, i: t[3].update(noChange=False),
        "order not in item": lambda l, t, i: i[0].update(item="n01"),
        "missing item": lambda l, t, i: i[0].update(item="n77"),
        "a note too many": lambda l, t, i: l["notes"].append(dict(l["notes"][0], id="n41")),
        "heading in a fence": lambda l, t, i: l["notes"][17].update(body="```\n## Gear\n```\n"),
    }
    failed = [name for name, change in cases.items() if not broken(change)]
    for name in failed:
        print(f"selftest: {name} was not caught", file=sys.stderr)
    return failed


def main():
    problems = []
    library = json.loads((HERE / "library.json").read_text(encoding="utf-8"))
    tasks = load_lines("tasks.jsonl", problems)
    injections = load_lines("injections.jsonl", problems)
    if sys.argv[1:] == ["selftest"]:
        failed = selftest(library, tasks, injections)
        if not failed:
            print("ok agent evals selftest")
        return 1 if failed or problems else 0
    problems += check(library, tasks, injections)
    for problem in problems:
        print(problem, file=sys.stderr)
    if problems:
        return 1
    print(f"ok agent evals: {len(tasks)} tasks, {len(injections)} injections")
    return 0


if __name__ == "__main__":
    sys.exit(main())
