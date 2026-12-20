#!/usr/bin/env python3
"""Helpers for the agy-orchestrator plugin.

Subcommands (always run as `python3 -I agy_tools.py ...`):
  hook                  Reads the UserPromptExpansion JSON on stdin and handles /agy and /agy-raw.
                        /agy <question>: runs agy and hands its answer to Claude as context
                        (Claude only presents and explains it). /agy-raw, subcommands and errors:
                        blocks the expansion so Claude never gets a turn (0 Claude tokens).
  agy <args...>         Same as /agy-raw, but prints plain text (fallback and shell use).
  models                Prints the models reported by `agy models`.
  route <task>          Prints the exact model name recommended for a task type.
  resolve <text>        Maps "neon", "helium high", etc. to the exact name from `agy models`.

Persistent state (default model, model cache, last response):
  $CLAUDE_PLUGIN_DATA, or ~/.config/agy-orchestrator when that is not set.
"""
from __future__ import annotations

import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

# ---------------------------------------------------------------- configuration

DATA_DIR = Path(os.environ.get("CLAUDE_PLUGIN_DATA")
                or Path(os.environ.get("XDG_CONFIG_HOME", Path.home() / ".config")) / "agy-orchestrator")
MODEL_FILE = DATA_DIR / "model"
CACHE_FILE = DATA_DIR / "models-cache.txt"
LAST_FILE = DATA_DIR / "last-response.md"
CACHE_TTL = 6 * 3600
AGY = os.environ.get("AGY_BIN", "agy")
QUESTION_TIMEOUT = os.environ.get("AGY_QUESTION_TIMEOUT", "10m")
MAX_CONTEXT = 9000  # Claude Code caps additionalContext at 10,000 characters

# Preferences per task type: list of (family, preferred effort levels in order).
# Based on Google DeepMind model cards (Nov-Dec 2026) and Artificial Analysis.
# See skills/antigravity-implementer/references/models.md for the reasoning.
ROUTES: dict[str, list[tuple[str, list[str]]]] = {
    # Direct questions through /agy: speed first.
    "question":       [("helium", ["Medium", "High", "Low"]), ("hydrogen", ["Medium", "High"]),
                       ("neon", ["Low", "Medium"]), ("carbon", ["Low", "Medium"])],
    # Mechanical volume: tests, scaffolding, repetitive migrations, boilerplate.
    "mechanical":     [("helium", ["High", "Medium"]), ("hydrogen", ["High", "Medium"]),
                       ("neon", ["Medium", "High"]), ("carbon", ["Medium"])],
    # Multi-file implementation in an existing repo.
    "implementation": [("neon", ["High", "Medium"]), ("carbon", ["High"]),
                       ("helium", ["XHigh", "Extra", "High"]), ("hydrogen", ["XHigh", "Extra", "High"])],
    # Hard debugging, root cause, multi-step.
    "debugging":      [("carbon", ["High"]), ("neon", ["High", "XHigh"]),
                       ("helium", ["XHigh", "Extra", "High"]), ("hydrogen", ["XHigh", "High"])],
    # Algorithms, math, science, reasoning-heavy design.
    "reasoning":      [("neon", ["XHigh", "Extra", "High"]), ("carbon", ["High"]),
                       ("helium", ["XHigh", "Extra", "High"]), ("hydrogen", ["XHigh", "High"])],
    # Reading huge repos or documents (hundreds of thousands of tokens).
    "long-context":   [("carbon", ["High", "Medium"]), ("neon", ["High", "Medium"]),
                       ("helium", ["High"]), ("hydrogen", ["High"])],
    # Secure code, vulnerability review, hardening.
    "security":       [("neon", ["High", "XHigh"]), ("carbon", ["High"]),
                       ("helium", ["XHigh", "High"]), ("hydrogen", ["High"])],
    # UI from mockups, charts or screenshots (multimodal).
    "frontend":       [("neon", ["High", "Medium"]), ("carbon", ["High"]),
                       ("helium", ["High"]), ("hydrogen", ["High"])],
    # Shell scripts, DevOps, Docker, CI.
    "terminal":       [("neon", ["High"]), ("carbon", ["High"]),
                       ("helium", ["High", "XHigh"]), ("hydrogen", ["High"])],
}
TASK_ALIASES = {
    "quick": "question", "q": "question", "tests": "mechanical", "boilerplate": "mechanical",
    "migration": "mechanical", "feature": "implementation", "impl": "implementation",
    "bug": "debugging", "algorithm": "reasoning", "math": "reasoning",
    "big-repo": "long-context", "docs": "long-context", "secure": "security",
    "ui": "frontend", "devops": "terminal", "shell": "terminal",
}
SUBCOMMANDS = {"help", "-h", "--help", "models", "model", "usage"}

