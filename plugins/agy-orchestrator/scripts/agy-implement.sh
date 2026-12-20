#!/usr/bin/env bash
# agy-implement.sh — delegate an implementation task to Antigravity CLI (agy)
# in an isolated git worktree and leave a report for Claude to validate.
#
# Usage:
#   agy-implement.sh --prompt-file PROMPT.md [--slug name] [--base REF]
#                    [--task implementation|mechanical|debugging|...] [--model "exact name"]
#                    [--effort high] [--timeout 20m] [--allow-cmd 'regex:...']... [--sandbox]
#   agy-implement.sh --continue RUN_DIR --prompt-file DELTA.md [--timeout 10m]
#   agy-implement.sh --finish RUN_DIR [--message "text"] [--ff]
#        After validation: commit on agy/<slug>, merge into the branch checked out in the repo,
#        and only if the branch ended up contained there: remove worktree and branch (git branch -d).
#   agy-implement.sh --discard RUN_DIR
#        Commits agy's work on its own branch, removes the worktree and KEEPS the branch.
#   agy-implement.sh --clean-merged
#        Deletes (with -d) every agy/* branch already contained in your current branch, plus its worktree.
#
# Model: --model wins; otherwise --task goes through the router (agy_tools.py route <task>);
# with neither, the "implementation" task type is used. With no models listed, agy picks.
#
# Exit codes:
#   0 ok | 1 usage | 2 agy failed | 3 no changes | 4 permissions soft-denied
#   5 sensitive files touched | 6 merge conflict or dirty repo | 7 branch not contained after merge
#   12 timeout | 13 agy not installed | 14 agy not signed in
#
# Never pushes. Never uses git branch -D or --dangerously-skip-permissions.
set -uo pipefail

die() { printf 'agy-implement: %s\n' "$1" >&2; exit "${2:-1}"; }
SCRIPT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
TOOLS="$SCRIPT_DIR/agy_tools.py"

PROMPT_FILE="" SLUG="" BASE="HEAD" MODEL="" EFFORT="" TIMEOUT="20m" TASK=""
CONTINUE_DIR="" FINISH_DIR="" DISCARD_DIR="" CLEAN_MERGED=0 SANDBOX=0 MESSAGE="" FF=0
EXTRA_ALLOW=()

while [ $# -gt 0 ]; do
  case "$1" in
    --prompt-file)  PROMPT_FILE="${2:-}"; shift 2 ;;
    --slug)         SLUG="${2:-}"; shift 2 ;;
    --base)         BASE="${2:-}"; shift 2 ;;
    --model)        MODEL="${2:-}"; shift 2 ;;
    --task)         TASK="${2:-}"; shift 2 ;;
    --effort)       EFFORT="${2:-}"; shift 2 ;;
    --timeout)      TIMEOUT="${2:-}"; shift 2 ;;
    --allow-cmd)    EXTRA_ALLOW+=("${2:-}"); shift 2 ;;
    --sandbox)      SANDBOX=1; shift ;;
    --continue)     CONTINUE_DIR="${2:-}"; shift 2 ;;
    --finish)       FINISH_DIR="${2:-}"; shift 2 ;;
    --message)      MESSAGE="${2:-}"; shift 2 ;;
    --ff)           FF=1; shift ;;
    --discard)      DISCARD_DIR="${2:-}"; shift 2 ;;
    --clean-merged) CLEAN_MERGED=1; shift ;;
    -h|--help)      sed -n '2,27p' "$0"; exit 0 ;;
    *) die "unknown option: $1" ;;
  esac
done

load_meta() {
  [ -f "$1/meta.env" ] || die "cannot find $1/meta.env"
  # shellcheck disable=SC1091
  . "$1/meta.env"
}

commit_worktree() {  # save whatever is in the worktree onto agy/<slug>
  [ -d "$WORKTREE" ] || return 0
  git -C "$WORKTREE" add -A || return 1
  if ! git -C "$WORKTREE" diff --cached --quiet; then
    git -C "$WORKTREE" commit -q -m "${1:-agy: ${BRANCH#agy/}}" || return 1
  fi
}

