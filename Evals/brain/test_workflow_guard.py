from pathlib import Path
import tempfile
import unittest

from workflow_guard import (
    ADD_RECIPE, LINT_RECIPE, MANUAL_RECIPES, NIGHTLY, NIGHTLY_RECIPE, NIGHTLY_STEP, NIGHTLY_SWITCH, REFUSE_CI, ROOT,
    SCORE_RECIPE, SYNTHETIC_STEP, make_problems, problems, workflow_problems)


def makefile():
    """The checked-in Makefile with each recipe that a person starts, whether or not it is there already."""
    make = (ROOT / "Makefile").read_text(encoding="utf-8").rstrip("\n") + "\n"
    for recipe in MANUAL_RECIPES:
        if "\n" + recipe[0] + "\n" not in make:
            make += "\n" + "\n".join(recipe) + "\n"
    return make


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
            "make retrieval-eval-local",
            "make retrieval-eval-add < questions.jsonl",
            "open Halo.app --args -HaloRetrievalEval /tmp/scores.json",
            "Halo -HaloRetrievalEvalAdd YES",
            "make corpus-s-nightly",
            "TEST_RUNNER_HALO_CORPUS_S=/tmp make test",
        ):
            with self.subTest(command=command):
                self.assertEqual(len(list(workflow_problems("fixture", "- run: " + command))), 1)

    def test_the_nightly_run_is_off_and_takes_no_parameter(self):
        text = (ROOT / NIGHTLY).read_text(encoding="utf-8")
        self.assertEqual(list(workflow_problems(str(NIGHTLY), text)), [])
        changes = {
            "always on": text.replace(NIGHTLY_SWITCH, "if: github.repository == 'camkeith/halo'"),
            "on when unset": text.replace("== 'on'", "!= 'off'"),
            "no switch": text.replace("    " + NIGHTLY_SWITCH + "\n", ""),
            "a second job": text + "  other:\n    runs-on: ubuntu-latest\n",
            "an input": text.replace("  workflow_dispatch:\n", "  workflow_dispatch:\n    inputs:\n      corpus:\n"),
            "every push": text.replace("  workflow_dispatch:\n", "  workflow_dispatch:\n  push:\n"),
            "another command": text + "      - run: make test\n",
            "a private run": text.replace("make corpus-s-nightly", "make retrieval-eval-local"),
            "a chosen target": text.replace("make corpus-s-nightly", "make ${{ vars.TARGET }}"),
            "an expression": text.replace("    env:\n", "    env:\n      CORPUS: ${{ vars.CORPUS }}\n"),
            "an extra argument": text.replace("make corpus-s-nightly", "make corpus-s-nightly CORPUS=R"),
            "no run": text.replace("      " + NIGHTLY_STEP + "\n", ""),
            "a multi-line command": text + "      - run: |\n          make retrieval-eval-local\n",
        }
        for name, changed in changes.items():
            with self.subTest(name=name):
                self.assertNotEqual(changed, text)
                self.assertTrue(list(workflow_problems(str(NIGHTLY), changed)))
        # The same step in any other workflow is refused.
        self.assertTrue(list(workflow_problems(".github/workflows/ci.yml", NIGHTLY_STEP)))

    def test_targets_a_person_starts_keep_their_recipe(self):
        make = makefile()
        self.assertEqual(list(make_problems(make)), [])
        for recipe in (NIGHTLY_RECIPE, SCORE_RECIPE, ADD_RECIPE):
            name = recipe.split(":")[0]
            first = recipe.splitlines()[1]
            for problem, changed in {
                "an extra line": make.replace(recipe, recipe + "\n\t@true"),
                "a changed line": make.replace(first, first + " ", 1),
                "a second recipe": make + f"\n{name}:\n\t@true\n",
                "an alias": make + f"\nprivate: {name}\n",
                "a variable": make + f"\nTASK = {name}\n",
            }.items():
                with self.subTest(target=name, problem=problem):
                    self.assertNotEqual(changed, make)
                    self.assertTrue(list(make_problems(changed)))
            listed = make + f"\n.PHONY: brain-check {name}\n"
            self.assertEqual(list(make_problems(listed)), [])
        # The owner's library is refused twice in CI: by make, and by the app before it opens anything.
        for recipe in (SCORE_RECIPE, ADD_RECIPE):
            self.assertIn(REFUSE_CI, recipe)
            self.assertTrue(list(make_problems(make.replace(recipe, recipe.replace(REFUSE_CI + "\n", "")))))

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
