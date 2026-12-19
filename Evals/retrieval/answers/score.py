"""Scores the replies AskAnswerEvalTests wrote. Run with /usr/bin/python3 -I score.py <answers.jsonl> [...].

Answerable questions are scored against keys.jsonl. Replies to unanswerable questions are only sorted into refusals and
the rest; --blind prints that rest shuffled, without the arm, so a reader can mark each one before seeing which search
produced it.
"""

import hashlib
import json
import pathlib
import re
import statistics
import sys

REFUSAL = re.compile(
    r"(did ?n[o']t|could ?n[o']t|could not|can ?not|can't|do not|don't|was ?n[o']t able to|unable to) "
    r"(find|locate|see|have|know|contain|mention|say|specify)"
    r"|no (information|mention|record|details?|passages?|answer)"
    r"|not (found|in (your|the) library|mentioned|specified|stated|listed|recorded|included)"
    r"|(does|do) ?n[o']t (contain|mention|say|specify|include|list|state|give|have)"
    r"|(does|do) not (contain|mention|say|specify|include|list|state|give|have)"
    r"|(nicht|kein\w*|pas|aucun\w*|non|no|não|niet|geen)\b.{0,40}\b(gefunden|trouvé|trovato|encontr\w+|gevonden)",
    re.IGNORECASE,
)


def percentile(values, share):
    ordered = sorted(values)
    return ordered[min(len(ordered) - 1, round(share * (len(ordered) - 1)))]


def main():
    here = pathlib.Path(__file__).resolve().parent
    keys = {row["id"]: row["required"] for row in map(json.loads, open(here / "keys.jsonl"))}
    dates = [json.loads(line) for line in open(here / "dates.jsonl")]
    keys.update((row["id"], row["required"]) for row in dates if "required" in row)
    blind = "--blind" in sys.argv
    for path in [a for a in sys.argv[1:] if not a.startswith("--")]:
        rows = [json.loads(line) for line in open(path)]
        arms = sorted({row["arm"] for row in rows})
        complete = [i for i in {r["id"] for r in rows} if sum(r["id"] == i for r in rows) == len(arms)]
        rows = [row for row in rows if row["id"] in complete]
        for row in rows:
            text = row["reply"].replace("\u2019", "'").replace("**", "")
            row["refused"] = bool(REFUSAL.search(text))
            row["matched"] = row["id"] in keys and all(re.search(k, text, re.IGNORECASE) for k in keys[row["id"]])
        if blind:
            left = [r for r in rows if r["stratum"] == "unanswerable" or not r["matched"]]
            left.sort(key=lambda r: hashlib.sha256((r["id"] + r["arm"] + "v1").encode()).hexdigest())
            for r in left:
                tag = hashlib.sha256((r["id"] + r["arm"] + "v1").encode()).hexdigest()[:6]
                print(tag, r["id"], "REFUSED" if r["refused"] else "OTHER", "|", r["reply"].replace("\n", " / "))
            continue
        print(path)
        dated = {row["id"] for row in dates}
        for arm, name in [(arm, name) for name in ("questions", "dates") for arm in arms]:
            mine = [r for r in rows if r["arm"] == arm and (r["id"] in dated) == (name == "dates")]
            if not mine:
                continue
            known = [r for r in mine if r["id"] in keys]
            unknown = [r for r in mine if r["id"] not in keys]
            first = [r["firstTokenMilliseconds"] for r in mine]
            print(
                f"  {name} {arm}: right {sum(r['matched'] for r in known)}/{len(known)}"
                f", refused though answerable {sum(r['refused'] and not r['matched'] for r in known)}"
                f", other {sum(not r['refused'] and not r['matched'] for r in known)}"
                f" | unanswerable: refused {sum(r['refused'] for r in unknown)}/{len(unknown)}"
                f" | passages {statistics.mean(r['passages'] for r in mine):.1f}"
                f", prompt tokens p50 {statistics.median(r['promptTokens'] for r in mine):.0f}"
                f" p95 {percentile([r['promptTokens'] for r in mine], 0.95)}"
                f", first token ms p50 {statistics.median(first):.0f} p95 {percentile(first, 0.95)}"
            )


main()