# ---------- delete agy/* branches that are already merged ----------
if [ "$CLEAN_MERGED" = 1 ]; then
  REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || die "not inside a git repo"
  git -C "$REPO_ROOT" worktree prune
  deleted=0
  while IFS= read -r b; do
    b="${b#"${b%%[![:space:]]*}"}"; b="${b#\* }"; b="${b#+ }"
    [ -n "$b" ] || continue
    wt="$(git -C "$REPO_ROOT" worktree list --porcelain | awk -v br="refs/heads/$b" '$1=="worktree"{w=$2} $1=="branch" && $2==br {print w}')"
    if [ -n "$wt" ]; then
      git -C "$REPO_ROOT" worktree remove "$wt" 2>/dev/null || { echo "Keeping $b: its worktree has unsaved changes ($wt)"; continue; }
    fi
    git -C "$REPO_ROOT" branch -d "$b" >/dev/null && { echo "Deleted $b (already in your current branch)"; deleted=$((deleted+1)); }
  done < <(git -C "$REPO_ROOT" branch --merged HEAD --list 'agy/*')
  echo "agy/* branches deleted: $deleted"
  exit 0
fi

# ---------- discard: keep the branch, remove the worktree ----------
if [ -n "$DISCARD_DIR" ]; then
  load_meta "$DISCARD_DIR"
  commit_worktree "agy: ${BRANCH#agy/} (discarded, not merged)" || die "could not save the worktree's work"
  git -C "$REPO_ROOT" worktree remove "$WORKTREE" 2>/dev/null || die "could not remove worktree $WORKTREE"
  echo "Removed the worktree. Branch $BRANCH is kept with agy's work."
  echo "To really delete it, do it yourself: git branch -D $BRANCH"
  exit 0
fi

