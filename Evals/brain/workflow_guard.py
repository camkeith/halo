"""Lint the synthetic-only benchmark entry point in checked-in CI configuration."""
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[2]
SYNTHETIC_STEP = "- run: make brain-check"
SYNTHETIC_RECIPE = "\t$(PYTHON) -I -B -m unittest discover -s Evals/brain"
LINT_RECIPE = "\t$(PYTHON) -I -B Evals/brain/workflow_guard.py || status=1; \\"
BRAIN_REFERENCE = re.compile(
    r"\bbrain[-_][\w-]*|\bEvals[/\\]brain\b|\bCorpus[_-]R\b|(?<!\w)--corpus[ =]+['\"]?(?:r|real)\b|(?<!\w)-HaloBrain\w*"
    r"|\bretrieval[-_]eval[-_](?:local|add)\b|(?<!\w)-HaloRetrievalEval\w*|\bcorpus[-_]s[-_]nightly\b|HALO_CORPUS_S\w*",
    re.IGNORECASE,
)

# The nightly run of the synthetic corpus: off until the owner sets the variable, one job, and these commands only.
NIGHTLY = Path(".github/workflows/retrieval-nightly.yml")
NIGHTLY_SWITCH = "if: github.repository == 'camkeith/halo' && vars.HALO_RETRIEVAL_NIGHTLY == 'on'"
NIGHTLY_STEP = '- run: ${HALO_SLOT:+"$HALO_SLOT" gui} make corpus-s-nightly'
NIGHTLY_RUNS = {"- run: git clean -ffdx -e /build -e /.spm -e /.tools", "- run: make bootstrap", NIGHTLY_STEP}
# Targets that a person or the nightly run starts. Each has exactly this recipe, and nothing else may name it.
NIGHTLY_RECIPE = """\
corpus-s-nightly:
\trm -rf build/corpus-s
\t@status=0; for model in Qwen3.5-4B-MLX-4bit Qwen3.5-9B-4bit; do \\
\t\tTEST_RUNNER_HALO_CORPUS_S="$(CURDIR)/build/corpus-s/$$model" \\
\t\t\tTEST_RUNNER_HALO_CORPUS_S_MODEL="mlx-community/$$model" \\
\t\t\t$(PYTHON) -I -B Scripts/prepare-mlx-build.py test "$(CONFIG)" "$(DERIVED)" $(XCODEBUILD_FLAGS) \\
\t\t\tSWIFT_OPTIMIZATION_LEVEL=-O -only-testing:HaloAppTests/CorpusSEvalTests || exit 2; \\
\t\t$(PYTHON) -E -s -B Evals/brain/paired.py --baseline "build/corpus-s/$$model/baseline.jsonl" \\
\t\t\t--candidate "build/corpus-s/$$model/candidate.jsonl" || status=1; \\
\tdone; exit $$status"""
REFUSE_CI = '\t@if [ -n "$(CI)$(GITHUB_ACTIONS)" ]; then echo "error: this reads the owner\'s library, never in CI" >&2; exit 2; fi'
# Standard input holds the owner's questions, so the build must not read it.
BUILD = "\t@$(MAKE) --no-print-directory build < /dev/null"
SCORE_RECIPE = f"""\
retrieval-eval-local:
{REFUSE_CI}
{BUILD}
\trm -rf build/retrieval-eval && mkdir -p build/retrieval-eval
\topen -W -n $(APP) --stdout "$(CURDIR)/build/retrieval-eval/run.log" \\
\t\t--args -HaloRetrievalEval "$(CURDIR)/build/retrieval-eval/scores.json"
\t@cat build/retrieval-eval/run.log build/retrieval-eval/scores.json"""
ADD_RECIPE = f"""\
retrieval-eval-add:
{REFUSE_CI}
{BUILD}
\t"$(APP)/Contents/MacOS/Halo" -HaloRetrievalEvalAdd YES"""
MANUAL_RECIPES = [recipe.splitlines() for recipe in (NIGHTLY_RECIPE, SCORE_RECIPE, ADD_RECIPE)]
DYNAMIC_MAKE = re.compile(r"\b(?:g?make)\s+(?:--\s+)?['\"]?\$")
LOCAL_ACTION = re.compile(r"""^\s*(?:-\s+)?uses:\s*['"]?\./([^\s'"#]+)""", re.MULTILINE)


