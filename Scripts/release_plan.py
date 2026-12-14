"""Plan a local non-promotable candidate against an explicit fixture ledger."""

import json
import os
from pathlib import Path
import sqlite3
import sys

if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))

from release_inputs import ReleaseInputs, reserve

def fixture_plan(candidate):
    return {
        "mode": "fixture", "promotable": False,
        "tag": candidate.tag, "build": candidate.build, "commit": candidate.commit,
        "bundle_settings": {"MARKETING_VERSION": candidate.version, "CURRENT_PROJECT_VERSION": candidate.build},
        "appcast": {"shortVersionString": candidate.version, "version": candidate.build},
    }

def main():
    try:
        if os.environ.get("MODE") != "fixture":
            raise ValueError("only fixture mode is available")
        ledger = os.environ.get("RELEASE_LEDGER")
        if not ledger:
            raise ValueError("RELEASE_LEDGER is required")
        inputs = ReleaseInputs(*(os.environ.get(key, "") for key in ("TAG", "BUILD", "COMMIT")))
        # This watermark is synthetic. The live publisher must independently verify its own.
        candidate = reserve(ledger, inputs, published_watermark=os.environ.get("PUBLISHED_WATERMARK", ""))
    except (OSError, ValueError, sqlite3.Error) as error:
        sys.exit(f"release-plan: {error}")

    print(json.dumps(fixture_plan(candidate), sort_keys=True))


if __name__ == "__main__":
    main()