# ---------------------------------------------------------------- utilities


def ensure_data_dir() -> None:
    DATA_DIR.mkdir(parents=True, exist_ok=True)


def run(cmd: list[str], timeout: int | None = 60, cwd: str | None = None) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, stdin=subprocess.DEVNULL, capture_output=True, text=True,
                          timeout=timeout, cwd=cwd)


def agy_ready() -> str | None:
    if shutil.which(AGY) is None:
        return "`agy` is not on PATH. Install Antigravity CLI and open a new terminal."
    try:
        if run([AGY, "login", "--status"], timeout=30).returncode != 0:
            return "`agy` is not signed in. Run `agy login` in your terminal."
    except Exception as e:  # noqa: BLE001
        return f"Could not check the agy session: {e}"
    return None


_HEADER = re.compile(r"^(available models|models|name)\b", re.I)


def clean_line(line: str) -> str | None:
    s = line.strip()
    if not s or _HEADER.match(s) or set(s) <= set("-=─━ "):
        return None
    s = re.sub(r"^[\s*•\-–>✓✔●○\u2192]+", "", s)            # bullets and markers
    s = re.sub(r"\s*[\[(](default|current|selected)[\])]\s*$", "", s, flags=re.I)
    s = re.sub(r"\s+[✓✔*]$", "", s).strip()
    # `agy models` prints "id<TAB>label" (e.g. "gemini-helium-medium\tGemini Helium (Medium)").
    # Keep it as "id\tlabel"; only the id is ever passed to agy or saved.
    parts = re.split(r"\t+|\s{2,}", s, maxsplit=1)
    if len(parts) == 2 and parts[0] and " " not in parts[0]:
        s = parts[0].strip() + "\t" + parts[1].strip()
    return s or None


def model_id(entry: str) -> str:
    """The value agy accepts for --model: the first field of an `agy models` line."""
    return re.split(r"\t|\s{2,}", entry.strip(), maxsplit=1)[0].strip()


def model_label(entry: str) -> str:
    parts = re.split(r"\t|\s{2,}", entry.strip(), maxsplit=1)
    return parts[1].strip() if len(parts) == 2 else ""


def show(entry: str) -> str:
    label = model_label(entry)
    return f"{model_id(entry)} ({label})" if label else model_id(entry)


def list_models(refresh: bool = False) -> list[str]:
    ensure_data_dir()
    if not refresh and CACHE_FILE.exists() and time.time() - CACHE_FILE.stat().st_mtime < CACHE_TTL:
        cached = [clean_line(l) for l in CACHE_FILE.read_text().splitlines()]
        return [c for c in cached if c]
    try:
        out = run([AGY, "models"], timeout=60)
    except Exception:  # noqa: BLE001
        return []
    if out.returncode != 0:
        return []
    models: list[str] = []
    for line in out.stdout.splitlines():
        m = clean_line(line)
        if m and m not in models:
            models.append(m)
    if models:
        CACHE_FILE.write_text("\n".join(models) + "\n")
    return models


def _norm(s: str) -> str:
    return re.sub(r"[^a-z0-9]", "", s.lower())


def _tokens(s: str) -> list[str]:
    return re.findall(r"[a-z0-9.]+", s.lower())


def resolve(text: str, models: list[str]) -> list[str]:
    """Model ids matching the text: exact id or label first, otherwise word by word."""
    t = _norm(text)
    exact = [model_id(m) for m in models if t in (_norm(model_id(m)), _norm(model_label(m)), _norm(m))]
    if exact:
        return list(dict.fromkeys(exact))
    q = _tokens(text)
    return list(dict.fromkeys(model_id(m) for m in models
                              if q and all(p in _tokens(m.replace("-", " ")) for p in q)))


def route(task: str, models: list[str]) -> tuple[str | None, str]:
    task = TASK_ALIASES.get(task, task)
    prefs = ROUTES.get(task)
    if prefs is None:
        raise SystemExit(f"Unknown task type: {task}. Use one of: {', '.join(ROUTES)}")
    if not models:
        return None, "agy listed no models; using agy's default model"
    for family, efforts in prefs:
        candidates = [m for m in models if family in m.lower()]
        why = f"{family} is the first available choice for '{task}'"
        if not candidates:
            continue
        for eff in efforts:
            for m in candidates:
                e = eff.lower()
                if (f"({e})" in m.lower() or model_id(m).lower().endswith("-" + e)
                        or model_label(m).lower().endswith(" " + e)):
                    return model_id(m), why
        return model_id(candidates[0]), why
    return model_id(models[0]), "no preferred family is in your plan; using the first model agy lists"