def workflow_files(root):
    github = root / ".github"
    pending = [path for ext in ("yml", "yaml") for path in (github / "workflows").glob(f"*.{ext}")]
    pending += [path for name in ("action.yml", "action.yaml") for path in github.rglob(name)]
    seen = set()
    while pending:
        path = pending.pop().resolve()
        if path in seen or not path.is_relative_to(root) or not path.is_file():
            continue
        seen.add(path)
        text = path.read_text(encoding="utf-8")
        yield path, text
        for directory in LOCAL_ACTION.findall(text):
            pending.extend(root / directory / name for name in ("action.yml", "action.yaml"))


def nightly_problems(path, text):
    lines = [line.strip() for line in text.splitlines()]
    lines = [line for line in lines if line and not line.startswith("#")]
    if lines.count(NIGHTLY_SWITCH) != 1 or sum(line.startswith("runs-on:") for line in lines) != 1:
        yield f"{path}: expected one job behind the switch: {NIGHTLY_SWITCH}"
    if lines.count(NIGHTLY_STEP) != 1:
        yield f"{path}: expected one synthetic step: {NIGHTLY_STEP}"
    for line in lines:
        # An expression, an input, a second trigger or a command of its own could choose another corpus.
        if ("${{" in line or line in {"inputs:", "push:", "pull_request:", "pull_request_target:"}
                or (re.match(r"(?:-\s+)?run:", line) and line not in NIGHTLY_RUNS)):
            yield f"{path}: the nightly run takes no parameter and no other command: {line}"


def workflow_problems(path, text):
    if Path(path) == NIGHTLY:
        yield from nightly_problems(path, text)
    for number, line in enumerate(text.splitlines(), 1):
        statement = line.strip()
        if statement.startswith("#") or statement == SYNTHETIC_STEP:
            continue
        if Path(path) == NIGHTLY and statement == NIGHTLY_STEP:
            continue
        if BRAIN_REFERENCE.search(statement) or DYNAMIC_MAKE.search(statement):
            yield f"{path}:{number}: use the fixed synthetic step: {SYNTHETIC_STEP}"


def make_problems(text):
    lines = text.splitlines()
    targets = [index for index, line in enumerate(lines) if line.startswith("brain-check:")]
    if len(targets) != 1:
        yield "Makefile: expected one fixed brain-check target"
        return
    index = targets[0]
    if (lines[index] != "brain-check:" or lines[index + 1:index + 2] != [SYNTHETIC_RECIPE]
            or lines[index + 2:index + 3] != [""]):
        yield "Makefile: brain-check must use only the fixed synthetic recipe"

    lint_start = lines.index("lint:") if "lint:" in lines else len(lines)
    lint_lines = []
    for line in lines[lint_start + 1:]:
        if not line.startswith("\t"):
            break
        lint_lines.append(line)
    if lint_lines.count(LINT_RECIPE) != 1:
        yield "Makefile: lint must run the benchmark workflow guard"

    fixed = {index + 1, index + 2}
    names = {"brain-check"}
    for recipe in MANUAL_RECIPES:
        name = recipe[0].split(":")[0]
        starts = [i for i, line in enumerate(lines) if line.startswith(name + ":")]
        if not starts:
            continue
        end = starts[0] + len(recipe)
        if len(starts) != 1 or lines[starts[0]:end] != recipe or lines[end:end + 1] not in ([], [""]):
            yield f"Makefile: {name} must have only its fixed recipe"
            continue
        names.add(name)
        fixed.update(range(starts[0] + 1, end + 1))

    # A second recipe or alias can otherwise route a different workflow target to evaluation.
    for number, line in enumerate(lines, 1):
        if (number in fixed or line.lstrip().startswith("#")
                or (line == LINT_RECIPE and lint_start + 2 <= number <= lint_start + 1 + len(lint_lines))):
            continue
        left = " ".join(word for word in line.split() if word not in names)
        if BRAIN_REFERENCE.search(line) and not (
            not BRAIN_REFERENCE.search(left)
            and (line.startswith(".PHONY:") or is_phony_continuation(lines, number - 1))
        ):
            yield f"Makefile:{number}: unexpected benchmark target reference"


def is_phony_continuation(lines, index):
    while index and lines[index - 1].endswith("\\"):
        index -= 1
    return lines[index].startswith(".PHONY:")


def problems(root):
    root = root.resolve()
    ci = root / ".github/workflows/ci.yml"
    if (not ci.is_file() or [line.strip() for line in ci.read_text(encoding="utf-8").splitlines()]
            .count(SYNTHETIC_STEP) != 1):
        yield ".github/workflows/ci.yml: expected one synthetic benchmark step"
    for path, text in sorted(workflow_files(root)):
        yield from workflow_problems(path.relative_to(root), text)
    yield from make_problems((root / "Makefile").read_text(encoding="utf-8"))


def main():
    failures = list(problems(ROOT))
    for failure in failures:
        print(failure)
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
