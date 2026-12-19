"""Prepares the term-recall harness data (add-personalization D20).

Downloads the dev split of argmaxinc/contextual-earnings22 at a pinned revision into the shared Hugging Face cache,
checks its SHA-256, and writes 16 kHz mono WAV clips trimmed to 14.9 s (one encoder window, the dictation path) plus
cases.json under build/eval/earnings22-dev/. Each case also says where its clip starts in the call and who said each
name, from the transcripts of Rev's Earnings-22 at a pinned commit (add-word-calibration D16). Run through `make personalization-eval-data`; never in CI or make test.
"""

import hashlib
import io
import json
import os
import sys
import urllib.request
import wave

import pyarrow.parquet as pq
from huggingface_hub import hf_hub_download

REPO = "argmaxinc/contextual-earnings22"
REVISION = "59d7f94771cc197984d8038e494c83abeff87282"
SPLITS = {
    "dev": (
        "data/dev-00000-of-00001.parquet",
        "be9ebc9a8516a574b2abac7f977322670226a524e5cd5872edc6ce686a09a87a",
    ),
    # 357 MB; only when the lead runs R6's follow-up (HALO_EARNINGS_SPLIT=test).
    "test": (
        "data/test-00000-of-00001.parquet",
        "4d43471525d8df72930629da0b3dfe20d03b5442f04fd7abedf9df9d301661ec",
    ),
}
# Every word of a call with its speaker. The digest covers the split's files in order of call id.
TRANSCRIPTS = (
    "https://raw.githubusercontent.com/revdotcom/speech-datasets/c05ab6fd8b4b627d123c922a22a39e993dd37635/"
    "earnings22/transcripts/force_aligned_nlp_references/{call}.aligned.nlp"
)
TRANSCRIPTS_SHA256 = {
    "dev": "53c4f43bec5ce8e8be13e932a4952bb32b5a883a7f661ecebe5a31d539f1a707",
    "test": "2f96ce1cc68de82202329eba15efbeff6eda4b2984930075c82244ec67782d85",
}
# How many words on each side of a name place it in the call.
CONTEXT = 8
SAMPLE_RATE = 16_000
# 14.9 s: FluidAudio's visible window is 14.96 s, so a 15.000 s clip would decode as two windows (real-audio A1).
TRIM_FRAMES = 238_400


def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for block in iter(lambda: handle.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def write_clip(data, path):
    """Reads the dataset's WAV bytes, checks 16 kHz mono 16-bit, and writes the first 14.9 s."""
    with wave.open(io.BytesIO(data), "rb") as source:
        if source.getframerate() != SAMPLE_RATE or source.getnchannels() != 1 or source.getsampwidth() != 2:
            raise SystemExit(
                f"error: expected 16 kHz mono 16-bit audio, found {source.getframerate()} Hz, "
                f"{source.getnchannels()} channels, {source.getsampwidth() * 8}-bit"
            )
        frames = source.readframes(min(source.getnframes(), TRIM_FRAMES))
    with wave.open(path, "wb") as target:
        target.setnchannels(1)
        target.setsampwidth(2)
        target.setframerate(SAMPLE_RATE)
        target.writeframes(frames)


def transcripts(calls, split, folder):
    """Each call's words as (folded word, speaker), downloaded once and checked as a set."""
    os.makedirs(folder, exist_ok=True)
    digest = hashlib.sha256()
    words = {}
    for call in sorted(calls):
        path = os.path.join(folder, f"{call}.nlp")
        if not os.path.exists(path):
            with urllib.request.urlopen(TRANSCRIPTS.format(call=call), timeout=60) as reply:
                data = reply.read()
            with open(path, "wb") as handle:
                handle.write(data)
        with open(path, "rb") as handle:
            data = handle.read()
        digest.update(data)
        rows = [line.split("|") for line in data.decode("utf-8").splitlines()[1:]]
        words[call] = [(part, int(row[1])) for row in rows for part in folded(row[0])]
    if digest.hexdigest() != TRANSCRIPTS_SHA256[split]:
        raise SystemExit(f"error: the transcripts' SHA-256 is {digest.hexdigest()}")
    return words


def folded(text):
    return [part for part in "".join(c.lower() if c.isalnum() else " " for c in text).split() if part != "s"]


def places(words, target):
    return [i for i in range(len(words) - len(target) + 1) if words[i : i + len(target)] == target]


def speakers(names, text, words):
    """Who said each name in the clip, found by the words around it (many names have no time in the transcript). A
    name whose place is not clear, or that more than one person said in the clip, is left out."""
    clip = folded(text)
    call = [part for part, _ in words]
    found = {}
    for name in names:
        target = folded(name)
        who = set()
        candidates = places(call, target) if target else []
        for at in places(clip, target) if target else []:
            near = set(clip[max(0, at - CONTEXT) : at] + clip[at + len(target) : at + len(target) + CONTEXT])
            scores = [
                len(near & set(call[max(0, i - CONTEXT) : i] + call[i + len(target) : i + len(target) + CONTEXT]))
                for i in candidates
            ]
            best = max(scores, default=0)
            if best * 4 < len(near) * 3:
                who.add(None)
            who |= {words[i][1] for i, score in zip(candidates, scores) if score == best}
        if len(who) == 1 and None not in who:
            found[name] = who.pop()
    return found


def main():
    split = os.environ.get("HALO_EARNINGS_SPLIT", "dev")
    if split not in SPLITS:
        raise SystemExit(f"error: unknown split {split!r}; known: {', '.join(SPLITS)}")
    filename, expected = SPLITS[split]
    root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    out = os.path.join(root, "build", "eval", f"earnings22-{split}")

    path = hf_hub_download(REPO, filename, repo_type="dataset", revision=REVISION)
    actual = sha256(path)
    if actual != expected:
        raise SystemExit(f"error: {filename} SHA-256 is {actual}, expected {expected}")

    os.makedirs(out, exist_ok=True)
    table = pq.read_table(path, columns=["audio", "file_id", "text", "dictionary", "keywords", "audio_start"])
    rows = table.to_pylist()
    words = transcripts({row["file_id"].split("_")[0] for row in rows}, split, os.path.join(out, "transcripts"))
    cases = []
    for index, row in enumerate(rows):
        call = row["file_id"].split("_")[0]
        name = f"{index}.wav"
        write_clip(row["audio"]["bytes"], os.path.join(out, name))
        cases.append(
            {
                "id": index,
                "fileID": row["file_id"],
                "audio": name,
                "text": row["text"],
                "dictionary": row["dictionary"],
                "keywords": row["keywords"],
                "call": call,
                "start": row["audio_start"],
                "speakers": speakers(row["dictionary"], row["text"], words[call]),
            }
        )
    with open(os.path.join(out, "cases.json"), "w", encoding="utf-8") as handle:
        json.dump(cases, handle, ensure_ascii=False, indent=1)
        handle.write("\n")
    spoken = sum(len(case["dictionary"]) for case in cases)
    print(f"wrote {len(cases)} clips ({spoken} spoken names) to {os.path.relpath(out, root)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
