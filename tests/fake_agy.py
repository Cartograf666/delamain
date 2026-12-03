#!/usr/bin/env python3
"""Antigravity CLI (agy) stand-in for tests/t_agy_review.sh and t_reviewers_second.sh: no model, no network.

`models`: appends its working directory to $FAKE_AGY_DIR/models.log and its pid to models.pids; with $FAKE_AGY_MODELS_CHILD
it starts a long-running child of its own first (agy 1.5.21 starts `security`) and records that pid too; with
$FAKE_AGY_MODELS_HANG it then sits there (the list only; the quota panel is not affected). It prints $FAKE_AGY_MODELS (default
fixtures/agy-models-1.5.21.txt, what agy 1.5.21 printed), with the header on stderr as the real one does. With
$FAKE_AGY_MODELS_EXIT it fails the way the real one does with no network (nothing on stdout, that exit code); with
$FAKE_AGY_HANG it sits there.

Headless (`-p`): appends one record per call to $FAKE_AGY_DIR/calls.jsonl (argv, HOME, cwd and the settings.json the call
sees under that HOME, and its PATH, HOME and GIT_* variables) and answers with entry N of the list in $FAKE_AGY_DIR/scenario.json (the last entry once the list is
used up): {"json": {...agy's JSON...}, "exit": 0, "sleep": 0, "raw": "text printed instead of the JSON",
"ignore_term": true (ignores SIGTERM)}.
Interactive (no `-p`): appends to interactive.log (and its pid to interactive.pids) and draws what the real CLI draws for /usage, read from
$FAKE_AGY_PANEL (a file; without it the stand-in exits at once, which is how agy looks when it cannot be read) and stays
up for $FAKE_AGY_STAY seconds (default 0.3; the real one stays until it is killed); with $FAKE_AGY_HANG it prints nothing
and sits there; $FAKE_AGY_PANEL_HANG does that to the panel only.
"""
import json
import os
import signal
import subprocess
import sys
import time
from pathlib import Path

state = Path(os.environ["FAKE_AGY_DIR"])
args = sys.argv[1:]

if args == ["models"]:
    with open(state / "models.log", "a") as log:
        log.write(os.getcwd() + "\n")
    pids = [os.getpid()]
    if os.environ.get("FAKE_AGY_MODELS_CHILD"):
        pids.append(subprocess.Popen(["sleep", "300"]).pid)
    with open(state / "models.pids", "a") as log:
        log.write("".join(f"{pid}\n" for pid in pids))
    print("Fetching available models...", file=sys.stderr, flush=True)
    if os.environ.get("FAKE_AGY_HANG") or os.environ.get("FAKE_AGY_MODELS_HANG"):
        time.sleep(300)
        sys.exit(0)
    if os.environ.get("FAKE_AGY_MODELS_EXIT"):
        print("Error: timed out waiting for available models", file=sys.stderr)
        sys.exit(int(os.environ["FAKE_AGY_MODELS_EXIT"]))
    listing = os.environ.get("FAKE_AGY_MODELS") or Path(__file__).resolve().parent / "fixtures" / "agy-models-1.5.21.txt"
    sys.stdout.write(Path(listing).read_text())
    sys.exit(0)

if "-p" not in args:
    with open(state / "interactive.log", "a") as log:
        log.write("started\n")
    with open(state / "interactive.pids", "a") as log:
        log.write(f"{os.getpid()}\n")
    if os.environ.get("FAKE_AGY_HANG") or os.environ.get("FAKE_AGY_PANEL_HANG"):
        time.sleep(300)
        sys.exit(0)
    panel = os.environ.get("FAKE_AGY_PANEL")
    if not panel or not Path(panel).is_file():
        sys.exit(1)
    sys.stdout.write("\x1b[2J\x1b[1mAntigravity\x1b[0m  ? for shortcuts\n")
    sys.stdout.flush()
    seen = b""
    while b"/usage" not in seen or b"\n" not in seen:   # Esc, then the command, then Enter (CR becomes NL on a tty)
        chunk = os.read(0, 4096)
        if not chunk:
            sys.exit(0)
        seen += chunk
    # the panel is drawn with colours and a bar glyph, as the real one is
    sys.stdout.write("\x1b[38;5;39m" + Path(panel).read_text().replace("███", "\x1b[32m███\x1b[0m") + "\x1b[0m\n")
    sys.stdout.flush()
    time.sleep(float(os.environ.get("FAKE_AGY_STAY", "0.3")))
    sys.exit(0)

calls = state / "calls.jsonl"
index = len(calls.read_text().splitlines()) if calls.exists() else 0
scenario = json.loads((state / "scenario.json").read_text())
step = scenario[min(index, len(scenario) - 1)]
if step.get("ignore_term"):   # an agy that does not stop for SIGTERM; set before the call is logged, so a test can rely on it
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
settings = Path(os.environ.get("HOME", "")) / ".gemini" / "antigravity-cli" / "settings.json"
with open(calls, "a") as log:
    log.write(json.dumps({"argv": args, "pid": os.getpid(), "ppid": os.getppid(), "home": os.environ.get("HOME"),
                          "cwd": os.getcwd(), "settings": settings.read_text() if settings.is_file() else None,
                          "env": {k: v for k, v in os.environ.items() if k in ("PATH", "HOME") or k.startswith("GIT_")}})
              + "\n")
time.sleep(step.get("sleep", 0))
if "raw" in step:
    print(step["raw"])
else:
    print(json.dumps(step.get("json", {})))
sys.exit(step.get("exit", 0))
