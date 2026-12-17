from pathlib import Path
import tempfile
import unittest

from workflow_guard import LINT_RECIPE, ROOT, SYNTHETIC_STEP, make_problems, problems, workflow_problems


class WorkflowGuardTests(unittest.TestCase):
    def test_checked_in_entries(self):
        self.assertEqual(list(problems(ROOT)), [])
        ci = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")
        self.assertEqual([line.strip() for line in ci.splitlines()].count(SYNTHETIC_STEP), 1)

    def test_private_and_parameterized_invocations(self):
        for command in (
            "make brain-local",
            'target=brain-local; make "$target"',
            "./Halo -HaloBrainLocal",
            "make brain-check CORPUS=R",
            "make brain-check --input=questions.jsonl",
            "make brain-${{ inputs.corpus }}",
            "make ${{ inputs.target }}",
            "make -- ${{ inputs.target }}",
            "python3 Evals/brain/paired.py --corpus R",
        ):
            with self.subTest(command=command):
                self.assertEqual(len(list(workflow_problems("fixture", "- run: " + command))), 1)

    def test_unrelated_targets_are_allowed(self):
        workflow = """- run: make bench-check
- run: make release-plan MODE=fixture RELEASE_LEDGER="$RUNNER_TEMP/ledger"
- run: ${HALO_SLOT:+"$HALO_SLOT" gui} make test
- run: python score.py --corpus benchmark
"""
        self.assertEqual(list(workflow_problems("fixture", workflow)), [])

    def test_make_alias_and_modified_recipe_are_rejected(self):
        make = (ROOT / "Makefile").read_text(encoding="utf-8")
        for extra in ("private-check: brain-local", "TASK = brain-local", "other: brain-check"):
            with self.subTest(extra=extra):
                self.assertTrue(list(make_problems(make + "\n" + extra + "\n")))
        modified = make.replace("-s Evals/brain", "-s Evals/brain $(EXTRA_ARGS)")
        self.assertTrue(list(make_problems(modified)))
        omitted = make.replace(LINT_RECIPE + "\n", "")
        self.assertIn("Makefile: lint must run the benchmark workflow guard", list(make_problems(omitted)))

    def test_both_yaml_extensions_and_referenced_composite_actions(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            workflow = root / ".github/workflows"
            action = root / "Scripts/check"
            workflow.mkdir(parents=True)
            action.mkdir(parents=True)
            (root / "Makefile").write_bytes((ROOT / "Makefile").read_bytes())
            self.assertIn(".github/workflows/ci.yml: expected one synthetic benchmark step", list(problems(root)))
            (workflow / "ci.yml").write_text(SYNTHETIC_STEP + "\n", encoding="utf-8")
            (workflow / "one.yml").write_text("- run: make brain-local\n", encoding="utf-8")
            (workflow / "two.yaml").write_text("- uses: './Scripts/check'\n", encoding="utf-8")
            (action / "action.yml").write_text("- run: make brain-check INPUT=private\n", encoding="utf-8")
            (action / "action.yaml").write_text("- run: ./Halo -HaloBrainLocal\n", encoding="utf-8")
            self.assertEqual(
                {problem.split(":", 1)[0] for problem in problems(root)},
                {".github/workflows/one.yml", "Scripts/check/action.yml", "Scripts/check/action.yaml"},
            )