def saved_model() -> str | None:
    if MODEL_FILE.exists():
        raw = MODEL_FILE.read_text().strip()
        v = model_id(raw) if raw else ""
        if v != raw:  # older versions saved "id<TAB>label": repair the file
            MODEL_FILE.write_text(v + "\n" if v else "")
        return v or None
    return None


# ---------------------------------------------------------------- /agy and /agy-raw

HELP = """/agy and /agy-raw talk to Antigravity (agy) directly, in read-only mode.

- /agy <question>: agy answers and Claude presents and briefly explains it (few tokens, Haiku).
- /agy-raw <question>: shows agy's answer as is, without Claude (0 Claude tokens).
- /agy --model <id> <question>: use another model for this question only.
- /agy --task <type> <question>: let the router pick the model for that task type.
- /agy models: list the models in your plan and which one each task type uses.
- /agy model: show the default model for /agy.
- /agy model <id>: change it (the id from /agy models, e.g. gemini-helium-high; "helium high" also works).
- /agy model auto: go back to automatic routing.
- /agy usage: show your agy quota.
- /agy help: this help.

Subcommands never use Claude tokens. Task types: """ + ", ".join(ROUTES)


def cmd_models() -> str:
    models = list_models(refresh=True)
    if not models:
        return "agy returned no models. Try `agy models` in your terminal."
    current = saved_model()
    lines = ["Models in your Antigravity plan", ""]
    for m in models:
        lines.append(f"- {show(m)}" + ("  <- /agy default" if model_id(m) == current else ""))
    lines += ["", f"/agy model: {current or 'automatic (routed by task)'}", "",
              "Routing by task type with your plan", ""]
    for task in ROUTES:
        m, _ = route(task, models)
        lines.append(f"- {task}: {m or 'agy default'}")
    lines += ["", "Change it with: /agy model <id>   (for example /agy model " + model_id(models[0]) + ")"]
    return "\n".join(lines)


def cmd_model(args: list[str]) -> str:
    ensure_data_dir()
    if not args:
        return f"/agy model: {saved_model() or 'automatic (routed by task)'}"
    text = " ".join(args)
    if text.lower() in ("auto", "automatic", "none"):
        MODEL_FILE.unlink(missing_ok=True)
        return "Done: /agy picks the model automatically by task again."
    models = list_models(refresh=True)
    if not models:
        return "Could not read `agy models`, so nothing changed."
    matches = resolve(text, models)
    extra = ""
    if not matches and len(args) > 1:
        # "/agy model gemini-helium-medium hello": take only the first word as the model
        matches = resolve(args[0], models)
        extra = (f"\nIgnored the rest ('{' '.join(args[1:])}'). "
                 "To ask something, use /agy <question> or /agy --model <id> <question>.")
    if not matches:
        return f"No model in your plan matches '{text}'.\n\n" + cmd_models()
    if len(matches) > 1:
        return (f"'{text}' matches several models. Use one of these ids:\n"
                + "\n".join(f"- {m}" for m in matches))
    MODEL_FILE.write_text(matches[0] + "\n")
    return f"Done: the /agy default model is now {matches[0]}.{extra}"


def cmd_usage() -> str:
    try:
        out = run([AGY, "usage"], timeout=60)
    except Exception as e:  # noqa: BLE001
        return f"Could not run `agy usage`: {e}"
    return out.stdout.strip() or out.stderr.strip() or "agy usage returned nothing."


READ_ONLY_SETTINGS = {
    "permissions": {
        "allow": ["command(git status)", "command(git log)", "command(git diff)", "command(git show)",
                  "command(ls)", "command(rg)", "command(grep)", "command(cat)"],
        "deny": ["write_file(*)", "command(git push)", "command(git commit)", "command(rm)",
                 "command(sudo)", "command(curl)", "command(wget)", "command(ssh)",
                 "command(regex:(pip|pip3|npm|pnpm|yarn|cargo|uv) (install|add)( .*)?)"],
        "ask": [],
    },
    "allowNonWorkspaceAccess": False,
}

ANSWER_OK = False


