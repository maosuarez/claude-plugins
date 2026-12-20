# maosuarez Claude Code plugins

A personal [Claude Code](https://code.claude.com) plugin marketplace. Each plugin lives in `plugins/<name>/` and is listed in `.claude-plugin/marketplace.json`.

## Plugins

| Plugin | What it does |
|---|---|
| [agy-orchestrator](plugins/agy-orchestrator) | Claude plans and validates; [Antigravity CLI](https://antigravity.google/docs/cli/reference/) (`agy`) implements in an isolated git worktree. Adds `/agy` (Claude briefly explains agy's answer) and `/agy-raw` (agy's answer as is, zero Claude tokens), model routing by task type, and a safe local merge that deletes the agy branch only once it is fully merged. |

## Install on your machine

In a terminal:

```bash
claude plugin marketplace add maosuarez/claude-plugins
claude plugin install agy-orchestrator@maosuarez-plugins
```

Or inside a Claude Code session:

```text
/plugin marketplace add maosuarez/claude-plugins
/plugin install agy-orchestrator@maosuarez-plugins
```

Restart Claude Code after installing. Update later with `claude plugin marketplace update maosuarez-plugins`.

## Enable it for a whole repository

Commit this to the repository's `.claude/settings.json`. Collaborators who trust the folder get the marketplace registered and the plugin turned on; each of them still runs `claude plugin install agy-orchestrator@maosuarez-plugins --scope project` once per clone.

```json
{
  "extraKnownMarketplaces": {
    "maosuarez-plugins": {
      "source": {
        "source": "github",
        "repo": "maosuarez/claude-plugins"
      }
    }
  },
  "enabledPlugins": {
    "agy-orchestrator@maosuarez-plugins": true
  }
}
```

## Cloud sessions (Claude Code on the web)

Anthropic-hosted cloud sessions do not add marketplaces declared in a repository's `.claude/settings.json`. Add this marketplace to your claude.ai account at [claude.ai/customize/plugins](https://claude.ai/customize/plugins) instead, then start a new session.

Note for `agy-orchestrator`: it needs the `agy` CLI installed and signed in on the machine where Claude Code runs, so it is mainly useful on your own computer or server.

## Adding a new plugin

1. Create `plugins/<name>/.claude-plugin/plugin.json` and the plugin's `skills/`, `commands/`, `hooks/` or `scripts/` folders.
2. Add an entry to `.claude-plugin/marketplace.json` with `"source": "./plugins/<name>"`.
3. Run `claude plugin validate .` and `claude plugin validate plugins/<name>` before pushing.

## License

[MIT](LICENSE)
