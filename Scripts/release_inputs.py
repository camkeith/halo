"""Release reservation and receipt checks. No signing, network or publication."""

from contextlib import closing
from dataclasses import dataclass
import hashlib
import re
import sqlite3


@dataclass(frozen=True)
class ReleaseInputs:
    tag: str
    build: str
    commit: str

    def __post_init__(self):
        if not re.fullmatch(r"v(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}", self.tag):
            raise ValueError("TAG must be a stable vMAJOR.MINOR.PATCH")
        if not re.fullmatch(r"[1-9][0-9]*", self.build):
            raise ValueError("BUILD must be a positive decimal integer")
        if not re.fullmatch(r"[0-9a-f]{40}", self.commit):
            raise ValueError("COMMIT must be a full lowercase commit SHA")

    @property
    def version(self):
        return self.tag[1:]


def build_order(value):
    # Compare canonical decimal strings numerically without SQLite integer overflow.
    return len(value), value


def reserve(ledger, inputs, *, published_watermark):
    """Use one authoritative ledger; the caller supplies the verified live watermark.

    An exact retry reuses its reservation, not permission to publish. Promotion
    must independently recheck the live watermark under its publication lock.
    """
    if not re.fullmatch(r"0|[1-9][0-9]*", published_watermark):
        raise ValueError("invalid published build watermark")
    with closing(sqlite3.connect(ledger)) as db, db:
        db.execute("BEGIN IMMEDIATE")
        db.execute("CREATE TABLE IF NOT EXISTS reservations ("
                   "tag TEXT PRIMARY KEY, build TEXT NOT NULL UNIQUE, sha TEXT NOT NULL)")
        row = db.execute("SELECT build, sha FROM reservations WHERE tag = ?", (inputs.tag,)).fetchone()
        if row is not None:
            if row != (inputs.build, inputs.commit):
                raise ValueError("TAG is already reserved with a different BUILD or COMMIT")
            return inputs
        latest = db.execute("SELECT build FROM reservations ORDER BY length(build) DESC, build DESC LIMIT 1").fetchone()
        watermark = max(published_watermark, latest[0] if latest else "0", key=build_order)
        if build_order(inputs.build) <= build_order(watermark):
            raise ValueError("BUILD must exceed the build watermark")
        db.execute("INSERT INTO reservations VALUES (?, ?, ?)", (inputs.tag, inputs.build, inputs.commit))
    return inputs


def check_build(inputs, name, version, build):
    if version != inputs.version or build != inputs.build:
        raise ValueError(f"{name}: wrong TAG or BUILD; expected {inputs.version} / {inputs.build}, got {version} / {build}")


def check_bundle_builds(inputs, metadata):
    for name in ("Halo", "HaloSpeech", "HaloLLM"):
        if name not in metadata:
            raise ValueError(f"{name}: missing bundle metadata")
        info = metadata[name]
        check_build(inputs, name, info.get("CFBundleShortVersionString"), info.get("CFBundleVersion"))


def check_update_build(inputs, item):
    """Check the parsed Sparkle version fields of the candidate appcast item."""
    check_build(inputs, "appcast", item.get("shortVersionString"), item.get("version"))


def digest(stream):
    hashed = hashlib.sha256()
    for block in iter(lambda: stream.read(1024 * 1024), b""):
        hashed.update(block)
    return hashed.hexdigest()


@dataclass(frozen=True)
class SourceReceipt:
    inputs: ReleaseInputs
    lock_sha256: str
    xcode: str
    metal: str

    def __post_init__(self):
        if not re.fullmatch(r"[0-9a-f]{64}", self.lock_sha256) or not self.xcode.strip() or not self.metal.strip():
            raise ValueError("incomplete source receipt")


@dataclass(frozen=True)
class ArtifactReceipt:
    source: SourceReceipt
    feed_url: str
    public_key: str
    dmg_sha256: str
    feed_sha256: str


def artifact_receipt(source, feed_url, public_key, dmg, feed):
    # The caller supplies trust metadata already inspected from the candidate.
    # Hashes bind bytes; they do not prove signatures, approval or promotability.
    if not feed_url.strip() or not public_key.strip():
        raise ValueError("incomplete artifact receipt trust metadata")
    with dmg.open("rb") as image, feed.open("rb") as appcast:
        return ArtifactReceipt(source, feed_url, public_key, digest(image), digest(appcast))


def check_receipts(source, feed_url, public_key, dmg, feed, expected_source, expected_artifacts):
    if source != expected_source:
        raise ValueError("source receipt does not match verified inputs")
    if artifact_receipt(source, feed_url, public_key, dmg, feed) != expected_artifacts:
        raise ValueError("artifact receipt does not match the candidate")
