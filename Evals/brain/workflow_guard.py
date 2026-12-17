"""Lint the synthetic-only benchmark entry point in checked-in CI configuration."""
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[2]
SYNTHETIC_STEP = "- run: make brain-check"
SYNTHETIC_RECIPE = "\t$(PYTHON) -I -B -m unittest discover -s Evals/brain"
LINT_RECIPE = "\t$(PYTHON) -I -B Evals/brain/workflow_guard.py || status=1; \\"
BRAIN_REFERENCE = re.compile(
    r"\bbrain[-_][\w-]*|\bEvals[/\\]brain\b|\bCorpus[_-]R\b|(?<!\w)--corpus[ =]+['\"]?(?:r|real)\b|(?<!\w)-HaloBrain\w*",
    re.IGNORECASE,
)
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


def workflow_problems(path, text):
    for number, line in enumerate(text.splitlines(), 1):
        statement = line.strip()
        if statement.startswith("#") or statement == SYNTHETIC_STEP:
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

    # A second recipe or alias can otherwise route a different workflow target to evaluation.
    for number, line in enumerate(lines, 1):
        if (number in (index + 1, index + 2) or line.lstrip().startswith("#")
                or (line == LINT_RECIPE and lint_start + 2 <= number <= lint_start + 1 + len(lint_lines))):
            continue
        if BRAIN_REFERENCE.search(line) and not (
            "brain-check" in line.split()
            and not BRAIN_REFERENCE.search(line.replace("brain-check", ""))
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
