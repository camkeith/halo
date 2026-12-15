"""Synthetic promotion admission and transaction rehearsal. No remote publisher."""

import hashlib
import json
import os
from pathlib import Path
import re
import sys
from threading import Lock
from uuid import uuid4

if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))

from release_approval import GATES, read_object, verify_fixture
from release_appcast import approved_enclosure
from release_inputs import build_order


def promotion_state(data):
    if not isinstance(data, dict) or "generation" not in data:
        raise ValueError("invalid promotion state")
    generation = data["generation"]
    watermark = data.get("build_watermark")
    if ((generation is not None and (not isinstance(generation, str) or not generation.strip()))
            or not isinstance(watermark, str) or not re.fullmatch(r"0|[1-9][0-9]*", watermark)):
        raise ValueError("invalid promotion state")
    return generation, watermark


def fixture_candidate(directory):
    request, _ = read_object(directory / "promotion-request.json", json.loads)
    if (request.get("event") != "workflow_dispatch" or request.get("protected_tag") is not True
            or request.get("environment_approved") is not True):
        raise ValueError("expected a protected stable-tag dispatch with environment approval")
    approved = verify_fixture(directory, GATES)
    inputs = approved.source.inputs
    if (request.get("tag"), request.get("commit")) != (inputs.tag, inputs.commit):
        raise ValueError("dispatch tag or commit differs from the approval")
    expected = request.get("expected")
    state = promotion_state(expected)
    return approved, state, expected.get("prior_feed_sha256")


def fixture_live_state(directory):
    return promotion_state(read_object(directory / "promotion-live.json", json.loads)[0])


def check_state(expected, live, build):
    if expected != live:
        raise ValueError("live generation or build watermark changed")
    if build_order(build) <= build_order(live[1]):
        raise ValueError("candidate build must exceed the live watermark")


class FixturePromotionStore:
    """Process-local stand-in. Mutate only under locked(), except fixture setup."""

    def __init__(self, generation, watermark, feed=None):
        self._lock = Lock()
        self._state = (generation, watermark)
        self._assets = {}
        self.feed = feed

    def locked(self):
        return self._lock

    def state(self):
        return self._state

    def create_asset(self, tag, data):
        # An exact retry can reuse the existing bytes but never rewrite them.
        if self._assets.setdefault(tag, data) != data:
            raise ValueError("same-tag asset already exists with different bytes")

    def read_asset(self, tag):
        return self._assets[tag]

    def read_feed(self):
        return self.feed

    def compare_and_swap_feed(self, expected, build, feed):
        check_state(expected, self.state(), build)
        generation = uuid4().hex
        self.feed = feed
        self._state = (generation, build)
        return generation

    def restore_feed(self, owned_state, prior_feed):
        if self.state() != owned_state:
            raise ValueError("feed rollback refused: live generation or build watermark changed")
        # Restoring bytes is a new generation, not a rewind of the build counter.
        generation = None if prior_feed is None else uuid4().hex
        self.feed = prior_feed
        self._state = (generation, owned_state[1])


def fixture_artifacts(directory, approved):
    dmg = (directory / "Halo.dmg").read_bytes()
    feed = (directory / "appcast.xml").read_bytes()
    # Check the exact bytes returned to the caller, not earlier reads.
    if (hashlib.sha256(dmg).hexdigest() != approved.dmg_sha256
            or hashlib.sha256(feed).hexdigest() != approved.feed_sha256):
        raise ValueError("artifact receipt does not match the candidate")
    approved_enclosure(feed, approved.source.inputs, len(dmg))
    return dmg, feed


def promote_fixture(directory, store):
    approved, expected, prior_digest = fixture_candidate(directory)
    inputs = approved.source.inputs
    dmg, feed = fixture_artifacts(directory, approved)
    with store.locked():
        check_state(expected, store.state(), inputs.build)
        # Retain the seeded verified bytes, not the potentially faulty served readback.
        prior_feed = store.feed
        if (expected[0] is None) != (prior_feed is None):
            raise ValueError("prior feed bytes do not match live feed presence")
        if prior_feed is None:
            if prior_digest is not None:
                raise ValueError("prior feed digest must be absent when there is no live generation")
        else:
            if not isinstance(prior_digest, str) or not re.fullmatch(r"[0-9a-f]{64}", prior_digest):
                raise ValueError("expected prior feed SHA-256 must be 64 lowercase hex digits")
            if hashlib.sha256(prior_feed).hexdigest() != prior_digest:
                raise ValueError("prior feed digest does not match the expected generation")
        store.create_asset(inputs.tag, dmg)
        served = store.read_asset(inputs.tag)
        if len(served) != len(dmg) or hashlib.sha256(served).hexdigest() != approved.dmg_sha256:
            raise ValueError("asset readback length or digest does not match the candidate")
        generation = store.compare_and_swap_feed(expected, inputs.build, feed)
        try:
            if store.read_feed() != feed:
                raise ValueError("feed readback does not match the candidate")
        except (OSError, ValueError) as error:
            store.restore_feed((generation, inputs.build), prior_feed)
            raise ValueError("feed readback failed; prior feed restored") from error
        return generation


def main():
    try:
        mode = os.environ.get("MODE")
        if mode not in ("fixture", "fixture-transaction"):
            raise ValueError("trusted live promotion is not registered")
        directory = os.environ.get("RELEASE_DIR")
        if not directory:
            raise ValueError("RELEASE_DIR is required")
        candidate = Path(directory)
        if mode == "fixture":
            approved, expected, _ = fixture_candidate(candidate)
            fixture_artifacts(candidate, approved)
            check_state(expected, fixture_live_state(candidate), approved.source.inputs.build)
            result = "promotion admission fixture only; nothing published"
        else:
            generation, watermark = fixture_live_state(candidate)
            prior_feed = None if generation is None else (candidate / "promotion-live-appcast.xml").read_bytes()
            store = FixturePromotionStore(generation, watermark, prior_feed)
            promote_fixture(candidate, store)
            result = "fixture transaction verified; nothing published remotely"
    except (KeyError, TypeError, AttributeError):
        print("release-promote: malformed candidate input", file=sys.stderr)
        return 1
    except (OSError, ValueError) as error:
        print(f"release-promote: {error}", file=sys.stderr)
        return 1
    print(f"ok release-promote: {result}")
    return 0


if __name__ == "__main__":
    sys.exit(main())