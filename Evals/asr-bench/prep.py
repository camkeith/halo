"""Download and prepare the ASR benchmark sets (add-asr-benchmarks design.md D2, D3).

usage: make bench-data [BENCH_SETS='ami-cleaned voxpopuli-cleaned']

`make bench-data` runs this file through uv with pinned pyarrow and huggingface_hub. It reads
`pins.json` beside it, refuses any set id that the file does not list, downloads each pinned
file from huggingface.co into the shared Hugging Face cache, checks its size and SHA-256, and
then writes `build/bench/data/<set>/<n>.wav` (16 kHz mono 16-bit PCM) with `cases.jsonl` (`id`,
`audio`, `text`, `seconds`; `call` and `chunk` for Earnings-22, whose `text` is empty because
the set is scored per call against `references.jsonl` (`call`, `text`)).

`check_file` uses the standard library only, so `bench.py selftest` imports it without uv.
"""
from __future__ import annotations

import hashlib
import json
import os
import shutil
import subprocess
import sys
import wave
from pathlib import Path
from typing import Dict, Iterator, List, Optional, Tuple

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
PINS = HERE / "pins.json"
DATA = ROOT / "build" / "bench" / "data"
TMP = ROOT / "build" / "bench" / "tmp"
RATE = 16000
E22 = "earnings22-chunked"
E22_MANIFEST = "earnings22_cleaned_aa_chunked_v1.jsonl"
E22_REFERENCES = "earnings22_cleaned_aa_v1.jsonl"
PARQUET_BATCH = 256


class PrepError(Exception):
    pass


def check_file(path: Path, size: int, sha256: str) -> Optional[str]:
    """Returns None when the file has the pinned size and SHA-256, otherwise the reason."""
    actual = os.path.getsize(path)
    if actual != size:
        return f"size {actual} bytes, expected {size}"
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for block in iter(lambda: handle.read(1 << 20), b""):
            digest.update(block)
    if digest.hexdigest() != sha256:
        return f"SHA-256 {digest.hexdigest()}, expected {sha256}"
    return None


def sniff(head: bytes) -> Optional[str]:
    """The file extension AudioToolbox needs for these bytes, or None for an unknown format."""
    if head[:4] == b"RIFF" and head[8:12] == b"WAVE":
        return ".wav"
    if head[:4] == b"fLaC":
        return ".flac"
    if head[:3] == b"ID3" or (len(head) > 1 and head[0] == 0xFF and head[1] & 0xE0 == 0xE0):
        return ".mp3"
    return None


def is_target_wav(data: bytes) -> bool:
    """True when the bytes are already a 16 kHz mono 16-bit PCM WAV file."""
    import io

    if sniff(data[:12]) != ".wav":
        return False
    try:
        with wave.open(io.BytesIO(data)) as w:
            return w.getframerate() == RATE and w.getnchannels() == 1 and w.getsampwidth() == 2
    except (wave.Error, EOFError):
        return False


def write_clip(data: bytes, out: Path, set_id: str, row: int) -> float:
    """Writes one clip as 16 kHz mono 16-bit PCM WAV and returns its length in seconds."""
    if is_target_wav(data):
        out.write_bytes(data)
    else:
        ext = sniff(data[:12])
        if ext is None:
            raise PrepError(f"{set_id} row {row}: unknown audio format, first four bytes {data[:4].hex()}")
        TMP.mkdir(parents=True, exist_ok=True)
        src = TMP / f"{set_id}-{row}{ext}"
        src.write_bytes(data)
        try:
            result = subprocess.run(
                ["/usr/bin/afconvert", "-f", "WAVE", "-d", f"LEI16@{RATE}", "-c", "1", str(src), str(out)],
                capture_output=True, text=True,
            )
        finally:
            src.unlink()
        if result.returncode != 0:
            raise PrepError(f"{set_id} row {row}: afconvert failed: {result.stderr.strip()}")
    with wave.open(str(out)) as w:
        if w.getframerate() != RATE or w.getnchannels() != 1 or w.getsampwidth() != 2:
            raise PrepError(f"{set_id} row {row}: the written clip is not 16 kHz mono 16-bit")
        return w.getnframes() / RATE


