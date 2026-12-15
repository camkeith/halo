"""Check synthetic candidate approvals and evidence bindings without authorizing a release."""

import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import sys

if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))

from release_inputs import ArtifactReceipt, ReleaseInputs, SourceReceipt, check_bundle_builds, check_receipts
from release_lanes import HALO_BUNDLES


GATES = ("legal", "qa")
LEGAL_DOCUMENTS = {"privacy.md", "terms.md"}


def read_object(path, decode):
    try:
        data = path.read_bytes()
        value = decode(data)
    except (OSError, ValueError, plistlib.InvalidFileException):
        raise ValueError(f"cannot read {path.name}") from None
    if not isinstance(value, dict):
        raise ValueError(f"expected an object in {path.name}")
    return value, data


def source_receipt(data):
    return SourceReceipt(ReleaseInputs(**data["inputs"]), data["lock_sha256"], data["xcode"], data["metal"])


def is_digest(value):
    return isinstance(value, str) and re.fullmatch(r"[0-9a-f]{64}", value) is not None


def gate_record(directory, gate, record, status):
    name = f"{gate}-{record}.json"
    payload, data = read_object(directory / name, json.loads)
    if (type(payload.get("schema")) is not int or payload["schema"] != 1
            or payload.get("gate") != gate or payload.get("status") != status):
        raise ValueError(f"invalid {name}: expected {status} {gate} record")
    return payload, data


def verify_fixture(directory, gates):
    source = source_receipt(read_object(directory / "source-receipt.json", json.loads)[0])
    metadata = {name: read_object(directory / "Halo.app" / location / "Contents/Info.plist", plistlib.loads)[0]
                for name, (location, _) in HALO_BUNDLES.items()}
    check_bundle_builds(source.inputs, metadata)
    feed_url = metadata["Halo"].get("SUFeedURL")
    public_key = metadata["Halo"].get("SUPublicEDKey")
    if not isinstance(feed_url, str) or not isinstance(public_key, str):
        raise ValueError("incomplete embedded trust metadata")

    checked = None
    for gate in gates:
        approval, _ = gate_record(directory, gate, "approval", "approved")
        evidence, data = gate_record(directory, gate, "evidence", "passed")
        if hashlib.sha256(data).hexdigest() != approval.get("evidence_sha256"):
            raise ValueError(f"{gate}: evidence digest does not match approval")
        for record in (approval, evidence):
            binding = record["binding"]
            expected_source = source_receipt(binding["source"])
            expected = ArtifactReceipt(expected_source, binding["feed_url"], binding["public_key"],
                                       binding["dmg_sha256"], binding["feed_sha256"])
            if checked != expected:
                check_receipts(source, feed_url, public_key, directory / "Halo.dmg", directory / "appcast.xml",
                               expected_source, expected)
                checked = expected
        if gate == "legal":
            hashes = evidence.get("legal_hashes", {})
            canonical, mounted = hashes.get("canonical"), hashes.get("mounted")
            if (not isinstance(canonical, dict) or canonical.keys() != LEGAL_DOCUMENTS
                    or not all(map(is_digest, canonical.values())) or canonical != mounted):
                raise ValueError("canonical and mounted legal hashes do not match")
    return checked


def main():
    try:
        gate = os.environ.get("GATE", "")
        if gate and gate not in GATES:
            raise ValueError("unknown approval gate; choose legal, qa or leave GATE unset for both")
        mode = os.environ.get("MODE", "")
        if mode == "":
            raise ValueError("trusted live approval inputs are not registered")
        if mode != "fixture":
            raise ValueError("unknown approval mode")
        directory = os.environ.get("RELEASE_DIR")
        if not directory:
            raise ValueError("RELEASE_DIR is required")
        verify_fixture(Path(directory), (gate,) if gate else GATES)
    except (KeyError, TypeError, AttributeError):
        print("release-verify-approval: malformed approval input", file=sys.stderr)
        return 1
    except (OSError, ValueError) as error:
        print(f"release-verify-approval: {error}", file=sys.stderr)
        return 1
    print(f"ok release-verify-approval: {gate or 'full'} fixture verified; no release authorization")
    return 0


if __name__ == "__main__":
    sys.exit(main())