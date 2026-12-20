# agy-orchestrator

Claude Code plugin where Claude plans and validates, and Antigravity CLI (`agy`) implements.

## What it includes

- **`/agy <question>`**: a `UserPromptExpansion` hook runs `agy -p` in read-only mode before Claude sees the command and hands Claude the answer as context. Claude (Haiku, low effort, no tools) only presents it and explains it in 2 or 3 sentences. Uses few Claude tokens.
- **`/agy-raw <question>`**: same, but the hook blocks the turn and shows you the answer as is. 0 Claude tokens.
  - Subcommands (on `/agy` or `/agy-raw`, always 0 tokens): `models`, `model <id>|auto`, `usage`, `help`.
  - Options: `--model gemini-helium-high <question>`, `--task reasoning <question>`.
  - The question reaches `agy` as a single argument through JSON, never through a shell, so it cannot inject code.
  - The full answer is also saved to `last-response.md` in the plugin's data folder.
- **`antigravity-implementer` skill**: Claude writes a prompt with a contract, launches `agy` in an isolated worktree (branch `agy/<slug>`), validates diff, tests and lint, asks for fixes (2 rounds max), merges locally and deletes the branch only if it is already contained in yours.
- **Model router**: picks the best model available in your plan for the task type (Neon, Carbon, Helium, Hydrogen), with automatic fallback.

## Requirements

- Linux, macOS or WSL. On native Windows `agy -p` can hang.
- `agy` installed and signed in (`agy login`), `git` and `python3`.

## Local install

```bash
claude plugin marketplace add maosuarez/claude-plugins
claude plugin install agy-orchestrator@maosuarez-plugins
```

Restart Claude Code and try `/agy models`.

## Safety

- No push, no `git branch -D`, no `--dangerously-skip-permissions`.
- `agy` runs with per-session settings: it writes only inside its worktree (nothing at all for /agy), no network, no package installs, and no reading `~/.ssh`, `~/.aws` or `.env`.
- Check Antigravity's terms: they currently allow calling the official CLI as a subagent, but some accounts have been suspended by mistake.