def parquet_rows(paths: List[Path]) -> Iterator[Tuple[str, str, bytes]]:
    import pyarrow.parquet as pq

    for path in paths:
        for batch in pq.ParquetFile(path).iter_batches(batch_size=PARQUET_BATCH, columns=["id", "text", "audio"]):
            for row in batch.to_pylist():
                yield row["id"], row["text"], row["audio"]["bytes"]


def prepare_set(set_id: str, files: Dict[str, Path]) -> List[float]:
    """Writes one set's clips and cases; returns the clip lengths. Cases appear only on success."""
    out_dir = DATA / set_id
    if out_dir.exists():
        shutil.rmtree(out_dir)
    out_dir.mkdir(parents=True)
    cases: List[dict] = []
    if set_id == E22:
        manifest = [json.loads(line) for line in files[E22_MANIFEST].read_text().splitlines() if line.strip()]
        for n, entry in enumerate(manifest):
            seconds = write_clip(files["audio/" + entry["file_name"]].read_bytes(), out_dir / f"{n}.wav", set_id, n)
            cases.append({"id": entry["id"], "audio": f"{n}.wav", "text": "", "seconds": round(seconds, 6),
                          "call": entry["parent_id"], "chunk": entry["chunk_index"]})
        calls = {c["call"] for c in cases}
        references = [json.loads(line) for line in files[E22_REFERENCES].read_text().splitlines() if line.strip()]
        refs = [{"call": r["id"], "text": r["transcript"]} for r in references]
        if {r["call"] for r in refs} != calls:
            raise PrepError(f"{set_id}: the references do not cover the same calls as the chunks")
        with open(out_dir / "references.jsonl", "w") as handle:
            for r in refs:
                handle.write(json.dumps(r, ensure_ascii=False) + "\n")
    else:
        parquet = sorted(p for name, p in files.items() if name.endswith(".parquet"))
        for n, (clip_id, text, data) in enumerate(parquet_rows(parquet)):
            seconds = write_clip(data, out_dir / f"{n}.wav", set_id, n)
            cases.append({"id": clip_id, "audio": f"{n}.wav", "text": text, "seconds": round(seconds, 6)})
    partial = out_dir / "cases.jsonl.partial"
    with open(partial, "w") as handle:
        for case in cases:
            handle.write(json.dumps(case, ensure_ascii=False) + "\n")
    partial.rename(out_dir / "cases.jsonl")
    return [c["seconds"] for c in cases]


def main() -> int:
    pins = json.loads(PINS.read_text())
    requested = os.environ.get("BENCH_SETS", "").split() or [k for k, v in pins.items() if v.get("default")]
    unknown = [s for s in requested if s not in pins]
    if unknown:
        print(f"error: unknown set {' '.join(unknown)}; pins.json lists {' '.join(sorted(pins))}", file=sys.stderr)
        return 1
    total = sum(f["size"] for s in requested for f in pins[s]["files"])
    print(f"sets: {' '.join(requested)}", flush=True)
    print(f"downloads up to {total / 1e9:.2f} GB from huggingface.co into the shared Hugging Face cache "
          "(files already in the cache are not downloaded again)", flush=True)
    from huggingface_hub import hf_hub_download

    for set_id in requested:
        pin = pins[set_id]
        files: Dict[str, Path] = {}
        for f in pin["files"]:
            local = Path(hf_hub_download(repo_id=f.get("repo", pin["repo"]), filename=f["path"], repo_type="dataset",
                                         revision=f.get("revision", pin["revision"])))
            problem = check_file(local, f["size"], f["sha256"])
            if problem:
                stale = DATA / set_id / "cases.jsonl"
                if stale.exists():
                    stale.unlink()
                print(f"error: {set_id}: {f['path']}: {problem}", file=sys.stderr)
                return 1
            files[f["path"]] = local
        print(f"{set_id}: {len(pin['files'])} files verified; preparing clips", flush=True)
        try:
            lengths = prepare_set(set_id, files)
        except PrepError as error:
            print(f"error: {error}", file=sys.stderr)
            return 1
        print(f"{set_id}: {len(lengths)} clips, {sum(lengths) / 3600:.2f} h, "
              f"{sum(1 for s in lengths if s <= 15)} at most 15 s, {sum(1 for s in lengths if s > 15)} over 15 s, "
              f"{sum(1 for s in lengths if s > 30)} over 30 s", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
