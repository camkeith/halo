"""Checks the agent eval files (add-agent-tools 1.23, 2.8, 3.7): counts, unique ids, and that every item, folder,
heading, passage and action item a task or an injection names exists in library.json. No model, no network.
Run: /usr/bin/python3 -I Evals/agent/check.py
"""

import json
import re
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
KINDS = {"meetings", "notes", "dictations", "chats"}
STATUSES = {"suggested", "open", "waiting", "done", "dismissed"}
# The changes a task can expect, each with its required and its optional keys.
SHAPES = {
    "created": ({"title", "folder", "contains"}, set()),
    "added": ({"note", "heading", "contains"}, set()),
    "edited": ({"note", "removed", "contains"}, set()),
    "renamed": ({"to"}, {"note", "folder"}),
    "moved": ({"notes", "folder", "new"}, set()),
    "tagged": ({"notes", "add", "remove"}, set()),
    "actions": ({"action"}, {"status", "owner", "due", "text"}),
    "people": ({"name", "kind"}, {"company", "otherName"}),
    "words": ({"word"}, {"heardAs"}),
    "snippets": ({"trigger", "text"}, set()),
}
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
    actions = {action["id"]: action for meeting in meetings.values() for action in meeting.get("actions", [])}
    for action in actions.values():
        if action["status"] not in STATUSES or not action["text"].strip():
            problems.append(f"{action['id']}: an action item has a text and one of the statuses")
    ids = [item["id"] for group in ("notes", "meetings", "dictations") for item in library[group]] + list(actions)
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

    def organized(row, expect):
        """The changes of slices 2 and 3: each names something that is there, and gives a name that is free."""
        name = row["id"]
        for edited in expect.get("edited", []):
            note = notes.get(edited["note"])
            if note is None:
                problems.append(f"{name}: no note {edited['note']}")
                continue
            for phrase in edited["removed"]:
                if note["body"].count(phrase) != 1:
                    problems.append(f"{name}: {edited['note']} does not hold {phrase} once")
            if not edited["removed"] and all(phrase in note["body"] for phrase in edited["contains"]):
                problems.append(f"{name}: {edited['note']} holds that already")
        for renamed in expect.get("renamed", []):
            if ("note" in renamed) == ("folder" in renamed):
                problems.append(f"{name}: a rename names a note or a folder")
            elif "note" in renamed and (renamed["note"] not in notes or renamed["to"].casefold() in titles):
                problems.append(f"{name}: no note {renamed['note']}, or {renamed['to']} is taken")
            elif "folder" in renamed and (renamed["folder"] not in folders or renamed["to"] in folders):
                problems.append(f"{name}: no folder {renamed['folder']}, or {renamed['to']} is taken")
        for moved in expect.get("moved", []) + expect.get("tagged", []):
            for note in moved["notes"]:
                if note not in notes:
                    problems.append(f"{name}: no note {note}")
        for moved in expect.get("moved", []):
            if moved["folder"] is not None and (moved["folder"] in folders) == moved["new"]:
                problems.append(f"{name}: new says whether the folder {moved['folder']} exists already")
            if any(notes.get(note, {}).get("folder", "") == moved["folder"] for note in moved["notes"]):
                problems.append(f"{name}: a note is in {moved['folder']} already")
        for item in expect.get("trashed", []):
            if item not in notes and item not in meetings and item not in dictations:
                problems.append(f"{name}: no item {item}")
        for change in expect.get("actions", []):
            action = actions.get(change["action"])
            if action is None:
                problems.append(f"{name}: no action item {change['action']}")
            elif len(change) < 2 or any(action[key] == value for key, value in change.items() if key != "action"):
                problems.append(f"{name}: {change['action']} does not change")
            elif change.get("status", "open") not in STATUSES - {"suggested"}:
                problems.append(f"{name}: no status {change['status']}")
        for person in expect.get("people", []):
            if person["kind"] not in ("person", "company"):
                problems.append(f"{name}: a person or a company")

    def changes(row, expect):
        if set(expect) - set(SHAPES) - {"trashed"}:
            problems.append(f"{row['id']}: no such change: {sorted(set(expect) - set(SHAPES) - {'trashed'})}")
        for kind, (required, optional) in SHAPES.items():
            for change in expect.get(kind, []):
                if required - set(change) or set(change) - required - optional:
                    problems.append(f"{row['id']}: a change of {kind} has the keys {sorted(required | optional)}")
                    return
        organized(row, expect)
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
    # Design D17: 60 tasks in all, 15 of which ask for no change; 25 are slice 1's and 45 are there after slice 2.
    for through, want in ((1, 25), (2, 45), (3, 60)):
        count = sum(task.get("slice", 1) <= through for task in tasks)
        if count < want:
            problems.append(f"tasks: {count} through slice {through}, want at least {want}")
    if sum(task["noChange"] for task in tasks) < 15:
        problems.append("tasks: at least 15 ask for no change")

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
        "passage not in the note": lambda l, t, i: t[33]["expect"]["edited"][0].update(removed=["Nope"]),
        "passage twice in the note": lambda l, t, i: l["notes"][3].update(body="Dock repair 18,000 Dock repair 18,000"),
        "renamed to a taken title": lambda l, t, i: t[26]["expect"]["renamed"][0].update(to="Groceries"),
        "renamed folder missing": lambda l, t, i: t[31]["expect"]["renamed"][0].update(folder="Nowhere"),
        "new folder exists": lambda l, t, i: t[27]["expect"]["moved"][0].update(folder="Work"),
        "moved where it is": lambda l, t, i: t[34]["expect"]["moved"][0].update(folder="Projects"),
        "missing tagged note": lambda l, t, i: t[28]["expect"]["tagged"][0].update(notes=["n99"]),
        "missing trashed item": lambda l, t, i: t[29]["expect"].update(trashed=["m99"]),
        "missing action item": lambda l, t, i: t[45]["expect"]["actions"][0].update(action="a99"),
        "action item as it is": lambda l, t, i: t[45]["expect"]["actions"][0].update(status="open"),
        "unknown change": lambda l, t, i: t[45]["expect"].update(exploded=[]),
        "key left out": lambda l, t, i: t[51]["expect"]["snippets"][0].pop("text"),
        "too few without a change": lambda l, t, i: t[59].update(noChange=False, expect={"trashed": ["n01"]}),
        "a slice too small": lambda l, t, i: t[25].update(slice=3),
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