# ---------- finish: commit, merge and safe delete ----------
if [ -n "$FINISH_DIR" ]; then
  load_meta "$FINISH_DIR"
  TARGET="$(git -C "$REPO_ROOT" symbolic-ref --quiet --short HEAD)" || die "main repo is on a detached HEAD; check out the target branch first" 6
  case "$TARGET" in agy/*) die "the repo has $TARGET checked out; check out your main branch first" 6 ;; esac
  if [ -n "$(git -C "$REPO_ROOT" status --porcelain --untracked-files=no)" ]; then
    die "you have uncommitted changes on $TARGET; not merging on top of them" 6
  fi
  commit_worktree "$MESSAGE" || die "could not commit on $BRANCH"
  AHEAD="$(git -C "$REPO_ROOT" rev-list --count "$TARGET".."$BRANCH")"
  if [ "$AHEAD" -gt 0 ]; then
    if [ "$FF" = 1 ]; then MERGE_ARGS=(--ff-only); else MERGE_ARGS=(--no-ff --no-edit); fi
    if ! git -C "$REPO_ROOT" merge -q "${MERGE_ARGS[@]}" "$BRANCH"; then
      git -C "$REPO_ROOT" merge --abort 2>/dev/null || true
      die "merging $BRANCH into $TARGET hit conflicts; merge aborted and the branch is untouched" 6
    fi
    echo "Merged $BRANCH into $TARGET ($AHEAD commit(s)). Nothing was pushed."
  else
    echo "$BRANCH has nothing that is not already in $TARGET; no merge needed."
  fi
  if git -C "$REPO_ROOT" merge-base --is-ancestor "$BRANCH" "$TARGET"; then
    git -C "$REPO_ROOT" worktree remove "$WORKTREE" 2>/dev/null || echo "Warning: could not remove worktree $WORKTREE" >&2
    if git -C "$REPO_ROOT" branch -d "$BRANCH" >/dev/null; then
      echo "Deleted $BRANCH: all of its content is already in $TARGET."
    else
      echo "Warning: git branch -d did not delete $BRANCH; leaving it." >&2
    fi
    exit 0
  fi
  die "$BRANCH is not contained in $TARGET; not deleting it" 7
fi

# ---------- new run or continuation ----------
[ -n "$PROMPT_FILE" ] && [ -f "$PROMPT_FILE" ] || die "--prompt-file must point to an existing file"
PROMPT_BYTES=$(wc -c < "$PROMPT_FILE")
[ "$PROMPT_BYTES" -le 60000 ] || die "the prompt is $PROMPT_BYTES bytes; keep it under 60 KB and reference files instead of pasting them"

command -v agy >/dev/null 2>&1 || die "agy is not on PATH" 13
agy login --status >/dev/null 2>&1 || die "agy is not signed in; run 'agy login' yourself" 14

# wall-clock guard (GNU timeout, or gtimeout on macOS)
TIMEOUT_BIN="$(command -v timeout || command -v gtimeout || true)"

to_seconds() {  # 20m -> 1200, 900s -> 900, 1h -> 3600, 900 -> 900
  local v="$1"
  case "$v" in
    *h) echo $(( ${v%h} * 3600 )) ;;
    *m) echo $(( ${v%m} * 60 )) ;;
    *s) echo "${v%s}" ;;
    *)  echo "$v" ;;
  esac
}

CONV_ARGS=()
if [ -n "$CONTINUE_DIR" ]; then
  load_meta "$CONTINUE_DIR"
  RUN_DIR="$CONTINUE_DIR"
  [ -n "${CONVERSATION_ID:-}" ] && CONV_ARGS=(--conversation "$CONVERSATION_ID")
  ROUND=$(( ${ROUND:-1} + 1 ))
else
  REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || die "not inside a git repo"
  BASE_SHA="$(git -C "$REPO_ROOT" rev-parse --verify "$BASE^{commit}" 2>/dev/null)" || die "invalid base: $BASE"
  [ -n "$SLUG" ] || SLUG="task-$(date +%Y%m%d-%H%M%S)"
  SLUG="$(printf '%s' "$SLUG" | tr -c 'A-Za-z0-9._-' '-')"
  BRANCH="agy/$SLUG"
  REPO_NAME="$(basename "$REPO_ROOT")"
  WORKTREE="$(dirname "$REPO_ROOT")/.agy-worktrees/$REPO_NAME/$SLUG"
  COMMON_DIR="$(cd "$REPO_ROOT" && cd "$(git rev-parse --git-common-dir)" && pwd)"
  RUN_DIR="$COMMON_DIR/agy-runs/$SLUG"
  ROUND=1

  git -C "$REPO_ROOT" show-ref --verify --quiet "refs/heads/$BRANCH" && die "branch $BRANCH already exists; use another --slug"
  [ -e "$WORKTREE" ] && die "$WORKTREE already exists"
  if [ -n "$(git -C "$REPO_ROOT" status --porcelain)" ]; then
    echo "Warning: you have uncommitted changes; the worktree starts from $BASE without them." >&2
  fi
  mkdir -p "$RUN_DIR" "$(dirname "$WORKTREE")"
  git -C "$REPO_ROOT" worktree add -q -b "$BRANCH" "$WORKTREE" "$BASE_SHA" || die "could not create the worktree"
fi

ROUND_DIR="$RUN_DIR/round-$ROUND"
mkdir -p "$ROUND_DIR"
cp "$PROMPT_FILE" "$ROUND_DIR/prompt.md"

# ---------- per-session settings (does not touch ~/.gemini/antigravity-cli/settings.json) ----------
SETTINGS_FILE="$ROUND_DIR/agy-settings.json"
python3 -I - "$SETTINGS_FILE" "$WORKTREE" "$HOME" "${EXTRA_ALLOW[@]+"${EXTRA_ALLOW[@]}"}" <<'PY'
import json, sys
out, wt, home, *extra = sys.argv[1:]
allow = [
    "command(git status)", "command(git diff)", "command(git log)", "command(git show)",
    "command(ls)", "command(cat)", "command(rg)", "command(grep)",
    "command(regex:(python3?|uv run|poetry run) -m (pytest|unittest|mypy|ruff)( .*)?)",
    "command(regex:(pytest|ruff|mypy|black --check)( .*)?)",
    "command(regex:(npm|pnpm|yarn|bun) (run )?(test|lint|build|typecheck)( .*)?)",
    "command(regex:cargo (test|check|clippy|fmt --check|build)( .*)?)",
    "command(regex:go (test|vet|build)( .*)?)",
] + [f"command({e})" if not e.startswith("command(") else e for e in extra]
deny = [
    "command(git push)", "command(git commit)", "command(git reset)", "command(git checkout)",
    "command(git switch)", "command(git rebase)", "command(git worktree)", "command(git remote)",
    "command(sudo)", "command(rm -rf)", "command(curl)", "command(wget)", "command(ssh)", "command(scp)",
    "command(regex:(pip|pip3|npm|pnpm|yarn|cargo|uv) (install|add)( .*)?)",
    f"read_file({home}/.ssh)", f"read_file({home}/.aws)", f"read_file({home}/.config/gcloud)",
    f"read_file({home}/.gnupg)", f"read_file({home}/.docker)", f"read_file({home}/.kube)",
    f"read_file({wt}/.env)", f"write_file({wt}/.env)", f"write_file({wt}/.git)",
]
json.dump({"permissions": {"allow": allow, "deny": deny, "ask": []},
           "allowNonWorkspaceAccess": False}, open(out, "w"), indent=2)
PY

# ---------- pick the model ----------
MODEL_REASON="chosen explicitly"
if [ -z "$MODEL" ] && [ -n "$CONTINUE_DIR" ] && [ -n "${MODEL_META:-}" ]; then
  MODEL="$MODEL_META"; MODEL_REASON="same model as the previous round"
fi
if [ -z "$MODEL" ]; then
  [ -n "$TASK" ] || TASK="${TASK_META:-implementation}"
  MODEL="$(python3 -I "$TOOLS" route "$TASK" 2>"$ROUND_DIR/route.log")" || MODEL=""
  MODEL_REASON="routed for '$TASK': $(cat "$ROUND_DIR/route.log" 2>/dev/null)"
fi

# ---------- run agy ----------
AGY_ARGS=(--mode accept-edits --settings "$SETTINGS_FILE" --output-format json --print-timeout "$TIMEOUT")
[ -n "$MODEL" ]  && AGY_ARGS+=(--model "$MODEL")
[ -n "$EFFORT" ] && AGY_ARGS+=(--effort "$EFFORT")
[ "$SANDBOX" = 1 ] && AGY_ARGS+=(--sandbox)
AGY_ARGS+=("${CONV_ARGS[@]+"${CONV_ARGS[@]}"}")
PROMPT_TEXT="$(cat "$PROMPT_FILE")"

WALL=$(( $(to_seconds "$TIMEOUT") + 120 ))
START=$(date +%s)
if [ -n "$TIMEOUT_BIN" ] && [ "$WALL" -gt 120 ]; then
  ( cd "$WORKTREE" && "$TIMEOUT_BIN" --kill-after=30s "$WALL" agy "${AGY_ARGS[@]}" -p "$PROMPT_TEXT" \
      < /dev/null > "$ROUND_DIR/agy-output.json" 2> "$ROUND_DIR/agy-stderr.log" )
else
  ( cd "$WORKTREE" && agy "${AGY_ARGS[@]}" -p "$PROMPT_TEXT" \
      < /dev/null > "$ROUND_DIR/agy-output.json" 2> "$ROUND_DIR/agy-stderr.log" )
fi
RC=$?
ELAPSED=$(( $(date +%s) - START ))

# ---------- read the result ----------
PARSED="$(python3 -I -c '
import json, sys
try:
    d = json.load(open(sys.argv[1]))
except Exception:
    print("NO_JSON -"); sys.exit()
print(d.get("status") or "UNKNOWN", d.get("conversation_id") or "-")
' "$ROUND_DIR/agy-output.json")"
STATUS="${PARSED%% *}"
CONV_ID="${PARSED#* }"
[ "$CONV_ID" != "-" ] && CONVERSATION_ID="$CONV_ID"

cat > "$RUN_DIR/meta.env" <<EOF
REPO_ROOT='$REPO_ROOT'
WORKTREE='$WORKTREE'
BRANCH='$BRANCH'
BASE_SHA='$BASE_SHA'
CONVERSATION_ID='${CONVERSATION_ID:-}'
TASK_META='${TASK:-}'
MODEL_META='${MODEL:-}'
ROUND='$ROUND'
EOF

# ---------- inspect the worktree ----------
git -C "$WORKTREE" add -A -N . 2>/dev/null || true   # intent-to-add so the diff includes new files
git -C "$WORKTREE" diff "$BASE_SHA" > "$ROUND_DIR/changes.diff"
git -C "$WORKTREE" diff --stat "$BASE_SHA" > "$ROUND_DIR/changes.stat"
git -C "$WORKTREE" diff --name-only "$BASE_SHA" > "$ROUND_DIR/files.txt"
NEW_COMMITS="$(git -C "$WORKTREE" rev-list --count "$BASE_SHA"..HEAD 2>/dev/null || echo 0)"
SENSITIVE="$(grep -E -i '(^|/)(\.env(\..*)?|.*\.pem|.*\.key|id_rsa.*|credentials.*|secrets?\..*|\.npmrc|\.pypirc)$' "$ROUND_DIR/files.txt" || true)"
DENIED="$(grep -i -E 'denied|not allowed|permission' "$ROUND_DIR/agy-stderr.log" | head -20 || true)"
NFILES=$(grep -c . "$ROUND_DIR/files.txt" || true)

# ---------- report ----------
{
  echo "# Antigravity run: $BRANCH (round $ROUND)"
  echo
  echo "- Worktree: \`$WORKTREE\`"
  echo "- Base: \`$BASE_SHA\`"
  echo "- agy status: $STATUS (exit $RC, ${ELAPSED}s)"
  echo "- Conversation: ${CONVERSATION_ID:-unknown}"
  echo "- Model: ${MODEL:-agy default} ($MODEL_REASON)"
  echo "- Files changed: $NFILES"
  echo "- Commits made by agy: $NEW_COMMITS"
  [ -n "$SENSITIVE" ] && { echo; echo "## ALERT: sensitive files touched"; echo '```'; echo "$SENSITIVE"; echo '```'; }
  [ -n "$DENIED" ] && { echo; echo "## Permissions soft-denied"; echo '```'; echo "$DENIED"; echo '```'; }
  echo; echo "## Diffstat"; echo '```'; cat "$ROUND_DIR/changes.stat"; echo '```'
  echo; echo "## agy response"; echo
  python3 -I - "$ROUND_DIR/agy-output.json" <<'PY'
import json, sys
try:
    d = json.load(open(sys.argv[1]))
    print(d.get("response") or "(empty)")
    if d.get("error"): print("\nERROR:", d["error"])
    u = d.get("usage") or {}
    if u: print(f"\nTokens: {u.get('total_tokens')} (in {u.get('input_tokens')}, out {u.get('output_tokens')})")
except Exception as e:
    print(f"(could not read the JSON: {e}); check agy-stderr.log")
PY
} > "$ROUND_DIR/report.md"

echo "REPORT: $ROUND_DIR/report.md"
echo "RUN_DIR: $RUN_DIR"
echo "WORKTREE: $WORKTREE"

# ---------- exit code ----------
if [ "$RC" -eq 124 ] || [ "$RC" -eq 137 ]; then exit 12; fi
[ -n "$SENSITIVE" ] && exit 5
if [ "$RC" -ne 0 ] || { [ "$STATUS" != "SUCCESS" ] && [ "$STATUS" != "UNKNOWN" ]; }; then exit 2; fi
[ "$NFILES" -eq 0 ] && { [ -n "$DENIED" ] && exit 4; exit 3; }
[ -n "$DENIED" ] && exit 4
exit 0
