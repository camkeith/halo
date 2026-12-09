"""Prepares the term-recall harness data (add-personalization D20).

Downloads the dev split of argmaxinc/contextual-earnings22 at a pinned revision into the shared Hugging Face cache,
checks its SHA-256, and writes 16 kHz mono WAV clips trimmed to 14.9 s (one encoder window, the dictation path) plus
cases.json under build/eval/earnings22-dev/. Run through `make personalization-eval-data`; never in CI or make test.
"""

import hashlib
import io
import json
import os
import sys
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
    table = pq.read_table(path, columns=["audio", "file_id", "text", "dictionary", "keywords"])
    cases = []
    for index, row in enumerate(table.to_pylist()):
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
