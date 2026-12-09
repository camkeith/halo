"""Dispatch release acceptance to registered drivers and check receipt completeness."""

from dataclasses import dataclass
import json
import os
import sys
from typing import Callable, Iterable


# Groups of required checks, not a substitute for the live evidence in tasks 4.1, 4.3 and 6.x.
REQUIRED_CHECKS = {
    "offline-feasibility": ("feed-quiescence", "enclosure-quiescence", "restart-policy"),
    "accessibility": ("approved-controls", "offline-disabled-state"),
    "protected-storage": ("storage-protections", "backup-restore", "key-recovery", "peer-admission"),
    "install": ("clean-subject", "quarantined-offline-launch", "service-model-loads", "permissions-update"),
    "updates": (
        "offline-egress", "producer-receipts", "staging-upgrade", "signed-feed-rejections",
        "trust-rotation", "production-bytes",
    ),
    "performance": ("launch", "idle-cpu", "first-relocation"),
}


@dataclass(frozen=True)
class Driver:
    missing_prerequisites: Callable[[], Iterable[str]]
    run: Callable[[], object]


def run_acceptance(case, drivers):
    if case not in REQUIRED_CHECKS:
        raise ValueError(f"unknown acceptance case; choose one of: {', '.join(REQUIRED_CHECKS)}")
    driver = drivers.get(case)
    if driver is None:
        raise ValueError(f"{case}: no live driver registered")
    missing = tuple(driver.missing_prerequisites())
    if missing:
        raise ValueError(f"{case}: missing prerequisites: {', '.join(missing)}")
    receipt = driver.run()
    if (not isinstance(receipt, dict) or type(receipt.get("schema")) is not int or receipt["schema"] != 1
            or receipt.get("case") != case or receipt.get("status") != "passed"
            or receipt.get("checks") != dict.fromkeys(REQUIRED_CHECKS[case], "passed")):
        raise ValueError(f"{case}: incomplete receipt; expected a passing result for every required check")
    return receipt


# Live drivers are registered in code by the tasks that own their prerequisites.
# Never take a driver command or a purported acceptance receipt from the caller.
LIVE_DRIVERS: dict[str, Driver] = {}


def main():
    try:
        receipt = run_acceptance(os.environ.get("CASE", ""), LIVE_DRIVERS)
    except ValueError as error:
        print(f"release-acceptance: {error}", file=sys.stderr)
        return 2
    print(json.dumps(receipt, sort_keys=True))
    return 0


if __name__ == "__main__":
    sys.exit(main())
