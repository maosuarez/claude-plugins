---
name: agy-raw
description: Shows Antigravity's (agy) answer as is, without Claude processing it (0 Claude tokens).
argument-hint: "<question> | models | model [name|auto] | usage | help"
disable-model-invocation: true
model: haiku
effort: low
allowed-tools: Bash(python3 -I *)
---

Normally you never read this: the plugin's hook intercepts `/agy-raw`, runs Antigravity and
shows its answer without opening a Claude turn.

If you are reading this, the hook did not run. Do only this:

1. Run once `python3 -I "${CLAUDE_PLUGIN_ROOT}/scripts/agy_tools.py" agy <arguments>`,
   passing each word as a separate single-quoted argument.
2. Return the output as is, without summarizing or commenting.
3. Add one line: "The /agy-raw hook did not run; this answer went through Claude."

User's arguments: $ARGUMENTS
