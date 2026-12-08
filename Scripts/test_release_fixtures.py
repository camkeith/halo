"""Synthetic checks for the release fixture gate. No app or release inputs."""

import unittest

from release_fixtures import suite_problems


class FixtureGateTests(unittest.TestCase):
    def test_unknown_suite(self):
        self.assertEqual(suite_problems("not-a-suite", {}), ["unknown suite: not-a-suite"])

    def test_missing_case(self):
        problems = suite_problems("harness", {})
        self.assertIn(f"{self.id()}: missing", problems)

    def test_skipped_case(self):
        case = self.id()
        self.assertIn(f"{case}: skipped", suite_problems("harness", {case: "skipped"}))

    def test_failed_case(self):
        case = self.id()
        self.assertIn(f"{case}: failed", suite_problems("harness", {case: "failed"}))

    def test_complete_passing_suite(self):
        results = {
            "test_release_fixtures.FixtureGateTests.test_unknown_suite": "passed",
            "test_release_fixtures.FixtureGateTests.test_missing_case": "passed",
            "test_release_fixtures.FixtureGateTests.test_skipped_case": "passed",
            "test_release_fixtures.FixtureGateTests.test_failed_case": "passed",
            "test_release_fixtures.FixtureGateTests.test_complete_passing_suite": "passed",
        }
        self.assertEqual(suite_problems("harness", results), [])
