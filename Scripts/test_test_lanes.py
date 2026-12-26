"""Tests of test_lanes.py: every suite runs exactly once, and a lane that ran nothing or failed never passes."""

import json
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import test_lanes  # noqa: E402

with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "test-shards.json")) as file:
    SHARDS = json.load(file)
BUNDLES = {"HaloAppTests", "HaloUITests", "HaloDataTests", *test_lanes.PACKAGES}


def runs(arguments, bundle, suite):
    """Whether xcodebuild runs `suite` with these arguments."""
    if f"-skip-testing:{bundle}/{suite}" in arguments:
        return False
    return f"-only-testing:{bundle}" in arguments or f"-only-testing:{bundle}/{suite}" in arguments


class TestLanes(unittest.TestCase):
    def test_every_suite_runs_once(self):
        hosted = {**test_lanes.lanes("app-1", SHARDS), **test_lanes.lanes("app-2", SHARDS),
                  **test_lanes.lanes("packages", SHARDS)}
        for plan in (test_lanes.lanes("all", SHARDS), hosted):
            for bundle in BUNDLES:
                named = [suite for suites in SHARDS.get(bundle, []) for suite in suites]
                self.assertEqual(len(named), len(set(named)))
                for suite in [*named, "ASuiteWrittenTomorrow"]:
                    self.assertEqual(sum(runs(a, bundle, suite) for a in plan.values()), 1, f"{bundle}/{suite}")

    def test_the_lanes_name_every_bundle_of_the_scheme(self):
        with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "project.yml")) as file:
            scheme = file.read().split("\nschemes:\n")[1].split("\n    test:\n")[1].split("\n      # ")[0]
        listed = {line.split("- ")[1].split("/")[-1] for line in scheme.splitlines() if "- " in line}
        self.assertEqual(listed, BUNDLES)

    def test_the_windows_run_alone_and_last(self):
        for part in ("all", "app-1", "app-2", "packages"):
            plan = test_lanes.lanes(part, SHARDS)
            waves = test_lanes.waves(plan)
            self.assertEqual(sorted(name for wave in waves for name in wave), sorted(plan))
        self.assertEqual(test_lanes.waves(test_lanes.lanes("all", SHARDS))[-1], ["windows"])

    def test_only_a_passed_lane_passes(self):
        passed = {"result": "Passed", "passedTests": 3, "failedTests": 0}
        self.assertIsNone(test_lanes.problem(0, passed))
        for status, summary in [(65, passed), (0, {}), (0, {**passed, "passedTests": 0}),
                                (0, {**passed, "failedTests": 1}), (0, {**passed, "result": "Failed"})]:
            self.assertIsNotNone(test_lanes.problem(status, summary))


if __name__ == "__main__":
    unittest.main()
