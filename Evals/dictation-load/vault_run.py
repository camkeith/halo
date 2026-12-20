"""Run one opt-in Vault condition and preserve every receipt, including failed runs."""

import argparse
import hashlib
import json
import subprocess
import sys
import uuid
import wave
from pathlib import Path

CHECKER = Path(__file__).with_name("g0.py")
SAY = (
    ("3s", 48_000, "Um, the draft is ready for review."),
    (
        "6.5s",
        104_000,
        "Please move the review to Thursday and bring the budget notes. We can send the update after lunch.",
    ),
)


def fixtures(directory):
    directory.mkdir()
    entries = []
    for label, count, text in SAY:
        aiff = directory / f"{label}.aiff"
        decoded = directory / f"{label}-decoded.wav"
        payload = directory / f"{label}.wav"
        subprocess.run(["/usr/bin/say", "-r", "240", "-o", str(aiff), text], check=True)
        subprocess.run(
            ["/usr/bin/afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(aiff), str(decoded)],
            check=True,
        )
        with wave.open(str(decoded), "rb") as source:
            if (source.getnchannels(), source.getsampwidth(), source.getframerate()) != (1, 2, 16_000):
                raise ValueError("Unexpected synthesized fixture format")
            data = source.readframes(source.getnframes())
        missing = count * 2 - len(data)
        if missing < 0:
            raise ValueError(f"Synthesized {label} fixture exceeds its exact duration")
        with wave.open(str(payload), "wb") as target:
            target.setparams((1, 2, 16_000, count, "NONE", "not compressed"))
            target.writeframes(data + bytes(missing))
        entries.append(
            {"id": label, "path": payload.name, "sha256": hashlib.sha256(payload.read_bytes()).hexdigest()}
        )
        aiff.unlink()
        decoded.unlink()
    manifest = directory / "fixtures.json"
    manifest.write_text(json.dumps({"version": 1, "fixtures": entries}, indent=2) + "\n")
    return manifest


def run(args):
    root = args.root.resolve() / f"{args.mode}-{uuid.uuid4()}"
    root.mkdir(parents=True)
    print(f"Vault G0 receipts {root}", flush=True)
    status = {"mode": args.mode, "load": args.load, "pairs": args.pairs, "result": "incomplete"}
    plan = root / "plan.json"
    rows = root / "observations.jsonl"
    app_log = root / "application.log"
    try:
        manifest = Path(args.manifest).resolve(strict=True) if args.manifest else fixtures(root / "fixtures")
        with plan.open("wb") as output, (root / "plan-errors.log").open("wb") as errors:
            command = [
                sys.executable, "-I", str(CHECKER), "vault-plan", str(manifest), args.load, args.mode,
                str(args.pairs), str(rows),
            ]
            planned = subprocess.run(command, stdout=output, stderr=errors, check=False)
        status["planExit"] = planned.returncode
        if planned.returncode:
            return 1

        with (root / "build.log").open("wb") as build_log:
            build = subprocess.run(
                ["make", "--no-print-directory", "build", "BUILD_SETTINGS=SWIFT_OPTIMIZATION_LEVEL=-O"],
                stdout=build_log, stderr=subprocess.STDOUT, check=False,
            )
        status["buildExit"] = build.returncode
        if build.returncode:
            return 1

        print("When G0 Target appears, click its text area if needed and keep the window in front.", flush=True)
        lease = Path("/tmp/halo-slots")
        lease.mkdir(exist_ok=True)
        with (root / "launch.log").open("wb") as launch_log:
            command = [
                "/usr/bin/lockf", "-t", "300", "-k", str(lease / "gui-1.lock"),
                "/usr/bin/open", "-W", "-n", str(args.app.resolve()),
                "--stdout", str(app_log), "--args", "-HaloG0", str(plan),
            ]
            launched = subprocess.run(command, stdout=launch_log, stderr=subprocess.STDOUT, check=False)
        status["launchExit"] = launched.returncode
        status["appReportedDone"] = app_log.exists() and "g0 done" in app_log.read_text().splitlines()
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        status["error"] = str(error)
    finally:
        if status.get("planExit") == 0:
            with (root / "verdict.json").open("wb") as verdict, (root / "verdict-errors.log").open("wb") as errors:
                checked = subprocess.run(
                    [sys.executable, "-I", str(CHECKER), "vault-report", str(plan)],
                    stdout=verdict, stderr=errors, check=False,
                )
            status["reportExit"] = checked.returncode
        status["files"] = sorted(str(path.relative_to(root)) for path in root.rglob("*") if path.is_file())
        if status.get("launchExit") == 0 and status.get("appReportedDone") and status.get("reportExit") == 0:
            status["result"] = "passed"
        (root / "status.json").write_text(json.dumps(status, indent=2) + "\n")
    return 0 if status["result"] == "passed" else 1


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--load", required=True)
    parser.add_argument("--mode", required=True)
    parser.add_argument("--pairs", required=True, type=int)
    parser.add_argument("--root", type=Path, required=True)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--manifest")
    raise SystemExit(run(parser.parse_args()))