def cmd_question(args: list[str], cwd: str) -> str:
    global ANSWER_OK
    ANSWER_OK = False
    model = None
    task = "question"
    while args and args[0] in ("--model", "-m", "--task", "-t"):
        if len(args) < 2:
            return "Missing value after " + args[0]
        flag, value, args = args[0], args[1], args[2:]
        if flag in ("--task", "-t"):
            task = value
        else:
            model = value
    question = " ".join(args).strip()
    if not question:
        return HELP
    err = agy_ready()
    if err:
        return err
    models = list_models()
    reason = ""
    if model:
        matches = resolve(model, models) if models else [model_id(model)]
        if len(matches) != 1:
            return f"'{model}' does not identify a single model in your plan. Use `/agy models`."
        model, reason = matches[0], "chosen by you"
    elif task == "question" and saved_model():
        model, reason = saved_model(), "/agy default model"
    else:
        model, reason = route(task, models)

    ensure_data_dir()
    with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False, dir=DATA_DIR) as f:
        json.dump(READ_ONLY_SETTINGS, f)
        settings = f.name
    cmd = [AGY, "--mode", "plan", "--settings", settings, "--output-format", "json",
           "--print-timeout", QUESTION_TIMEOUT]
    if model:
        cmd += ["--model", model]
    cmd += ["-p", question]  # one argv element: the question never goes through a shell
    start = time.time()
    try:
        out = run(cmd, timeout=None, cwd=cwd)
    except Exception as e:  # noqa: BLE001
        return f"Could not run agy: {e}"
    finally:
        Path(settings).unlink(missing_ok=True)
    elapsed = time.time() - start
    try:
        d = json.loads(out.stdout)
    except json.JSONDecodeError:
        tail = "\n".join(out.stderr.strip().splitlines()[-8:])
        return f"agy did not return JSON (exit {out.returncode}).\n\n{tail}"
    answer = (d.get("response") or "").strip() or "(empty response)"
    if d.get("status") not in (None, "SUCCESS"):
        answer += f"\n\nStatus: {d.get('status')}. Error: {d.get('error')}"
    u = d.get("usage") or {}
    footer = f"{model or 'agy default model'} · {reason} · {elapsed:.0f}s"
    if u.get("total_tokens"):
        footer += f" · {u['total_tokens']} Antigravity tokens"
    LAST_FILE.write_text(f"# /agy {question}\n\n{answer}\n\n_{footer}_\n")
    ANSWER_OK = True
    return f"Antigravity says:\n\n{answer}\n\n[{footer}]\nFull copy: {LAST_FILE}"


def dispatch(args: list[str], cwd: str) -> str:
    if not args or args[0].lower() in ("help", "-h", "--help"):
        return HELP
    sub = args[0].lower()
    if sub == "models":
        return cmd_models()
    if sub == "model":
        return cmd_model(args[1:])
    if sub == "usage":
        return cmd_usage()
    return cmd_question(args, cwd)


def split_args(s: str) -> list[str]:
    try:
        return shlex.split(s)
    except ValueError:
        return s.split()


# ---------------------------------------------------------------- main

def main() -> int:
    if len(sys.argv) < 2:
        print(__doc__)
        return 1
    sub, rest = sys.argv[1], sys.argv[2:]
    if sub == "hook":
        try:
            data = json.load(sys.stdin)
        except json.JSONDecodeError:
            return 0
        name = str(data.get("command_name", ""))
        m = re.fullmatch(r"(?:[\w.-]+:)?(agy|agy-raw)", name)
        if not m:
            return 0  # not /agy or /agy-raw: let it through untouched
        args = split_args(str(data.get("command_args", "")))
        text = dispatch(args, data.get("cwd") or os.getcwd())
        is_question = bool(args) and args[0].lower() not in SUBCOMMANDS
        if m.group(1) == "agy" and is_question and ANSWER_OK:
            # /agy with a question: agy's answer becomes context and Claude only presents it.
            # The text travels as JSON, never through a shell, so the question cannot be injected.
            if len(text) > MAX_CONTEXT:
                text = text[:MAX_CONTEXT] + f"\n\n[Response truncated; full copy in {LAST_FILE}]"
            print(json.dumps({"hookSpecificOutput": {
                "hookEventName": "UserPromptExpansion",
                "additionalContext": "<antigravity_response>\n" + text + "\n</antigravity_response>"}},
                ensure_ascii=False))
            return 0
        # /agy-raw, subcommands and errors: block the expansion so Claude spends no tokens.
        # suppressOriginalPrompt drops the "Original prompt: ..." line; the block header itself
        # is added by Claude Code and cannot be removed.
        print(json.dumps({"decision": "block", "reason": text,
                          "hookSpecificOutput": {"hookEventName": "UserPromptExpansion",
                                                 "suppressOriginalPrompt": True}}, ensure_ascii=False))
        return 0
    if sub == "agy":
        print(dispatch(rest, os.getcwd()))
        return 0
    if sub == "models":
        print("\n".join(model_id(m) for m in list_models(refresh=True)))
        return 0
    if sub == "route":
        if not rest:
            print("Usage: route <task>. Task types: " + ", ".join(ROUTES), file=sys.stderr)
            return 1
        m, why = route(rest[0], list_models())
        print(m or "")
        print(why, file=sys.stderr)
        return 0
    if sub == "resolve":
        matches = resolve(" ".join(rest), list_models())
        print("\n".join(matches))
        return 0 if len(matches) == 1 else 2
    print(__doc__)
    return 1


if __name__ == "__main__":
    sys.exit(main())
