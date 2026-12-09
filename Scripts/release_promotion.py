"""Read-only promotion admission against synthetic evidence. No publisher."""

import json
import os
from pathlib import Path
import re
import sys

if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))

from release_approval import GATES, read_object, verify_fixture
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


def check_fixture(directory):
    request, _ = read_object(directory / "promotion-request.json", json.loads)
    if (request.get("event") != "workflow_dispatch" or request.get("protected_tag") is not True
            or request.get("environment_approved") is not True):
        raise ValueError("expected a protected stable-tag dispatch with environment approval")
    approved = verify_fixture(directory, GATES)
    inputs = approved.source.inputs
    if (request.get("tag"), request.get("commit")) != (inputs.tag, inputs.commit):
        raise ValueError("dispatch tag or commit differs from the approval")
    live = promotion_state(read_object(directory / "promotion-live.json", json.loads)[0])
    if promotion_state(request.get("expected")) != live:
        raise ValueError("live generation or build watermark changed")
    if build_order(inputs.build) <= build_order(live[1]):
        raise ValueError("candidate build must exceed the live watermark")


def main():
    try:
        if os.environ.get("MODE") != "fixture":
            raise ValueError("trusted live promotion is not registered")
        directory = os.environ.get("RELEASE_DIR")
        if not directory:
            raise ValueError("RELEASE_DIR is required")
        check_fixture(Path(directory))
    except (KeyError, TypeError, AttributeError):
        print("release-promote: malformed candidate input", file=sys.stderr)
        return 1
    except (OSError, ValueError) as error:
        print(f"release-promote: {error}", file=sys.stderr)
        return 1
    print("ok release-promote: promotion admission fixture only; nothing published")
    return 0


if __name__ == "__main__":
    sys.exit(main())